// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {StdInvariant} from "forge-std/StdInvariant.sol";
import {AgentPay} from "../src/AgentPay.sol";
import {MockTUSD8} from "../src/MockTUSD8.sol";

/// @title Handler driving AgentPay through random sequences of calls
/// @notice The handler IS the principal and the agent; the merchant is a
///  fixed address it pranks as. It tracks every token movement in ghost
///  variables so the invariants can check conservation exactly.
contract AgentPayHandler is Test {
    AgentPay internal pay;
    MockTUSD8 internal token;

    address public merchant = makeAddr("merchant");

    uint256 public totalDeposited; // budgets + top-ups pulled into escrow
    uint256 public totalPaidOut; // tUSD8 sent to the merchant
    uint256 public totalRefunded; // tUSD8 returned to the principal
    uint256 public settleCalls; // successful settles (for double-pay check)

    uint256[] public sessionIds;
    // sessionId => invoice ids created in that session
    mapping(uint256 => bytes32[]) public sessionInvoices;
    // sessionId => invoice id => already settled (handler-side record)
    mapping(uint256 => mapping(bytes32 => bool)) public settledByHandler;

    uint256 internal _invoiceNonce;

    constructor(AgentPay _pay, MockTUSD8 _token) {
        pay = _pay;
        token = _token;
        token.mint(address(this), 1_000_000_000e6);
        token.approve(address(pay), type(uint256).max);
    }

    // -- actions the fuzzer can call ----------------------------------------

    function createSession(uint256 budget, uint256 cap, uint256 duration) external {
        budget = bound(budget, 1, 100_000e6);
        cap = bound(cap, 1, budget);
        duration = bound(duration, 1 hours, 30 days);
        uint256 sessionId = pay.createSession(address(this), merchant, budget, cap, duration);
        sessionIds.push(sessionId);
        totalDeposited += budget;
    }

    function createInvoice(uint256 sessionSeed, uint256 amount) external {
        if (sessionIds.length == 0) return;
        uint256 sessionId = sessionIds[sessionSeed % sessionIds.length];
        AgentPay.Session memory s = pay.getSession(sessionId);
        if (s.revoked || block.timestamp >= s.expiresAt) return;
        amount = bound(amount, 1, s.perTxCap);
        bytes32 id = bytes32(++_invoiceNonce);
        vm.prank(merchant);
        pay.createInvoice(sessionId, id, amount);
        sessionInvoices[sessionId].push(id);
    }

    function settleInvoice(uint256 sessionSeed, uint256 invoiceSeed) external {
        if (sessionIds.length == 0) return;
        uint256 sessionId = sessionIds[sessionSeed % sessionIds.length];
        bytes32[] storage ids = sessionInvoices[sessionId];
        if (ids.length == 0) return;
        bytes32 id = ids[invoiceSeed % ids.length];
        if (settledByHandler[sessionId][id]) return; // already settled once
        AgentPay.Session memory before = pay.getSession(sessionId);
        if (before.revoked || block.timestamp >= before.expiresAt) return;
        AgentPay.Invoice memory inv = pay.getInvoice(sessionId, id);
        if (before.spent + inv.amount > before.budget) return; // would revert
        pay.settleInvoice(sessionId, id); // this contract IS the agent
        settledByHandler[sessionId][id] = true;
        totalPaidOut += inv.amount;
        settleCalls++;
    }

    function topUp(uint256 sessionSeed, uint256 amount) external {
        if (sessionIds.length == 0) return;
        uint256 sessionId = sessionIds[sessionSeed % sessionIds.length];
        AgentPay.Session memory s = pay.getSession(sessionId);
        if (s.revoked || block.timestamp >= s.expiresAt) return;
        amount = bound(amount, 1, 10_000e6);
        pay.topUp(sessionId, amount);
        totalDeposited += amount;
    }

    function revokeSession(uint256 sessionSeed) external {
        if (sessionIds.length == 0) return;
        uint256 sessionId = sessionIds[sessionSeed % sessionIds.length];
        AgentPay.Session memory s = pay.getSession(sessionId);
        if (s.revoked) return;
        uint256 refund = s.budget - s.spent;
        pay.revokeSession(sessionId);
        totalRefunded += refund;
    }

    function refundExpired(uint256 sessionSeed) external {
        if (sessionIds.length == 0) return;
        uint256 sessionId = sessionIds[sessionSeed % sessionIds.length];
        AgentPay.Session memory s = pay.getSession(sessionId);
        if (s.revoked || block.timestamp < s.expiresAt) return;
        uint256 refund = s.budget - s.spent;
        pay.refundExpired(sessionId);
        totalRefunded += refund;
    }

    function warpForward(uint256 seconds_) external {
        seconds_ = bound(seconds_, 1, 7 days);
        vm.warp(block.timestamp + seconds_);
    }

    // -- ghost-variable accessors for the invariant test ----------------------

    function sessionCount() external view returns (uint256) {
        return sessionIds.length;
    }

    function sessionIdAt(uint256 i) external view returns (uint256) {
        return sessionIds[i];
    }

    function invoiceCount(uint256 sessionId) external view returns (uint256) {
        return sessionInvoices[sessionId].length;
    }

    function invoiceIdAt(uint256 sessionId, uint256 i) external view returns (bytes32) {
        return sessionInvoices[sessionId][i];
    }
}

