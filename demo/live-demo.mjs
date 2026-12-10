#!/usr/bin/env node
/**
 * Aevum Agent Pay — LIVE demo on QDay Aevum Testnet (chain 44005).
 * Principal = deployer (key read from ../deployer.key, never printed).
 * Agent + merchant are fresh ephemeral wallets funded with 0.01 tQDAY gas each.
 * Flow: approve -> createSession(4 tUSD8, cap 2) -> invoice 1.5 -> settle ->
 * double-settle reverts -> revoke refunds 2.5 unspent.
 */
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { createPublicClient, createWalletClient, http, parseUnits, formatUnits, parseEther, keccak256, toHex, decodeEventLog } from "viem";
import { privateKeyToAccount, generatePrivateKey } from "viem/accounts";

const ROOT = join(dirname(fileURLToPath(import.meta.url)), "..");
const RPC = "https://rpc-test.qday.info";
const EXPLORER = "https://explorer-test.qday.info";
const AGENT_PAY = "0xd02dc020614FceC7847bF038106A9373ee899D0c";
const TUSD8 = "0x456569838f1d43009A91ebA4263147Afd7233483";
const chain = { id: 44005, name: "QDay Aevum Testnet", nativeCurrency: { name: "tQDAY", symbol: "tQDAY", decimals: 18 }, rpcUrls: { default: { http: [RPC] } } };

const abi = JSON.parse(readFileSync(join(ROOT, "demo/agentpay-abi.json"), "utf8"));
const erc20 = [
  { type: "function", name: "approve", stateMutability: "nonpayable", inputs: [{ name: "spender", type: "address" }, { name: "amount", type: "uint256" }], outputs: [{ type: "bool" }] },
  { type: "function", name: "balanceOf", stateMutability: "view", inputs: [{ name: "account", type: "address" }], outputs: [{ type: "uint256" }] },
];
const principalKey = readFileSync(join(ROOT, "deployer.key"), "utf8").trim();
const principal = privateKeyToAccount(principalKey.startsWith("0x") ? principalKey : `0x${principalKey}`);
const agent = privateKeyToAccount(generatePrivateKey());
const merchant = privateKeyToAccount(generatePrivateKey());
const pub = createPublicClient({ chain, transport: http(RPC) });
const wallet = (account) => createWalletClient({ account, chain, transport: http(RPC) });
const tx = (label, hash) => console.log(`  ${label}: ${EXPLORER}/tx/${hash}`);
async function send(label, account, params) {
  const hash = await wallet(account).writeContract(params);
  const receipt = await pub.waitForTransactionReceipt({ hash });
  if (receipt.status !== "success") throw new Error(`${label} reverted ${hash}`);
  tx(label, hash);
  return { hash, receipt };
}
function findEvent(receipt, eventName) {
  for (const log of receipt.logs) {
    try { return decodeEventLog({ abi, eventName, topics: log.topics, data: log.data }).args; } catch {}
  }
  throw new Error(`Event ${eventName} not found`);
}
const bal = async (a) => formatUnits(await pub.readContract({ address: TUSD8, abi: erc20, functionName: "balanceOf", args: [a] }), 6);

console.log("Aevum Agent Pay — LIVE testnet demo (chain 44005)");
console.log(`AgentPay: ${EXPLORER}/address/${AGENT_PAY}`);
console.log(`Principal: ${principal.address}\nAgent:     ${agent.address}\nMerchant:  ${merchant.address}`);
console.log(`Principal tUSD8 before: ${await bal(principal.address)}`);

console.log("\n── Step 0: fund agent + merchant gas (0.01 tQDAY each) ──");
for (const a of [agent, merchant]) {
  const hash = await wallet(principal).sendTransaction({ to: a.address, value: parseEther("0.01") });
  await pub.waitForTransactionReceipt({ hash }); tx(`gas -> ${a.address}`, hash);
}

const BUDGET = parseUnits("4", 6), CAP = parseUnits("2", 6), AMOUNT = parseUnits("1.5", 6);
console.log("\n── Step 1: principal approves + creates scoped session (budget 4, cap 2, 24h) ──");
await send("approve 4 tUSD8", principal, { address: TUSD8, abi: erc20, functionName: "approve", args: [AGENT_PAY, BUDGET] });
const s = await send("createSession", principal, { address: AGENT_PAY, abi, functionName: "createSession", args: [agent.address, merchant.address, BUDGET, CAP, 86400n] });
const sessionId = findEvent(s.receipt, "SessionCreated").sessionId;
console.log(`  ✓ Session ${sessionId} created, 4 tUSD8 escrowed`);

console.log("\n── Step 2: merchant creates invoice 1.5 tUSD8 ──");
const invoiceId = keccak256(toHex("aevum-live-invoice-001"));
await send("createInvoice", merchant, { address: AGENT_PAY, abi, functionName: "createInvoice", args: [sessionId, invoiceId, AMOUNT] });
console.log("  ✓ Invoice aevum-live-invoice-001 created");

console.log("\n── Step 3: agent settles from escrow ──");
const settle = await send("settleInvoice", agent, { address: AGENT_PAY, abi, functionName: "settleInvoice", args: [sessionId, invoiceId] });
const settled = findEvent(settle.receipt, "PaymentSettled");
console.log(`  ✓ PaymentSettled: ${formatUnits(settled.amount, 6)} tUSD8 to merchant ${settled.merchant}`);
console.log(`  Merchant tUSD8: ${await bal(merchant.address)} | remaining budget: ${formatUnits(await pub.readContract({ address: AGENT_PAY, abi, functionName: "remainingBudget", args: [sessionId] }), 6)} tUSD8`);

console.log("\n── Step 4: double-settle must revert (idempotency) ──");
try {
  await pub.simulateContract({ address: AGENT_PAY, abi, functionName: "settleInvoice", args: [sessionId, invoiceId], account: agent });
  console.log("  ✗ ERROR double-settle did not revert"); process.exitCode = 1;
} catch (e) { console.log(`  ✓ Double-settle reverts: ${(e.shortMessage ?? e.message).split("\n")[0]}`); }

console.log("\n── Step 5: principal revokes, unspent refunded ──");
const r = await send("revokeSession", principal, { address: AGENT_PAY, abi, functionName: "revokeSession", args: [sessionId] });
const revoked = findEvent(r.receipt, "SessionRevoked");
console.log(`  ✓ Refunded ${formatUnits(revoked.refunded, 6)} tUSD8 to principal`);
console.log(`  Principal tUSD8 after: ${await bal(principal.address)} (started 5, paid merchant 1.5, 2.5 refunded, 1 kept in reserve)`);
console.log("\nLIVE FLOW COMPLETE — settlement verified on Aevum Testnet.");
