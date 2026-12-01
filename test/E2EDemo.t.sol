// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {PayeeRegistry} from "../src/PayeeRegistry.sol";
import {MandatePay} from "../src/MandatePay.sol";
import {MockUSD8} from "./MockUSD8.sol";

/// @notice The exact demo flow used in the pitch / demo video, with the
///         demo numbers: payee "acme-studio", invoice 120 tUSD8, mandate
///         per-tx cap 150, total cap 300, expiry +7 days, escrow funded
///         with 300, agent pays -> payee receives exactly 120 and the
///         invoice is marked paid.
///
///         Two modes, same assertions:
///           - E2ELocalDemoTest: plain anvil/local chain with MockUSD8.
///           - E2EForkDemoTest:  Aevum fork (run with --fork-url
///             https://rpc-test.qday.info) against the REAL tUSD8
///             contract. Balances are set with the `deal` cheatcode on
///             the local fork only — no real transactions are sent.
///         script/e2e-local.sh picks the mode automatically.
abstract contract DemoFlow is Test {
    PayeeRegistry internal registry;
    MandatePay internal pay;
    IERC20 internal token;

    address internal owner = makeAddr("owner");
    address internal agent = makeAddr("agent");
    address internal payee = makeAddr("payee");

    uint256 internal constant INVOICE_AMOUNT = 120e6; // 120 tUSD8
    uint256 internal constant PER_TX_CAP = 150e6; // 150 tUSD8
    uint256 internal constant TOTAL_CAP = 300e6; // 300 tUSD8
    uint256 internal constant FUND_AMOUNT = 300e6; // 300 tUSD8 escrow

    function _runDemoFlow() internal {
        // 1. Confirmation of Payee: payee registers its name.
        vm.prank(payee);
        registry.registerPayee("acme-studio");
        assertEq(registry.resolve("acme-studio"), payee);

        // 2. Binding invoice: 120 tUSD8 to the registered payee.
        uint256 invoiceId = pay.createInvoice(payee, INVOICE_AMOUNT, "INV-0142 - Acme Studio services");
        assertEq(pay.getInvoice(invoiceId).amount, INVOICE_AMOUNT);
        assertFalse(pay.getInvoice(invoiceId).paid);

        // 3-4. Owner creates the scoped mandate and funds its escrow.
        uint64 expiry = uint64(block.timestamp + 7 days);
        vm.startPrank(owner);
        uint256 mandateId = pay.createMandate(agent, payee, PER_TX_CAP, TOTAL_CAP, expiry);
        token.approve(address(pay), FUND_AMOUNT);
        pay.fundMandate(mandateId, FUND_AMOUNT);
        vm.stopPrank();
        assertEq(pay.getMandate(mandateId).escrowBalance, FUND_AMOUNT);
        assertTrue(pay.isMandateActive(mandateId));

        // 5. Agent pays the invoice from escrow, inside every scope check.
        uint256 payeeBefore = token.balanceOf(payee);
        vm.expectEmit(true, true, false, true, address(pay));
        emit MandatePay.PaymentExecuted(mandateId, invoiceId, agent, payee, INVOICE_AMOUNT);
        vm.prank(agent);
        pay.agentPay(mandateId, invoiceId);

        // Assertions: payee +120 exactly, invoice paid, books balanced.
        assertEq(token.balanceOf(payee), payeeBefore + INVOICE_AMOUNT);
        MandatePay.Invoice memory inv = pay.getInvoice(invoiceId);
        assertTrue(inv.paid);
        assertEq(inv.paidBy, agent);
        assertEq(inv.mandateId, mandateId);
        MandatePay.Mandate memory m = pay.getMandate(mandateId);
        assertEq(m.spent, INVOICE_AMOUNT);
        assertEq(m.escrowBalance, FUND_AMOUNT - INVOICE_AMOUNT);
    }
}

/// @notice Local mode: MockUSD8 on a plain local chain (anvil / forge test).
contract E2ELocalDemoTest is DemoFlow {
    function setUp() public {
        registry = new PayeeRegistry();
        MockUSD8 mock = new MockUSD8();
        pay = new MandatePay(address(mock), address(registry));
        token = IERC20(address(mock));
        mock.mint(owner, 1_000e6);
    }

    function test_E2EDemo_LocalMock() public {
        _runDemoFlow();
    }
}

/// @notice Fork mode: real tUSD8 on an Aevum fork. Run via
///         `forge test --match-contract E2EForkDemoTest --fork-url https://rpc-test.qday.info`
///         The owner balance is created with the `deal` cheatcode, which
///         only rewrites storage on the local fork — nothing is broadcast.
contract E2EForkDemoTest is DemoFlow {
    address internal constant TUSD8 = 0x456569838f1d43009A91ebA4263147Afd7233483;

    function setUp() public {
        // Guard: this test only makes sense on the Aevum fork (chain 44005).
        vm.skip(block.chainid != 44005);
        registry = new PayeeRegistry();
        pay = new MandatePay(TUSD8, address(registry));
        token = IERC20(TUSD8);
        deal(TUSD8, owner, 1_000e6);
        assertEq(token.balanceOf(owner), 1_000e6);
    }

    function test_E2EDemo_ForkRealTUSD8() public {
        _runDemoFlow();
    }
}
