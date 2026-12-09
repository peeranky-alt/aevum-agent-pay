#!/usr/bin/env node
/**
 * Aevum Agent Pay — headless end-to-end demo (no browser, no wallet).
 *
 * Runs the exact same flow as demo/index.html against a local anvil chain:
 *   1. Deploy MockTUSD8 (test-only stand-in for the real tUSD8) + AgentPay
 *   2. Principal mints tUSD8, approves AgentPay, creates a scoped session
 *   3. Merchant creates an invoice (x402-style payment request)
 *   4. Agent settles the invoice from the session escrow
 *   5. Print the PaymentSettled receipt (the verifiable on-chain receipt)
 *   6. Show the safety controls: double-settle reverts, revoke refunds
 *
 * Prerequisites:
 *   - anvil running locally:  anvil   (default http://127.0.0.1:8545)
 *   - dependencies installed:  npm install   (in demo/)
 *   - contracts compiled:      forge build   (in the project root)
 *
 * Run:  node demo/cli-demo.mjs
 * Env:  ANVIL_RPC_URL (default http://127.0.0.1:8545)
 *
 * No real funds, no private keys of value — it uses anvil's well-known
 * deterministic test accounts only.
 */
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import {
  createPublicClient,
  createWalletClient,
  http,
  parseUnits,
  formatUnits,
  keccak256,
  toHex,
  decodeEventLog,
} from "viem";
import { privateKeyToAccount } from "viem/accounts";

const ROOT = join(dirname(fileURLToPath(import.meta.url)), "..");
const RPC_URL = process.env.ANVIL_RPC_URL ?? "http://127.0.0.1:8545";

// Anvil's deterministic test accounts (public, test-only — never real funds).
const PRINCIPAL = privateKeyToAccount("0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"); // account 0
const AGENT = privateKeyToAccount("0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d"); // account 1
const MERCHANT = privateKeyToAccount("0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a"); // account 2

const chain = {
  id: 31337,
  name: "Anvil (local)",
  nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
  rpcUrls: { default: { http: [RPC_URL] } },
};

function loadArtifact(relPath) {
  const json = JSON.parse(readFileSync(join(ROOT, relPath), "utf8"));
  return { abi: json.abi, bytecode: json.bytecode.object };
}

// A receipt can hold several logs (e.g. the ERC-20 Transfer emitted before
// the contract's own event) — find the log that matches the named event.
function findEvent(receipt, abi, eventName) {
  for (const log of receipt.logs) {
    try {
      const decoded = decodeEventLog({ abi, eventName, topics: log.topics, data: log.data });
      return decoded.args;
    } catch {
      // Not this event — try the next log.
    }
  }
  throw new Error(`Event ${eventName} not found in tx ${receipt.transactionHash}`);
}

function step(n, title) {
  console.log(`\n── Step ${n}: ${title} ──────────────────────────────────────`);
}
function ok(msg) {
  console.log(`  ✓ ${msg}`);
}

