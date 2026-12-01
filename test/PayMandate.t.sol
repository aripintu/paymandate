// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {PayeeRegistry} from "../src/PayeeRegistry.sol";
import {MandatePay} from "../src/MandatePay.sol";
import {MockUSD8} from "./MockUSD8.sol";

contract PayMandateTest is Test {
    PayeeRegistry internal registry;
    MandatePay internal pay;
    MockUSD8 internal token;

    address internal owner = makeAddr("owner");
    address internal agent = makeAddr("agent");
    address internal payee = makeAddr("payee");
    address internal payee2 = makeAddr("payee2");
    address internal stranger = makeAddr("stranger");

    uint256 internal constant OWNER_BALANCE = 1_000e6; // 1,000 tUSD8
    uint256 internal constant FUND = 200e6; // 200 tUSD8 escrow

    function setUp() public {
        registry = new PayeeRegistry();
        token = new MockUSD8();
        pay = new MandatePay(address(token), address(registry));

        vm.prank(payee);
        registry.registerPayee("acme-services");
        vm.prank(payee2);
        registry.registerPayee("globex-labs");

        token.mint(owner, OWNER_BALANCE);
    }

    // ------------------------------------------------------------- helpers
    function _invoice(address to, uint256 amount) internal returns (uint256) {
        return pay.createInvoice(to, amount, "invoice");
    }

    /// @dev mandate: agent -> payee, perTx 50, total 120, expiry none; funded 200.
    function _fundedMandate() internal returns (uint256 mandateId) {
        vm.startPrank(owner);
        mandateId = pay.createMandate(agent, payee, 50e6, 120e6, 0);
        token.approve(address(pay), FUND);
        pay.fundMandate(mandateId, FUND);
        vm.stopPrank();
    }

    // ------------------------------------------------------- registry tests
    function test_Registry_RegisterResolveAndRename() public {
        assertTrue(registry.isRegistered(payee));
        assertEq(registry.resolve("acme-services"), payee);
        assertEq(registry.payeeNameOf(payee), "acme-services");

        vm.prank(payee);
        registry.renamePayee("acme-pro");
        assertEq(registry.resolve("acme-services"), address(0));
        assertEq(registry.resolve("acme-pro"), payee);
        assertEq(registry.payeeNameOf(payee), "acme-pro");
    }

    function test_Registry_NameTakenReverts() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(PayeeRegistry.NameTaken.selector, "acme-services"));
        registry.registerPayee("acme-services");
    }

    function test_Registry_DoubleRegisterReverts() public {
        vm.prank(payee);
        vm.expectRevert(PayeeRegistry.AlreadyRegistered.selector);
        registry.registerPayee("another-name");
    }

    function test_Registry_UnregisterFreesName() public {
        vm.prank(payee);
        registry.unregisterPayee();
        assertFalse(registry.isRegistered(payee));
        assertEq(registry.resolve("acme-services"), address(0));

        vm.prank(stranger);
        registry.registerPayee("acme-services");
        assertEq(registry.resolve("acme-services"), stranger);
    }

    // --------------------------------------------------------- happy path
    function test_HappyPath_AgentPaysInvoiceFromEscrow() public {
        uint256 invoiceId = _invoice(payee, 40e6);
        uint256 mandateId = _fundedMandate();

        assertEq(token.balanceOf(address(pay)), FUND);
        assertEq(token.balanceOf(owner), OWNER_BALANCE - FUND);

        vm.expectEmit(true, true, false, true, address(pay));
        emit MandatePay.PaymentExecuted(mandateId, invoiceId, agent, payee, 40e6);

        vm.prank(agent);
        pay.agentPay(mandateId, invoiceId);

        assertEq(token.balanceOf(payee), 40e6);
        assertEq(token.balanceOf(address(pay)), FUND - 40e6);

        MandatePay.Invoice memory inv = pay.getInvoice(invoiceId);
        assertTrue(inv.paid);
        assertEq(inv.paidBy, agent);
        assertEq(inv.mandateId, mandateId);

        MandatePay.Mandate memory m = pay.getMandate(mandateId);
        assertEq(m.spent, 40e6);
        assertEq(m.escrowBalance, FUND - 40e6);
    }

    function test_OwnerPay_DirectFromEscrow() public {
        uint256 invoiceId = _invoice(payee, 25e6);
        uint256 mandateId = _fundedMandate();

        vm.prank(owner);
        pay.ownerPay(mandateId, invoiceId);

        assertEq(token.balanceOf(payee), 25e6);
        assertTrue(pay.getInvoice(invoiceId).paid);
        assertEq(pay.getInvoice(invoiceId).paidBy, owner);
    }

    function test_RevokeThenWithdrawEscrow() public {
        uint256 mandateId = _fundedMandate();

        vm.startPrank(owner);
        pay.revokeMandate(mandateId);
        pay.withdrawEscrow(mandateId);
        vm.stopPrank();

        assertEq(token.balanceOf(owner), OWNER_BALANCE);
        assertEq(token.balanceOf(address(pay)), 0);
        assertFalse(pay.isMandateActive(mandateId));
    }

    // ------------------------------------------------------- failure cases
    function test_AgentPay_WrongAgentReverts() public {
        uint256 invoiceId = _invoice(payee, 10e6);
        uint256 mandateId = _fundedMandate();

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(MandatePay.NotMandateAgent.selector, mandateId));
        pay.agentPay(mandateId, invoiceId);
    }

    function test_AgentPay_OverPerTxCapReverts() public {
        uint256 invoiceId = _invoice(payee, 60e6); // per-tx cap is 50
        uint256 mandateId = _fundedMandate();

        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(MandatePay.OverPerTxCap.selector, 60e6, 50e6));
        pay.agentPay(mandateId, invoiceId);
    }

    function test_AgentPay_OverTotalCapReverts() public {
        uint256 mandateId = _fundedMandate(); // total cap 120
        uint256 inv1 = _invoice(payee, 50e6);
        uint256 inv2 = _invoice(payee, 50e6);
        uint256 inv3 = _invoice(payee, 30e6); // 50+50+30 = 130 > 120

        vm.startPrank(agent);
        pay.agentPay(mandateId, inv1);
        pay.agentPay(mandateId, inv2);
        vm.expectRevert(abi.encodeWithSelector(MandatePay.OverTotalCap.selector, 100e6, 30e6, 120e6));
        pay.agentPay(mandateId, inv3);
        vm.stopPrank();
    }

    function test_AgentPay_ExpiredMandateReverts() public {
        uint64 expiry = uint64(block.timestamp + 1 days);
        vm.prank(owner);
        uint256 mandateId = pay.createMandate(agent, payee, 50e6, 120e6, expiry);

        vm.startPrank(owner);
        token.approve(address(pay), FUND);
        pay.fundMandate(mandateId, FUND);
        vm.stopPrank();

        uint256 invoiceId = _invoice(payee, 10e6);
        vm.warp(expiry + 1);

        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(MandatePay.MandateExpired.selector, mandateId));
        pay.agentPay(mandateId, invoiceId);

        // owner can still recover the escrow after expiry
        vm.prank(owner);
        pay.withdrawEscrow(mandateId);
        assertEq(token.balanceOf(owner), OWNER_BALANCE);
    }

    function test_AgentPay_RevokedMandateReverts() public {
        uint256 invoiceId = _invoice(payee, 10e6);
        uint256 mandateId = _fundedMandate();

        vm.prank(owner);
        pay.revokeMandate(mandateId);

        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(MandatePay.MandateRevokedError.selector, mandateId));
        pay.agentPay(mandateId, invoiceId);
    }

    function test_AgentPay_DoublePayReverts() public {
        uint256 invoiceId = _invoice(payee, 10e6);
        uint256 mandateId = _fundedMandate();

        vm.startPrank(agent);
        pay.agentPay(mandateId, invoiceId);
        vm.expectRevert(abi.encodeWithSelector(MandatePay.InvoiceAlreadyPaid.selector, invoiceId));
        pay.agentPay(mandateId, invoiceId);
        vm.stopPrank();
    }

    function test_CreateInvoice_UnregisteredPayeeReverts() public {
        vm.expectRevert(abi.encodeWithSelector(MandatePay.PayeeNotRegistered.selector, stranger));
        pay.createInvoice(stranger, 10e6, "nope");
    }

    function test_CreateMandate_UnregisteredPayeeReverts() public {
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(MandatePay.PayeeNotRegistered.selector, stranger));
        pay.createMandate(agent, stranger, 50e6, 120e6, 0);
    }

    function test_AgentPay_PayeeMismatchReverts() public {
        uint256 invoiceId = _invoice(payee2, 10e6); // mandate is scoped to `payee`
        uint256 mandateId = _fundedMandate();

        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(MandatePay.PayeeMismatch.selector, mandateId, invoiceId));
        pay.agentPay(mandateId, invoiceId);
    }

    function test_AgentPay_InsufficientEscrowReverts() public {
        vm.startPrank(owner);
        uint256 mandateId = pay.createMandate(agent, payee, 50e6, 120e6, 0);
        token.approve(address(pay), 5e6);
        pay.fundMandate(mandateId, 5e6); // only 5 in escrow
        vm.stopPrank();

        uint256 invoiceId = _invoice(payee, 10e6);
        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(MandatePay.InsufficientEscrow.selector, 5e6, 10e6));
        pay.agentPay(mandateId, invoiceId);
    }

    function test_Withdraw_WhileActiveReverts() public {
        uint256 mandateId = _fundedMandate();
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(MandatePay.MandateStillActive.selector, mandateId));
        pay.withdrawEscrow(mandateId);
    }

    function test_Revoke_NonOwnerReverts() public {
        uint256 mandateId = _fundedMandate();
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(MandatePay.NotMandateOwner.selector, mandateId));
        pay.revokeMandate(mandateId);
    }
}