/// @title AgentPay invariant tests
contract AgentPayInvariantTest is StdInvariant, Test {
    MockTUSD8 internal token;
    AgentPay internal pay;
    AgentPayHandler internal handler;

    function setUp() public {
        token = new MockTUSD8();
        pay = new AgentPay(address(token));
        handler = new AgentPayHandler(pay, token);

        targetContract(address(handler));

        // Fuzz only the seven state-changing actions (not the views).
        bytes4[] memory selectors = new bytes4[](7);
        selectors[0] = AgentPayHandler.createSession.selector;
        selectors[1] = AgentPayHandler.createInvoice.selector;
        selectors[2] = AgentPayHandler.settleInvoice.selector;
        selectors[3] = AgentPayHandler.topUp.selector;
        selectors[4] = AgentPayHandler.revokeSession.selector;
        selectors[5] = AgentPayHandler.refundExpired.selector;
        selectors[6] = AgentPayHandler.warpForward.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
    }

    /// @notice Token conservation: everything deposited into escrow is
    ///  accounted for — still held, paid to merchants, or refunded.
    function invariant_TokenConservation() public view {
        assertEq(
            token.balanceOf(address(pay)) + handler.totalPaidOut() + handler.totalRefunded(),
            handler.totalDeposited(),
            "conservation violated: escrow + payouts + refunds != deposits"
        );
    }

    /// @notice No session ever spends more than its budget, and no invoice is
    ///  ever settled twice (checked against the on-chain paid flag and the
    ///  handler's own record).
    function invariant_SpentNeverExceedsBudget_NoDoubleSettle() public view {
        uint256 n = handler.sessionCount();
        for (uint256 i = 0; i < n; i++) {
            uint256 sessionId = handler.sessionIdAt(i);
            AgentPay.Session memory s = pay.getSession(sessionId);
            assertLe(s.spent, s.budget, "spent exceeded budget");

            uint256 m = handler.invoiceCount(sessionId);
            uint256 paidSum;
            for (uint256 j = 0; j < m; j++) {
                bytes32 id = handler.invoiceIdAt(sessionId, j);
                AgentPay.Invoice memory inv = pay.getInvoice(sessionId, id);
                if (inv.paid) {
                    paidSum += inv.amount;
                    // The handler only ever settled each invoice once; if the
                    // contract had double-paid, spent would exceed paidSum.
                    assertTrue(handler.settledByHandler(sessionId, id), "paid without handler record");
                }
            }
            assertEq(s.spent, paidSum, "spent != sum of paid invoices");
        }
    }

    /// @notice The merchant's actual token balance equals the handler's
    ///  recorded payouts — no payment is lost or created out of thin air.
    function invariant_MerchantReceivedExactlyPayouts() public view {
        assertEq(
            token.balanceOf(handler.merchant()),
            handler.totalPaidOut(),
            "merchant balance != recorded payouts"
        );
    }
}
