// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {AgentPay} from "../src/AgentPay.sol";
import {MockTUSD8} from "../src/MockTUSD8.sol";

/// @title AgentPay fuzz tests — random amounts / durations / invoice mixes
contract AgentPayFuzzTest is Test {
    MockTUSD8 internal token;
    AgentPay internal pay;

    address internal principal = makeAddr("principal");
    address internal agent = makeAddr("agent");
    address internal merchant = makeAddr("merchant");

    function setUp() public {
        token = new MockTUSD8();
        pay = new AgentPay(address(token));
        token.mint(principal, 100_000_000e6);
    }

    /// @notice Any in-range session parameters create a valid, funded session.
    function testFuzz_CreateSession_AnyValidParams(
        uint256 budget,
        uint256 cap,
        uint256 duration
    ) public {
        budget = bound(budget, 1, 10_000e6);
        cap = bound(cap, 1, budget);
        duration = bound(duration, 1, 365 days);

        vm.startPrank(principal);
        token.approve(address(pay), budget);
        uint256 sessionId = pay.createSession(agent, merchant, budget, cap, duration);
        vm.stopPrank();

        AgentPay.Session memory s = pay.getSession(sessionId);
        assertEq(s.budget, budget);
        assertEq(s.perTxCap, cap);
        assertEq(s.expiresAt, block.timestamp + duration);
        assertEq(token.balanceOf(address(pay)), budget);
    }

    /// @notice Random session params where cap > budget must always revert.
    function testFuzz_CreateSession_CapAboveBudgetAlwaysReverts(
        uint256 budget,
        uint256 extra
    ) public {
        budget = bound(budget, 1, 10_000e6);
        extra = bound(extra, 1, 1_000e6);

        vm.startPrank(principal);
        token.approve(address(pay), budget);
        vm.expectRevert(AgentPay.PerTxCapExceedsBudget.selector);
        pay.createSession(agent, merchant, budget, budget + extra, 1 days);
        vm.stopPrank();
    }

    /// @notice A random invoice amount within the cap always settles, and the
    ///  escrow accounting (spent + remaining == budget) always holds.
    function testFuzz_SettleRandomAmount(uint256 budget, uint256 cap, uint256 amount) public {
        budget = bound(budget, 100e6, 10_000e6);
        cap = bound(cap, 1, budget);
        amount = bound(amount, 1, cap);

        vm.startPrank(principal);
        token.approve(address(pay), budget);
        uint256 sessionId = pay.createSession(agent, merchant, budget, cap, 7 days);
        vm.stopPrank();

        vm.prank(merchant);
        pay.createInvoice(sessionId, bytes32("fuzz-inv"), amount);
        uint256 merchantBefore = token.balanceOf(merchant);

        vm.prank(agent);
        pay.settleInvoice(sessionId, bytes32("fuzz-inv"));

        assertEq(token.balanceOf(merchant), merchantBefore + amount);
        assertEq(pay.getSession(sessionId).spent, amount);
        assertEq(pay.remainingBudget(sessionId), budget - amount);
    }

    /// @notice Random top-ups always grow the budget by exactly the top-up.
    function testFuzz_TopUp(uint256 budget, uint256 topUpAmount) public {
        budget = bound(budget, 1, 10_000e6);
        topUpAmount = bound(topUpAmount, 1, 10_000e6);

        vm.startPrank(principal);
        token.approve(address(pay), budget + topUpAmount);
        uint256 sessionId = pay.createSession(agent, merchant, budget, budget, 7 days);
        pay.topUp(sessionId, topUpAmount);
        vm.stopPrank();

        assertEq(pay.getSession(sessionId).budget, budget + topUpAmount);
        assertEq(token.balanceOf(address(pay)), budget + topUpAmount);
    }

    /// @notice Random expiry warp: settling after expiry always reverts,
    ///  refunding after expiry always returns the full remainder.
    function testFuzz_ExpiryBehavior(uint256 duration, uint256 warpPast) public {
        duration = bound(duration, 1 hours, 30 days);
        warpPast = bound(warpPast, 1, 30 days);

        vm.startPrank(principal);
        token.approve(address(pay), 1_000e6);
        uint256 sessionId = pay.createSession(agent, merchant, 1_000e6, 500e6, duration);
        vm.stopPrank();

        vm.prank(merchant);
        pay.createInvoice(sessionId, bytes32("fuzz-exp"), 100e6);

        vm.warp(block.timestamp + duration + warpPast);
        assertFalse(pay.isActive(sessionId));

        vm.prank(agent);
        vm.expectRevert(AgentPay.SessionExpired.selector);
        pay.settleInvoice(sessionId, bytes32("fuzz-exp"));

        uint256 principalBefore = token.balanceOf(principal);
        pay.refundExpired(sessionId);
        assertEq(token.balanceOf(principal), principalBefore + 1_000e6);
    }

    /// @notice A random mix of invoices against one session: settling them in
    ///  order never lets spent exceed the budget, and the merchant receives
    ///  exactly the sum of the settled invoices.
    function testFuzz_MultiInvoiceMix(uint256 seed) public {
        uint256 budget = 10_000e6;
        uint256 cap = 2_500e6;

        vm.startPrank(principal);
        token.approve(address(pay), budget);
        uint256 sessionId = pay.createSession(agent, merchant, budget, cap, 7 days);
        vm.stopPrank();

        uint256 totalSettled;
        uint256 merchantBefore = token.balanceOf(merchant);
        for (uint256 i = 0; i < 6; i++) {
            uint256 amount = bound(uint256(keccak256(abi.encode(seed, i))), 1, cap);
            bytes32 id = bytes32(uint256(keccak256(abi.encode(seed, i, "id"))));
            if (totalSettled + amount > budget) {
                // This invoice would bust the budget: create it, then the
                // settle must revert and nothing moves.
                vm.prank(merchant);
                pay.createInvoice(sessionId, id, amount);
                vm.prank(agent);
                vm.expectRevert(AgentPay.BudgetExceeded.selector);
                pay.settleInvoice(sessionId, id);
                assertEq(pay.getSession(sessionId).spent, totalSettled);
            } else {
                vm.prank(merchant);
                pay.createInvoice(sessionId, id, amount);
                vm.prank(agent);
                pay.settleInvoice(sessionId, id);
                totalSettled += amount;
            }
        }

        assertEq(pay.getSession(sessionId).spent, totalSettled);
        assertEq(token.balanceOf(merchant), merchantBefore + totalSettled);
        assertEq(token.balanceOf(address(pay)), budget - totalSettled);
        assertLe(totalSettled, budget);
    }
}
