// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test, console} from "forge-std/Test.sol";
import {AgentPay} from "../src/AgentPay.sol";
import {MockTUSD8} from "../src/MockTUSD8.sol";

/// @title AgentPay unit + integration tests
/// @notice Amounts are tUSD8 with 6 decimals (1 tUSD8 == 1e6 base units).
contract AgentPayTest is Test {
    MockTUSD8 internal token;
    AgentPay internal pay;

    address internal principal = makeAddr("principal");
    address internal agent = makeAddr("agent");
    address internal merchant = makeAddr("merchant");
    address internal stranger = makeAddr("stranger");

    uint256 internal constant BUDGET = 1_000e6; // 1,000 tUSD8
    uint256 internal constant CAP = 400e6; // 400 tUSD8 per invoice
    uint256 internal constant DURATION = 7 days;

    bytes32 internal constant INV_A = bytes32("invoice-A");
    bytes32 internal constant INV_B = bytes32("invoice-B");

    function setUp() public {
        token = new MockTUSD8();
        pay = new AgentPay(address(token));
        // Fund the principal generously; each test approves what it needs.
        token.mint(principal, 1_000_000e6);
    }

    // ------------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------------

    /// @notice Create a standard session (budget 1,000 / cap 400 / 7 days).
    function _createSession() internal returns (uint256 sessionId) {
        return _createSessionWith(BUDGET, CAP, DURATION);
    }

    function _createSessionWith(uint256 budget, uint256 cap, uint256 duration)
        internal
        returns (uint256 sessionId)
    {
        vm.startPrank(principal);
        token.approve(address(pay), budget);
        sessionId = pay.createSession(agent, merchant, budget, cap, duration);
        vm.stopPrank();
    }

    function _createInvoice(uint256 sessionId, bytes32 id, uint256 amount) internal {
        vm.prank(merchant);
        pay.createInvoice(sessionId, id, amount);
    }

    function _settle(uint256 sessionId, bytes32 id) internal {
        vm.prank(agent);
        pay.settleInvoice(sessionId, id);
    }

    // ------------------------------------------------------------------------
    // createSession
    // ------------------------------------------------------------------------

    function test_CreateSession_HappyPath() public {
        vm.startPrank(principal);
        token.approve(address(pay), BUDGET);

        vm.expectEmit(true, true, true, true, address(pay));
        emit AgentPay.SessionCreated(0, principal, agent, merchant, BUDGET, CAP, block.timestamp + DURATION);
        uint256 sessionId = pay.createSession(agent, merchant, BUDGET, CAP, DURATION);
        vm.stopPrank();

        assertEq(sessionId, 0);
        AgentPay.Session memory s = pay.getSession(sessionId);
        assertEq(s.principal, principal);
        assertEq(s.agent, agent);
        assertEq(s.merchant, merchant);
        assertEq(s.budget, BUDGET);
        assertEq(s.spent, 0);
        assertEq(s.perTxCap, CAP);
        assertEq(s.expiresAt, block.timestamp + DURATION);
        assertFalse(s.revoked);

        assertEq(token.balanceOf(address(pay)), BUDGET);
        assertEq(token.balanceOf(principal), 1_000_000e6 - BUDGET);
        assertEq(pay.remainingBudget(sessionId), BUDGET);
        assertTrue(pay.isActive(sessionId));
    }

    function test_CreateSession_RevertZeroBudget() public {
        vm.startPrank(principal);
        token.approve(address(pay), 1);
        vm.expectRevert(AgentPay.ZeroBudget.selector);
        pay.createSession(agent, merchant, 0, CAP, DURATION);
        vm.stopPrank();
    }

    function test_CreateSession_RevertZeroPerTxCap() public {
        vm.startPrank(principal);
        token.approve(address(pay), BUDGET);
        vm.expectRevert(AgentPay.ZeroPerTxCap.selector);
        pay.createSession(agent, merchant, BUDGET, 0, DURATION);
        vm.stopPrank();
    }

    function test_CreateSession_RevertPerTxCapExceedsBudget() public {
        vm.startPrank(principal);
        token.approve(address(pay), BUDGET);
        vm.expectRevert(AgentPay.PerTxCapExceedsBudget.selector);
        pay.createSession(agent, merchant, BUDGET, BUDGET + 1, DURATION);
        vm.stopPrank();
    }

    function test_CreateSession_RevertZeroAgent() public {
        vm.startPrank(principal);
        token.approve(address(pay), BUDGET);
        vm.expectRevert(AgentPay.ZeroAgent.selector);
        pay.createSession(address(0), merchant, BUDGET, CAP, DURATION);
        vm.stopPrank();
    }

    function test_CreateSession_RevertZeroMerchant() public {
        vm.startPrank(principal);
        token.approve(address(pay), BUDGET);
        vm.expectRevert(AgentPay.ZeroMerchant.selector);
        pay.createSession(agent, address(0), BUDGET, CAP, DURATION);
        vm.stopPrank();
    }

    function test_CreateSession_RevertZeroDuration() public {
        vm.startPrank(principal);
        token.approve(address(pay), BUDGET);
        vm.expectRevert(AgentPay.ZeroDuration.selector);
        pay.createSession(agent, merchant, BUDGET, CAP, 0);
        vm.stopPrank();
    }

    function test_CreateSession_RevertInsufficientAllowance() public {
        vm.startPrank(principal);
        token.approve(address(pay), BUDGET - 1); // 1 base unit short
        vm.expectRevert(); // SafeERC20 bubbles the ERC20 allowance error
        pay.createSession(agent, merchant, BUDGET, CAP, DURATION);
        vm.stopPrank();
    }

    function test_CreateSession_RevertInsufficientBalance() public {
        address poor = makeAddr("poor");
        vm.startPrank(poor);
        token.approve(address(pay), BUDGET);
        vm.expectRevert(); // SafeERC20 bubbles the ERC20 balance error
        pay.createSession(agent, merchant, BUDGET, CAP, DURATION);
        vm.stopPrank();
    }

    function test_CreateSession_SecondSessionIdIncrements() public {
        uint256 first = _createSession();
        uint256 second = _createSession();
        assertEq(first, 0);
        assertEq(second, 1);
        assertEq(pay.nextSessionId(), 2);
        assertEq(token.balanceOf(address(pay)), 2 * BUDGET);
    }

    function test_CreateSession_PerTxCapEqualsBudgetAllowed() public {
        uint256 sessionId = _createSessionWith(BUDGET, BUDGET, DURATION);
        assertEq(pay.getSession(sessionId).perTxCap, BUDGET);
    }

    function test_CreateSession_PausedReverts() public {
        pay.pause();
        vm.startPrank(principal);
        token.approve(address(pay), BUDGET);
        vm.expectRevert();
        pay.createSession(agent, merchant, BUDGET, CAP, DURATION);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------------
    // createInvoice
    // ------------------------------------------------------------------------

    function test_CreateInvoice_HappyPath() public {
        uint256 sessionId = _createSession();

        vm.expectEmit(true, true, true, true, address(pay));
        emit AgentPay.InvoiceCreated(sessionId, INV_A, merchant, 100e6);
        _createInvoice(sessionId, INV_A, 100e6);

        AgentPay.Invoice memory inv = pay.getInvoice(sessionId, INV_A);
        assertEq(inv.id, INV_A);
        assertEq(inv.sessionId, sessionId);
        assertEq(inv.merchant, merchant);
        assertEq(inv.amount, 100e6);
        assertFalse(inv.paid);
        assertEq(inv.createdAt, block.timestamp);
        assertTrue(pay.invoiceExists(sessionId, INV_A));
    }

    function test_CreateInvoice_RevertNotMerchant() public {
        uint256 sessionId = _createSession();
        vm.prank(stranger);
        vm.expectRevert(AgentPay.NotMerchant.selector);
        pay.createInvoice(sessionId, INV_A, 100e6);
    }

    function test_CreateInvoice_RevertAmountExceedsCap() public {
        uint256 sessionId = _createSession();
        vm.prank(merchant);
        vm.expectRevert(AgentPay.AmountExceedsCap.selector);
        pay.createInvoice(sessionId, INV_A, CAP + 1);
    }

    function test_CreateInvoice_AmountExactlyAtCapAllowed() public {
        uint256 sessionId = _createSession();
        _createInvoice(sessionId, INV_A, CAP);
        assertEq(pay.getInvoice(sessionId, INV_A).amount, CAP);
    }

    function test_CreateInvoice_RevertZeroAmount() public {
        uint256 sessionId = _createSession();
        vm.prank(merchant);
        vm.expectRevert(AgentPay.ZeroAmount.selector);
        pay.createInvoice(sessionId, INV_A, 0);
    }

    function test_CreateInvoice_RevertDuplicateId() public {
        uint256 sessionId = _createSession();
        _createInvoice(sessionId, INV_A, 100e6);
        vm.prank(merchant);
        vm.expectRevert(AgentPay.DuplicateInvoice.selector);
        pay.createInvoice(sessionId, INV_A, 50e6);
    }

    function test_CreateInvoice_RevertBadSession() public {
        vm.prank(merchant);
        vm.expectRevert(AgentPay.SessionNotFound.selector);
        pay.createInvoice(999, INV_A, 100e6);
    }

    function test_CreateInvoice_RevertExpiredSession() public {
        uint256 sessionId = _createSession();
        vm.warp(block.timestamp + DURATION + 1);
        vm.prank(merchant);
        vm.expectRevert(AgentPay.SessionExpired.selector);
        pay.createInvoice(sessionId, INV_A, 100e6);
    }

    function test_CreateInvoice_RevertRevokedSession() public {
        uint256 sessionId = _createSession();
        vm.prank(principal);
        pay.revokeSession(sessionId);
        vm.prank(merchant);
        vm.expectRevert(AgentPay.SessionRevokedError.selector);
        pay.createInvoice(sessionId, INV_A, 100e6);
    }

    function test_CreateInvoice_SameIdInDifferentSessionsAllowed() public {
        uint256 s1 = _createSession();
        uint256 s2 = _createSession();
        _createInvoice(s1, INV_A, 100e6);
        _createInvoice(s2, INV_A, 100e6); // same id, different session: fine
        assertEq(pay.getInvoice(s2, INV_A).amount, 100e6);
    }

    // ------------------------------------------------------------------------
    // settleInvoice
    // ------------------------------------------------------------------------

    function test_Settle_HappyPath() public {
        uint256 sessionId = _createSession();
        _createInvoice(sessionId, INV_A, 250e6);
        uint256 merchantBefore = token.balanceOf(merchant);

        vm.expectEmit(true, true, true, true, address(pay));
        emit AgentPay.PaymentSettled(sessionId, INV_A, merchant, 250e6, block.timestamp);
        _settle(sessionId, INV_A);

        assertEq(token.balanceOf(merchant), merchantBefore + 250e6);
        assertEq(token.balanceOf(address(pay)), BUDGET - 250e6);
        assertEq(pay.getSession(sessionId).spent, 250e6);
        assertEq(pay.remainingBudget(sessionId), BUDGET - 250e6);
        assertTrue(pay.getInvoice(sessionId, INV_A).paid);
    }

    function test_Settle_RevertNotAgent() public {
        uint256 sessionId = _createSession();
        _createInvoice(sessionId, INV_A, 100e6);
        vm.prank(stranger);
        vm.expectRevert(AgentPay.NotAgent.selector);
        pay.settleInvoice(sessionId, INV_A);
    }

    function test_Settle_RevertMerchantCannotSettleOwnInvoice() public {
        uint256 sessionId = _createSession();
        _createInvoice(sessionId, INV_A, 100e6);
        vm.prank(merchant);
        vm.expectRevert(AgentPay.NotAgent.selector);
        pay.settleInvoice(sessionId, INV_A);
    }

    function test_Settle_RevertAlreadyPaid_Idempotency() public {
        uint256 sessionId = _createSession();
        _createInvoice(sessionId, INV_A, 100e6);
        _settle(sessionId, INV_A);
        uint256 merchantBalance = token.balanceOf(merchant);

        vm.prank(agent);
        vm.expectRevert(AgentPay.InvoiceAlreadyPaid.selector);
        pay.settleInvoice(sessionId, INV_A);

        // The failed retry paid nothing extra.
        assertEq(token.balanceOf(merchant), merchantBalance);
        assertEq(pay.getSession(sessionId).spent, 100e6);
    }

    function test_Settle_RevertInvoiceNotFound() public {
        uint256 sessionId = _createSession();
        vm.prank(agent);
        vm.expectRevert(AgentPay.InvoiceNotFound.selector);
        pay.settleInvoice(sessionId, INV_A);
    }

    function test_Settle_RevertExpired() public {
        uint256 sessionId = _createSession();
        _createInvoice(sessionId, INV_A, 100e6);
        vm.warp(block.timestamp + DURATION + 1);
        vm.prank(agent);
        vm.expectRevert(AgentPay.SessionExpired.selector);
        pay.settleInvoice(sessionId, INV_A);
    }

    function test_Settle_RevertRevoked() public {
        uint256 sessionId = _createSession();
        _createInvoice(sessionId, INV_A, 100e6);
        vm.prank(principal);
        pay.revokeSession(sessionId);
        vm.prank(agent);
        vm.expectRevert(AgentPay.SessionRevokedError.selector);
        pay.settleInvoice(sessionId, INV_A);
    }

    function test_Settle_RevertBudgetExceeded() public {
        // Budget 1,000, cap 400: two 400 invoices settle, a third 400 would
        // push spent to 1,200 > budget, so its settle must revert — even
        // though each invoice individually fits the per-tx cap.
        uint256 sessionId = _createSession();
        _createInvoice(sessionId, INV_A, 400e6);
        _createInvoice(sessionId, INV_B, 400e6);
        _createInvoice(sessionId, bytes32("invoice-C"), 400e6);
        _settle(sessionId, INV_A);
        _settle(sessionId, INV_B);
        assertEq(pay.remainingBudget(sessionId), 200e6);

        vm.prank(agent);
        vm.expectRevert(AgentPay.BudgetExceeded.selector);
        pay.settleInvoice(sessionId, bytes32("invoice-C"));
    }

    function test_Settle_ExactBudgetDrainAllowed() public {
        uint256 sessionId = _createSessionWith(800e6, 400e6, DURATION);
        _createInvoice(sessionId, INV_A, 400e6);
        _createInvoice(sessionId, INV_B, 400e6);
        _settle(sessionId, INV_A);
        _settle(sessionId, INV_B);
        assertEq(pay.remainingBudget(sessionId), 0);
        assertEq(token.balanceOf(address(pay)), 0);
    }

    function test_Settle_RevertPaused() public {
        uint256 sessionId = _createSession();
        _createInvoice(sessionId, INV_A, 100e6);
        pay.pause();
        vm.prank(agent);
        vm.expectRevert();
        pay.settleInvoice(sessionId, INV_A);
    }

    // ------------------------------------------------------------------------
    // revokeSession
    // ------------------------------------------------------------------------

    function test_Revoke_HappyPath_PartialRefund() public {
        uint256 sessionId = _createSession();
        _createInvoice(sessionId, INV_A, 250e6);
        _settle(sessionId, INV_A);
        uint256 principalBefore = token.balanceOf(principal);

        vm.expectEmit(true, true, false, true, address(pay));
        emit AgentPay.SessionRevoked(sessionId, principal, 750e6);
        vm.prank(principal);
        pay.revokeSession(sessionId);

        assertEq(token.balanceOf(principal), principalBefore + 750e6);
        assertEq(token.balanceOf(address(pay)), 0);
        assertTrue(pay.getSession(sessionId).revoked);
        assertFalse(pay.isActive(sessionId));
    }

    function test_Revoke_RevertNotPrincipal() public {
        uint256 sessionId = _createSession();
        vm.prank(agent);
        vm.expectRevert(AgentPay.NotPrincipal.selector);
        pay.revokeSession(sessionId);
    }

    function test_Revoke_RevertAlreadyRevoked() public {
        uint256 sessionId = _createSession();
        vm.prank(principal);
        pay.revokeSession(sessionId);
        vm.prank(principal);
        vm.expectRevert(AgentPay.AlreadyRevoked.selector);
        pay.revokeSession(sessionId);
    }

    function test_Revoke_FullRefundWhenNothingSpent() public {
        uint256 sessionId = _createSession();
        uint256 principalBefore = token.balanceOf(principal);
        vm.prank(principal);
        pay.revokeSession(sessionId);
        assertEq(token.balanceOf(principal), principalBefore + BUDGET);
    }

    function test_Revoke_WorksWhilePaused() public {
        // Revocation is the escape hatch: a principal can always pull the
        // unspent remainder out, even during an emergency pause.
        uint256 sessionId = _createSession();
        pay.pause();
        uint256 principalBefore = token.balanceOf(principal);
        vm.prank(principal);
        pay.revokeSession(sessionId);
        assertEq(token.balanceOf(principal), principalBefore + BUDGET);
    }

    function test_Revoke_RevertBadSession() public {
        vm.prank(principal);
        vm.expectRevert(AgentPay.SessionNotFound.selector);
        pay.revokeSession(999);
    }

    // ------------------------------------------------------------------------
    // refundExpired
    // ------------------------------------------------------------------------

    function test_RefundExpired_HappyPath() public {
        uint256 sessionId = _createSession();
        _createInvoice(sessionId, INV_A, 300e6);
        _settle(sessionId, INV_A);
        vm.warp(block.timestamp + DURATION + 1);
        uint256 principalBefore = token.balanceOf(principal);

        vm.expectEmit(true, true, false, true, address(pay));
        emit AgentPay.SessionRefunded(sessionId, principal, 700e6);
        pay.refundExpired(sessionId);

        assertEq(token.balanceOf(principal), principalBefore + 700e6);
        assertEq(token.balanceOf(address(pay)), 0);
        assertTrue(pay.getSession(sessionId).revoked);
    }

    function test_RefundExpired_RevertNotExpired() public {
        uint256 sessionId = _createSession();
        vm.expectRevert(AgentPay.SessionNotExpired.selector);
        pay.refundExpired(sessionId);
    }

    function test_RefundExpired_RevertAlreadyRevoked() public {
        uint256 sessionId = _createSession();
        vm.prank(principal);
        pay.revokeSession(sessionId);
        vm.warp(block.timestamp + DURATION + 1);
        vm.expectRevert(AgentPay.AlreadyRevoked.selector);
        pay.refundExpired(sessionId);
    }

    function test_RefundExpired_AnyoneCanCall() public {
        uint256 sessionId = _createSession();
        vm.warp(block.timestamp + DURATION + 1);
        uint256 principalBefore = token.balanceOf(principal);
        vm.prank(stranger); // not the principal — still allowed
        pay.refundExpired(sessionId);
        assertEq(token.balanceOf(principal), principalBefore + BUDGET);
    }

    function test_RefundExpired_SecondCallReverts() public {
        uint256 sessionId = _createSession();
        vm.warp(block.timestamp + DURATION + 1);
        pay.refundExpired(sessionId);
        vm.expectRevert(AgentPay.AlreadyRevoked.selector);
        pay.refundExpired(sessionId);
    }

    // ------------------------------------------------------------------------
    // topUp
    // ------------------------------------------------------------------------

    function test_TopUp_HappyPath() public {
        uint256 sessionId = _createSession();
        vm.startPrank(principal);
        token.approve(address(pay), 500e6);
        vm.expectEmit(true, false, false, true, address(pay));
        emit AgentPay.SessionToppedUp(sessionId, 500e6, BUDGET + 500e6);
        pay.topUp(sessionId, 500e6);
        vm.stopPrank();

        assertEq(pay.getSession(sessionId).budget, BUDGET + 500e6);
        assertEq(pay.remainingBudget(sessionId), BUDGET + 500e6);
        assertEq(token.balanceOf(address(pay)), BUDGET + 500e6);
    }

    function test_TopUp_EnablesLargerSettlement() public {
        // Drain the session, top up, then settle one more invoice.
        uint256 sessionId = _createSessionWith(800e6, 400e6, DURATION);
        _createInvoice(sessionId, INV_A, 400e6);
        _createInvoice(sessionId, INV_B, 400e6);
        _settle(sessionId, INV_A);
        _settle(sessionId, INV_B);

        vm.startPrank(principal);
        token.approve(address(pay), 400e6);
        pay.topUp(sessionId, 400e6);
        vm.stopPrank();

        _createInvoice(sessionId, bytes32("invoice-C"), 400e6);
        _settle(sessionId, bytes32("invoice-C"));
        assertEq(pay.getSession(sessionId).spent, 1_200e6);
    }

    function test_TopUp_RevertNotPrincipal() public {
        uint256 sessionId = _createSession();
        vm.prank(agent);
        vm.expectRevert(AgentPay.NotPrincipal.selector);
        pay.topUp(sessionId, 100e6);
    }

    function test_TopUp_RevertZeroAmount() public {
        uint256 sessionId = _createSession();
        vm.prank(principal);
        vm.expectRevert(AgentPay.ZeroAmount.selector);
        pay.topUp(sessionId, 0);
    }

    function test_TopUp_RevertExpired() public {
        uint256 sessionId = _createSession();
        vm.warp(block.timestamp + DURATION + 1);
        vm.prank(principal);
        vm.expectRevert(AgentPay.SessionExpired.selector);
        pay.topUp(sessionId, 100e6);
    }

    function test_TopUp_RevertRevoked() public {
        uint256 sessionId = _createSession();
        vm.prank(principal);
        pay.revokeSession(sessionId);
        vm.prank(principal);
        vm.expectRevert(AgentPay.SessionRevokedError.selector);
        pay.topUp(sessionId, 100e6);
    }

    function test_TopUp_RevertPaused() public {
        uint256 sessionId = _createSession();
        pay.pause();
        vm.prank(principal);
        vm.expectRevert();
        pay.topUp(sessionId, 100e6);
    }

    // ------------------------------------------------------------------------
    // Pause / ownership
    // ------------------------------------------------------------------------

    function test_Pause_OnlyOwner() public {
        vm.prank(stranger);
        vm.expectRevert();
        pay.pause();
    }

    function test_Unpause_OnlyOwner() public {
        pay.pause();
        vm.prank(stranger);
        vm.expectRevert();
        pay.unpause();
    }

    function test_Pause_UnpauseResumesFlow() public {
        uint256 sessionId = _createSession();
        _createInvoice(sessionId, INV_A, 100e6);
        pay.pause();
        vm.prank(agent);
        vm.expectRevert();
        pay.settleInvoice(sessionId, INV_A);

        pay.unpause();
        _settle(sessionId, INV_A);
        assertTrue(pay.getInvoice(sessionId, INV_A).paid);
    }

    // ------------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------------

    function test_GetSession_RevertNotFound() public {
        vm.expectRevert(AgentPay.SessionNotFound.selector);
        pay.getSession(999);
    }

    function test_GetInvoice_RevertNotFound() public {
        uint256 sessionId = _createSession();
        vm.expectRevert(AgentPay.InvoiceNotFound.selector);
        pay.getInvoice(sessionId, INV_A);
    }

    function test_RemainingBudgetAndIsActive() public {
        uint256 sessionId = _createSession();
        assertEq(pay.remainingBudget(sessionId), BUDGET);
        assertTrue(pay.isActive(sessionId));

        vm.warp(block.timestamp + DURATION);
        assertFalse(pay.isActive(sessionId)); // expired at exactly expiresAt
        assertTrue(pay.invoiceExists(sessionId, INV_A) == false);
    }

    function test_MockToken_HasSixDecimals() public view {
        assertEq(token.decimals(), 6);
        assertEq(token.symbol(), "tUSD8");
    }

    // ------------------------------------------------------------------------
    // Integration
    // ------------------------------------------------------------------------

    /// @notice The full x402-style flow end to end: principal funds a scoped
    ///  session, merchant invoices, agent settles, receipt is verifiable.
    function test_EndToEnd_FullFlow() public {
        uint256 principalBefore = token.balanceOf(principal);
        uint256 merchantBefore = token.balanceOf(merchant);

        uint256 sessionId = _createSession();
        assertEq(token.balanceOf(principal), principalBefore - BUDGET);

        _createInvoice(sessionId, INV_A, 250e6);
        _settle(sessionId, INV_A);

        // Merchant received exactly the invoice amount.
        assertEq(token.balanceOf(merchant), merchantBefore + 250e6);
        // Escrow holds the remainder; spent is tracked.
        assertEq(token.balanceOf(address(pay)), BUDGET - 250e6);
        assertEq(pay.getSession(sessionId).spent, 250e6);
        assertEq(pay.remainingBudget(sessionId), 750e6);
        // Receipt: invoice is paid, exactly once.
        assertTrue(pay.getInvoice(sessionId, INV_A).paid);
        // Session is still live for further invoices.
        assertTrue(pay.isActive(sessionId));

        // Principal revokes and gets the remainder back — nothing is lost.
        vm.prank(principal);
        pay.revokeSession(sessionId);
        assertEq(token.balanceOf(principal), principalBefore - 250e6);
        assertEq(token.balanceOf(address(pay)), 0);
    }

    /// @notice Several invoices drain one session; the final invoice that
    ///  would exceed the remaining budget must revert on settle.
    function test_MultiInvoice_UntilBudgetExhausted() public {
        uint256 sessionId = _createSession(); // budget 1,000, cap 400
        uint256 merchantBefore = token.balanceOf(merchant);

        bytes32[4] memory ids =
            [bytes32("m-1"), bytes32("m-2"), bytes32("m-3"), bytes32("m-4")];
        uint256[4] memory amounts = [uint256(400e6), uint256(400e6), uint256(150e6), uint256(100e6)];

        for (uint256 i = 0; i < 3; i++) {
            _createInvoice(sessionId, ids[i], amounts[i]);
            _settle(sessionId, ids[i]);
        }
        // Spent 950 of 1,000; 50 remains.
        assertEq(pay.getSession(sessionId).spent, 950e6);
        assertEq(pay.remainingBudget(sessionId), 50e6);
        assertEq(token.balanceOf(merchant), merchantBefore + 950e6);

        // A 100 tUSD8 invoice fits the per-tx cap but not the remainder.
        _createInvoice(sessionId, ids[3], amounts[3]);
        vm.prank(agent);
        vm.expectRevert(AgentPay.BudgetExceeded.selector);
        pay.settleInvoice(sessionId, ids[3]);

        // A 50 tUSD8 invoice settles fine and drains the session exactly.
        _createInvoice(sessionId, bytes32("m-5"), 50e6);
        _settle(sessionId, bytes32("m-5"));
        assertEq(pay.remainingBudget(sessionId), 0);
        assertEq(token.balanceOf(address(pay)), 0);
    }
}
