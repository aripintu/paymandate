// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {PayeeRegistry} from "./PayeeRegistry.sol";

/// @title MandatePay
/// @notice Scoped payment mandates for AI agents, settled in an ERC-20
///         (tUSD8 on Aevum testnet — the token address is a constructor
///         argument, nothing is hardcoded).
///
///         Flow:
///           1. A payee registers a name in PayeeRegistry (Confirmation of Payee).
///           2. Anyone creates an invoice addressed to a *registered* payee.
///              The invoice amount is binding — it can only ever be paid in
///              full, exactly once. (This fixes the starter-kit Checkout flaw
///              where anyone could pay any order with any amount.)
///           3. An owner creates a mandate for one agent + one payee with a
///              per-transaction cap, a total cap and an expiry, then funds an
///              escrow for that mandate with transferFrom.
///           4. The agent pays invoices against the mandate, but only within
///              every scope check. The owner can also pay directly, revoke
///              the mandate instantly, and withdraw leftover escrow after
///              revoke/expiry.
contract MandatePay is ReentrancyGuard {
    using SafeERC20 for IERC20;

    // ------------------------------------------------------------------ types
    struct Invoice {
        address payee;
        uint256 amount;
        string memo;
        bool paid;
        address paidBy; // agent or owner that executed the payment (0 = unpaid)
        uint256 mandateId; // mandate whose escrow funded the payment (0 = none)
    }

    struct Mandate {
        address owner;
        address agent;
        address payee;
        uint256 perTxCap;
        uint256 totalCap;
        uint256 spent;
        uint256 escrowBalance;
        uint64 expiry; // unix timestamp; 0 = no expiry
        bool revoked;
    }

    // ------------------------------------------------------------------ events
    event InvoiceCreated(uint256 indexed invoiceId, address indexed payee, uint256 amount, string memo);
    event MandateCreated(
        uint256 indexed mandateId,
        address indexed owner,
        address indexed agent,
        address payee,
        uint256 perTxCap,
        uint256 totalCap,
        uint64 expiry
    );
    event MandateFunded(uint256 indexed mandateId, address indexed owner, uint256 amount, uint256 escrowBalance);
    event PaymentExecuted(
        uint256 indexed mandateId, uint256 indexed invoiceId, address agent, address indexed payee, uint256 amount
    );
    event MandateRevoked(uint256 indexed mandateId, address indexed owner);
    event EscrowWithdrawn(uint256 indexed mandateId, address indexed owner, uint256 amount);

    // ------------------------------------------------------------------ errors
    error ZeroAddress();
    error PayeeNotRegistered(address payee);
    error ZeroAmount();
    error InvalidCap();
    error InvoiceNotFound(uint256 invoiceId);
    error InvoiceAlreadyPaid(uint256 invoiceId);
    error MandateNotFound(uint256 mandateId);
    error NotMandateOwner(uint256 mandateId);
    error NotMandateAgent(uint256 mandateId);
    error MandateRevokedError(uint256 mandateId);
    error MandateExpired(uint256 mandateId);
    error PayeeMismatch(uint256 mandateId, uint256 invoiceId);
    error OverPerTxCap(uint256 amount, uint256 cap);
    error OverTotalCap(uint256 spent, uint256 amount, uint256 cap);
    error InsufficientEscrow(uint256 available, uint256 needed);
    error MandateStillActive(uint256 mandateId);
    error NoEscrow(uint256 mandateId);

    // ------------------------------------------------------------------ state
    IERC20 public immutable token;
    PayeeRegistry public immutable registry;

    uint256 public nextInvoiceId = 1;
    uint256 public nextMandateId = 1;

    mapping(uint256 => Invoice) public invoices;
    mapping(uint256 => Mandate) public mandates;

    constructor(address token_, address registry_) {
        if (token_ == address(0) || registry_ == address(0)) revert ZeroAddress();
        token = IERC20(token_);
        registry = PayeeRegistry(registry_);
    }

    // --------------------------------------------------------------- invoices
    /// @notice Create an invoice for a registered payee. Callable by anyone
    ///         (e.g. the payee itself, a billing service, or an agent), but
    ///         the recipient must hold a name in PayeeRegistry — payments can
    ///         never be routed to an unverified address. Amount is binding.
    function createInvoice(address payee, uint256 amount, string calldata memo)
        external
        returns (uint256 invoiceId)
    {
        if (payee == address(0)) revert ZeroAddress();
        if (!registry.isRegistered(payee)) revert PayeeNotRegistered(payee);
        if (amount == 0) revert ZeroAmount();

        invoiceId = nextInvoiceId++;
        invoices[invoiceId] = Invoice({
            payee: payee, amount: amount, memo: memo, paid: false, paidBy: address(0), mandateId: 0
        });

        emit InvoiceCreated(invoiceId, payee, amount, memo);
    }

    // --------------------------------------------------------------- mandates
    /// @notice Create a scoped mandate: `agent` may pay invoices for `payee`
    ///         only, at most `perTxCap` per payment and `totalCap` overall,
    ///         until `expiry` (unix timestamp, 0 = no expiry). The payee must
    ///         be registered in PayeeRegistry. msg.sender becomes the owner.
    function createMandate(address agent, address payee, uint256 perTxCap, uint256 totalCap, uint64 expiry)
        external
        returns (uint256 mandateId)
    {
        if (agent == address(0) || payee == address(0)) revert ZeroAddress();
        if (!registry.isRegistered(payee)) revert PayeeNotRegistered(payee);
        if (perTxCap == 0 || totalCap == 0 || perTxCap > totalCap) revert InvalidCap();
        if (expiry != 0 && expiry <= block.timestamp) revert MandateExpired(0);

        mandateId = nextMandateId++;
        mandates[mandateId] = Mandate({
            owner: msg.sender,
            agent: agent,
            payee: payee,
            perTxCap: perTxCap,
            totalCap: totalCap,
            spent: 0,
            escrowBalance: 0,
            expiry: expiry,
            revoked: false
        });

        emit MandateCreated(mandateId, msg.sender, agent, payee, perTxCap, totalCap, expiry);
    }

    /// @notice Fund a mandate's escrow by pulling tokens from its owner
    ///         (requires prior ERC-20 approval to this contract).
    function fundMandate(uint256 mandateId, uint256 amount) external nonReentrant {
        Mandate storage m = _mandate(mandateId);
        if (msg.sender != m.owner) revert NotMandateOwner(mandateId);
        if (m.revoked) revert MandateRevokedError(mandateId);
        if (_isExpired(m)) revert MandateExpired(mandateId);
        if (amount == 0) revert ZeroAmount();

        m.escrowBalance += amount;
        token.safeTransferFrom(msg.sender, address(this), amount);

        emit MandateFunded(mandateId, msg.sender, amount, m.escrowBalance);
    }

    // --------------------------------------------------------------- payments
    /// @notice Pay an invoice from a mandate's escrow. Only the mandate's
    ///         agent may call this. Every scope check is enforced on-chain:
    ///         mandate active, invoice unpaid, payee match, per-tx cap,
    ///         total cap, escrow sufficiency.
    function agentPay(uint256 mandateId, uint256 invoiceId) external nonReentrant {
        Mandate storage m = _mandate(mandateId);
        if (msg.sender != m.agent) revert NotMandateAgent(mandateId);
        _executePayment(m, mandateId, invoiceId, msg.sender);
    }

    /// @notice Pay an invoice directly as the mandate's owner, using the
    ///         escrow of a mandate they own for that invoice's payee. Same
    ///         binding checks as agentPay (caps included).
    function ownerPay(uint256 mandateId, uint256 invoiceId) external nonReentrant {
        Mandate storage m = _mandate(mandateId);
        if (msg.sender != m.owner) revert NotMandateOwner(mandateId);
        _executePayment(m, mandateId, invoiceId, msg.sender);
    }

    // ---------------------------------------------------------------- revoke
    /// @notice Revoke a mandate instantly. The agent can no longer pay from
    ///         it; the owner can then withdraw the remaining escrow.
    function revokeMandate(uint256 mandateId) external {
        Mandate storage m = _mandate(mandateId);
        if (msg.sender != m.owner) revert NotMandateOwner(mandateId);
        if (m.revoked) revert MandateRevokedError(mandateId);

        m.revoked = true;
        emit MandateRevoked(mandateId, msg.sender);
    }

    /// @notice Return a mandate's remaining escrow to its owner. Only after
    ///         the mandate is revoked or expired.
    function withdrawEscrow(uint256 mandateId) external nonReentrant {
        Mandate storage m = _mandate(mandateId);
        if (msg.sender != m.owner) revert NotMandateOwner(mandateId);
        if (!m.revoked && !_isExpired(m)) revert MandateStillActive(mandateId);
        uint256 amount = m.escrowBalance;
        if (amount == 0) revert NoEscrow(mandateId);

        m.escrowBalance = 0;
        token.safeTransfer(msg.sender, amount);

        emit EscrowWithdrawn(mandateId, msg.sender, amount);
    }

    // ------------------------------------------------------------------ views
    function getInvoice(uint256 invoiceId) external view returns (Invoice memory) {
        if (invoiceId == 0 || invoiceId >= nextInvoiceId) revert InvoiceNotFound(invoiceId);
        return invoices[invoiceId];
    }

    function getMandate(uint256 mandateId) external view returns (Mandate memory) {
        if (mandateId == 0 || mandateId >= nextMandateId) revert MandateNotFound(mandateId);
        return mandates[mandateId];
    }

    function isMandateActive(uint256 mandateId) external view returns (bool) {
        if (mandateId == 0 || mandateId >= nextMandateId) return false;
        Mandate storage m = mandates[mandateId];
        return !m.revoked && !_isExpired(m);
    }

    // ---------------------------------------------------------------- internal
    function _mandate(uint256 mandateId) internal view returns (Mandate storage) {
        if (mandateId == 0 || mandateId >= nextMandateId) revert MandateNotFound(mandateId);
        return mandates[mandateId];
    }

    function _isExpired(Mandate storage m) internal view returns (bool) {
        return m.expiry != 0 && block.timestamp >= m.expiry;
    }

    /// @dev Checks-effects-interactions: all scope checks first, state updated
    ///      before the external token transfer.
    function _executePayment(Mandate storage m, uint256 mandateId, uint256 invoiceId, address payer) internal {
        if (m.revoked) revert MandateRevokedError(mandateId);
        if (_isExpired(m)) revert MandateExpired(mandateId);
        if (invoiceId == 0 || invoiceId >= nextInvoiceId) revert InvoiceNotFound(invoiceId);

        Invoice storage inv = invoices[invoiceId];
        if (inv.paid) revert InvoiceAlreadyPaid(invoiceId);
        if (inv.payee != m.payee) revert PayeeMismatch(mandateId, invoiceId);
        if (inv.amount > m.perTxCap) revert OverPerTxCap(inv.amount, m.perTxCap);
        if (m.spent + inv.amount > m.totalCap) revert OverTotalCap(m.spent, inv.amount, m.totalCap);
        if (m.escrowBalance < inv.amount) revert InsufficientEscrow(m.escrowBalance, inv.amount);

        // effects
        inv.paid = true;
        inv.paidBy = payer;
        inv.mandateId = mandateId;
        m.spent += inv.amount;
        m.escrowBalance -= inv.amount;

        // interaction
        token.safeTransfer(inv.payee, inv.amount);

        emit PaymentExecuted(mandateId, invoiceId, payer, inv.payee, inv.amount);
    }
}