async function main() {
  const publicClient = createPublicClient({ chain, transport: http(RPC_URL) });
  const clients = Object.fromEntries(
    [PRINCIPAL, AGENT, MERCHANT].map((a) => [
      a.address,
      createWalletClient({ account: a, chain, transport: http(RPC_URL) }),
    ]),
  );
  const as = (account) => clients[account.address];

  console.log("Aevum Agent Pay — CLI demo (local anvil)");
  console.log(`RPC: ${RPC_URL}`);
  console.log(`Principal: ${PRINCIPAL.address}\nAgent:     ${AGENT.address}\nMerchant:  ${MERCHANT.address}`);

  const mock = loadArtifact("out/MockTUSD8.sol/MockTUSD8.json");
  const agentPay = loadArtifact("out/AgentPay.sol/AgentPay.json");

  // 1 · Deploy ---------------------------------------------------------------
  step(1, "Deploy MockTUSD8 + AgentPay");
  const tokenHash = await as(PRINCIPAL).deployContract({ abi: mock.abi, bytecode: mock.bytecode });
  const tokenReceipt = await publicClient.waitForTransactionReceipt({ hash: tokenHash });
  const token = tokenReceipt.contractAddress;
  ok(`MockTUSD8 deployed at ${token}`);
  const payHash = await as(PRINCIPAL).deployContract({
    abi: agentPay.abi,
    bytecode: agentPay.bytecode,
    args: [token],
  });
  const payReceipt = await publicClient.waitForTransactionReceipt({ hash: payHash });
  const agentPayAddress = payReceipt.contractAddress;
  ok(`AgentPay deployed at ${agentPayAddress} (token = ${token})`);

  // 2 · Fund + approve + create session ---------------------------------------
  step(2, "Fund the principal, approve, create a scoped session");
  const BUDGET = parseUnits("100", 6); // 100 tUSD8
  const PER_TX_CAP = parseUnits("25", 6); // 25 tUSD8
  const DURATION = 24n * 3600n; // 24 hours
  await as(PRINCIPAL).writeContract({
    address: token, abi: mock.abi, functionName: "mint", args: [PRINCIPAL.address, BUDGET],
  });
  ok(`Minted 100 tUSD8 to the principal`);
  await as(PRINCIPAL).writeContract({
    address: token, abi: mock.abi, functionName: "approve", args: [agentPayAddress, BUDGET],
  });
  ok(`Principal approved 100 tUSD8 for AgentPay`);
  const sessionHash = await as(PRINCIPAL).writeContract({
    address: agentPayAddress, abi: agentPay.abi, functionName: "createSession",
    args: [AGENT.address, MERCHANT.address, BUDGET, PER_TX_CAP, DURATION],
  });
  const sessionReceipt = await publicClient.waitForTransactionReceipt({ hash: sessionHash });
  const created = findEvent(sessionReceipt, agentPay.abi, "SessionCreated");
  const sessionId = created.sessionId;
  ok(`Session ${sessionId} created — budget 100 tUSD8, per-tx cap 25 tUSD8, 24h expiry`);

  // 3 · Merchant invoices ------------------------------------------------------
  step(3, "Merchant creates an invoice (x402-style payment request)");
  const invoiceId = keccak256(toHex("invoice-001"));
  const AMOUNT = parseUnits("10", 6); // 10 tUSD8
  await as(MERCHANT).writeContract({
    address: agentPayAddress, abi: agentPay.abi, functionName: "createInvoice",
    args: [sessionId, invoiceId, AMOUNT],
  });
  ok(`Invoice "invoice-001" created on session ${sessionId} for 10 tUSD8`);

  // 4 · Agent settles ----------------------------------------------------------
  step(4, "Agent settles the invoice from the session escrow");
  const settleHash = await as(AGENT).writeContract({
    address: agentPayAddress, abi: agentPay.abi, functionName: "settleInvoice",
    args: [sessionId, invoiceId],
  });
  const settleReceipt = await publicClient.waitForTransactionReceipt({ hash: settleHash });
  const settled = findEvent(settleReceipt, agentPay.abi, "PaymentSettled");
  const merchantBal = await publicClient.readContract({
    address: token, abi: mock.abi, functionName: "balanceOf", args: [MERCHANT.address],
  });
  const remaining = await publicClient.readContract({
    address: agentPayAddress, abi: agentPay.abi, functionName: "remainingBudget", args: [sessionId],
  });

  // 5 · Receipt -----------------------------------------------------------------
  step(5, "Payment receipt — PaymentSettled (verifiable on-chain)");
  console.log(`  sessionId : ${settled.sessionId}`);
  console.log(`  invoiceId : ${settled.invoiceId}  ("invoice-001")`);
  console.log(`  merchant  : ${settled.merchant}`);
  console.log(`  amount    : ${formatUnits(settled.amount, 6)} tUSD8`);
  console.log(`  timestamp : ${new Date(Number(settled.timestamp) * 1000).toISOString()}`);
  console.log(`  tx hash   : ${settleHash}`);
  console.log(`  block     : ${settleReceipt.blockNumber}`);
  ok(`Merchant balance is now ${formatUnits(merchantBal, 6)} tUSD8`);
  ok(`Session remaining budget: ${formatUnits(remaining, 6)} tUSD8`);

  // 6 · Safety controls ----------------------------------------------------------
  step(6, "Safety controls — double-settle reverts, revoke refunds");
  try {
    await as(AGENT).writeContract({
      address: agentPayAddress, abi: agentPay.abi, functionName: "settleInvoice",
      args: [sessionId, invoiceId],
    });
    console.log("  ✗ ERROR: double-settle did NOT revert — idempotency broken!");
    process.exitCode = 1;
  } catch (e) {
    const reason = e?.shortMessage ?? e?.message ?? String(e);
    ok(`Double-settle reverted as designed (${reason.split("\n")[0]}) — no double payment possible`);
  }
  const revokeHash = await as(PRINCIPAL).writeContract({
    address: agentPayAddress, abi: agentPay.abi, functionName: "revokeSession", args: [sessionId],
  });
  const revokeReceipt = await publicClient.waitForTransactionReceipt({ hash: revokeHash });
  const revoked = findEvent(revokeReceipt, agentPay.abi, "SessionRevoked");
  ok(`Session ${sessionId} revoked — ${formatUnits(revoked.refunded, 6)} tUSD8 unspent refunded to the principal`);

  console.log("\n════════════════════════════════════════════════════════════════");
  console.log("  END-TO-END FLOW COMPLETE — settlement verified on-chain.");
  console.log("  AgentPay:", agentPayAddress);
  console.log("  tUSD8   :", token);
  console.log("════════════════════════════════════════════════════════════════\n");
}

main().catch((e) => {
  console.error("\n✗ CLI demo failed:", e?.shortMessage ?? e?.message ?? e);
  console.error("  Is anvil running? Start it with: anvil");
  process.exit(1);
});
