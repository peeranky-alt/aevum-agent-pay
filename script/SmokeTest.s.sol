// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {Vm} from "forge-std/Vm.sol";
import {AgentPay} from "../src/AgentPay.sol";
import {MockTUSD8} from "../src/MockTUSD8.sol";

/// @title Local end-to-end smoke test for AgentPay (anvil only)
/// @notice Runs the full x402-style flow on a local chain:
///  deploy MockTUSD8 -> deploy AgentPay(mock) -> principal funds a session
///  -> merchant creates an invoice -> agent settles it -> merchant is paid.
///  Uses anvil's well-known default test accounts (NOT real keys):
///  principal = account 0, agent = account 1, merchant = account 2.
///  Run with --broadcast against a local anvil instance, e.g.:
///    forge script script/SmokeTest.s.sol --rpc-url http://127.0.0.1:8545 --broadcast
contract SmokeTest is Script {
    /// @dev Keys below are the ones THIS anvil instance printed on startup
    ///  (read them from the anvil log — do not trust recalled defaults).
    uint256 constant PRINCIPAL_PK = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;
    uint256 constant AGENT_PK = 0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d;
    uint256 constant MERCHANT_PK = 0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a;

    uint256 constant BUDGET = 100_000_000; // 100 tUSD8 (6 decimals)
    uint256 constant PER_TX_CAP = 50_000_000; // 50 tUSD8
    uint256 constant INVOICE_AMOUNT = 25_000_000; // 25 tUSD8
    bytes32 constant INVOICE_ID = keccak256("smoke-invoice-1");

    function run() external {
        address principal = vm.addr(PRINCIPAL_PK);
        address agent = vm.addr(AGENT_PK);
        address merchant = vm.addr(MERCHANT_PK);

        // 1. Deploy MockTUSD8 (local stand-in for real tUSD8) and fund principal.
        vm.startBroadcast(PRINCIPAL_PK);
        MockTUSD8 token = new MockTUSD8();
        token.mint(principal, 1_000_000_000); // 1,000 tUSD8
        AgentPay agentPay = new AgentPay(address(token));
        console.log("MockTUSD8: ", address(token));
        console.log("AgentPay:  ", address(agentPay));

        // 2. Principal approves + creates a session for agent/merchant.
        token.approve(address(agentPay), BUDGET);
        uint256 sessionId = agentPay.createSession(agent, merchant, BUDGET, PER_TX_CAP, 86400);
        console.log("Session created, id:", sessionId);
        vm.stopBroadcast();

        // 3. Merchant creates an invoice.
        vm.startBroadcast(MERCHANT_PK);
        agentPay.createInvoice(sessionId, INVOICE_ID, INVOICE_AMOUNT);
        console.log("Invoice created, amount (tUSD8 base units):", INVOICE_AMOUNT);
        vm.stopBroadcast();

        // 4. Agent settles the invoice; record logs to prove PaymentSettled emitted.
        vm.recordLogs();
        vm.startBroadcast(AGENT_PK);
        agentPay.settleInvoice(sessionId, INVOICE_ID);
        vm.stopBroadcast();
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bytes32 paymentSettledSig = keccak256("PaymentSettled(uint256,bytes32,address,uint256,uint256)");
        bool paymentSettledEmitted = false;
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].topics.length > 0 && logs[i].topics[0] == paymentSettledSig) {
                paymentSettledEmitted = true;
            }
        }

        // 5. Assertions.
        uint256 merchantBalance = token.balanceOf(merchant);
        AgentPay.Invoice memory invoice = agentPay.getInvoice(sessionId, INVOICE_ID);
        require(invoice.paid, "SmokeTest: invoice not marked paid");
        require(merchantBalance == INVOICE_AMOUNT, "SmokeTest: merchant balance mismatch");
        require(paymentSettledEmitted, "SmokeTest: PaymentSettled event not emitted");
        require(agentPay.remainingBudget(sessionId) == BUDGET - INVOICE_AMOUNT, "SmokeTest: remaining budget mismatch");

        console.log("Merchant received tUSD8 (base units):", merchantBalance);
        console.log("Merchant received tUSD8 (whole):     ", merchantBalance / 1e6);
        console.log("PaymentSettled emitted:               ", paymentSettledEmitted);
        console.log("SMOKE TEST PASSED");
    }
}
