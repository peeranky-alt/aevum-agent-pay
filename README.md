# Aevum Agent Pay — x402-style agent payment escrow

> **Aevum Builder Challenge #1 · Native AI Assistants track**
> A principal funds a **scoped session** in tUSD8 for one AI agent and one merchant.
> The merchant invoices, the agent settles on-chain, and the `PaymentSettled` event
> is the verifiable receipt. The principal can revoke and reclaim the unspent
> balance at any time.

| | |
|---|---|
| **Network** | QDay Aevum Testnet — chain 44005, RPC `https://rpc-test.qday.info`, explorer `https://explorer-test.qday.info` |
| **Stablecoin** | tUSD8 `0x456569838f1d43009A91ebA4263147Afd7233483` (ERC-20, 6 decimals) |
| **AgentPay contract** | [`0xd02dc020614FceC7847bF038106A9373ee899D0c`](https://explorer-test.qday.info/address/0xd02dc020614FceC7847bF038106A9373ee899D0c) — deployed 2026-12-10, [deploy tx](https://explorer-test.qday.info/tx/0x1b25cb2ffaaa5ea1f17bddcb3162358f6b9ccc27fd01728718c405b25321b581) |
| **Tests** | 66 Foundry tests pass (unit + fuzz + invariant) — `forge test` |
| **Demo video** | ▶ [Watch the 1:54 demo](https://raw.githubusercontent.com/peeranky-alt/aevum-agent-pay/main/demo/aevum-agent-pay-demo.mp4) (`demo/aevum-agent-pay-demo.mp4`) |
| **Demo** | Browser UI in `demo/` + `demo/live-demo.mjs` live testnet flow (session → invoice → settle → revoke, real txs below) + local anvil CLI demo |

## The problem

AI agents can already browse, negotiate and place orders — but they cannot **pay**
safely on their own. Give an agent a wallet private key and it can drain the whole
balance; give it a card and there is no on-chain receipt, no cap, no expiry, and no
way to claw money back when the agent misbehaves or the merchant overcharges.

Today's options are all-or-nothing: a fully-funded agent wallet (unsafe) or a human
in the loop approving every single payment (defeats the point of an autonomous agent).

## The idea — x402-style agent payments

AgentPay applies the [x402](https://x402.org) pattern — *the merchant asks to be
paid, the payer settles with a signed on-chain payment* — to **delegated agent
spending**, with the delegation itself put on-chain as a *scoped session*:

1. **Principal opens a session** for exactly one agent and one merchant, escrowing a
   tUSD8 **budget** with a **per-transaction cap** and an **expiry**. The agent never
   holds funds and never sees a private key.
2. **Merchant raises an invoice** — an x402-style payment request with a unique id
   and an amount that must fit the per-transaction cap.
3. **Agent settles the invoice** from the session escrow. Settlement is idempotent:
   the `paid` flag flips before the transfer, so a retried settle reverts with
   `InvoiceAlreadyPaid` instead of double-paying.
4. **`PaymentSettled` is the receipt** — emitted exactly once per invoice, verifiable
   by anyone on the explorer. The full audit trail (`SessionCreated`,
   `InvoiceCreated`, `PaymentSettled`, `SessionRevoked`, `SessionRefunded`,
   `SessionToppedUp`) is on-chain events.
5. **Principal stays in control**: revoke any live session for an instant refund of
   the unspent remainder, top a session up, or let an expired session be refunded
   by anyone (keeper-friendly `refundExpired`).

Least privilege by construction: the agent can only pay *that* merchant, only up to
the per-tx cap, only within the budget, only before expiry — and the principal can
pull the plug at any moment.

## Architecture

```
                ┌─────────────┐  approve tUSD8   ┌──────────────────┐
                │  Principal  │ ───────────────► │                  │
                │ (funds,     │  createSession   │    AgentPay      │
                │  revokes)   │ ───────────────► │  (escrow +       │
                └─────────────┘                  │   sessions +     │
                       ▲                         │   invoices)      │
                       │ refund                  │                  │
                ┌──────┴──────┐                  │  token: tUSD8    │
                │   Merchant  │  createInvoice   │  (immutable)     │
                │  (invoices, │ ───────────────► │                  │
                │   paid)     │                  │  ReentrancyGuard │
                └─────────────┘                  │  Pausable        │
                       ▲                         │  Ownable         │
                ┌──────┴──────┐                  └──────────────────┘
                │    Agent    │  settleInvoice        ▲      ▲
                │ (AI assist-│ ───────────────► ─────┘      │
                │  ant, pays)│                        tUSD8 │
                └─────────────┘                  ┌──────────┴─────┐
                                                 │  tUSD8 (ERC-20)│
                                                 │  6 decimals    │
                                                 └────────────────┘
```

### Contracts

| Contract | File | Role |
|---|---|---|
| `AgentPay` | `src/AgentPay.sol` | Core escrow: sessions, invoices, settlement, revoke/refund, pause. Token address is an immutable constructor argument. |
| `MockTUSD8` | `src/MockTUSD8.sol` | **Test-only** stand-in for tUSD8 (ERC-20, 6 decimals, public mint). Never deployed to testnet — on the real network AgentPay is constructed with the real tUSD8 address. |

### Roles (least privilege)

| Role | Can do | Cannot do |
|---|---|---|
| **Principal** (session creator) | fund, top up, revoke + refund | settle invoices, create invoices |
| **Agent** | settle invoices in its session | create invoices, touch other sessions, exceed cap/budget/expiry |
| **Merchant** | create invoices in its session, receive payment | settle, revoke, touch other sessions |
| **Owner** (deployer) | pause / unpause (emergency stop only) | move funds, settle, revoke sessions |

### Session state machine

```
          createSession
   (escrow budget)
        │
        ▼
   ┌─────────┐   settleInvoice    ┌─────────┐
   │ ACTIVE  │ ────────────────►  │ ACTIVE  │
   │         │   (spent += amt,   │ (spent  │
   │ budget, │    invoice.paid)   │  grows) │
   │ spent=0 │                    └─────────┘
   └────┬────┘
        │ revokeSession (principal)      │ expiry passes
        │ topUp (principal, while live)  ▼
        ▼                           ┌─────────┐
   ┌─────────┐  refundExpired       │ EXPIRED │
   │ REVOKED │ ◄─────────────────── │ (refund │
   │ refund  │   (anyone may call)  │  only)  │
   │ = budget│                      └─────────┘
   │ - spent │
   └─────────┘
   Paused (owner) freezes createSession / topUp / createInvoice / settleInvoice
   everywhere; revoke / refund stay available.
```

### Safety controls

- **ReentrancyGuard** on every token-moving function; **SafeERC20**; checks-effects-interactions throughout.
- **Custom errors** (not revert strings) — cheaper and unambiguous in the UI (`AmountExceedsCap`, `InvoiceAlreadyPaid`, `BudgetExceeded`, …).
- **Idempotent settlement**: `paid` flips before the transfer; a duplicate settle reverts, never double-pays.
- **Unique invoice ids** per session (`DuplicateInvoice` on reuse).
- **Caps enforced on-chain**, not just in the UI: per-tx cap, session budget, expiry, and role checks all revert in the contract.
- **Emergency pause** (owner only) freezes new activity while revoke/refund stay open.
- **No private keys anywhere in this repo** — the deploy script reads the key from `PRIVATE_KEY` env or `deployer.key`, both git-ignored (see the pre-submit checklist below).

## Core workflows

### 1. Fund a session (principal)

Approve tUSD8 for AgentPay, then `createSession(agent, merchant, budget, perTxCap, durationSeconds)`.
The budget is pulled into escrow; the session id is returned and `SessionCreated` is emitted.
Constraints: budget > 0, per-tx cap > 0 and ≤ budget, duration > 0, agent/merchant non-zero.

### 2. Invoice (merchant)

`createInvoice(sessionId, invoiceId, amount)` — only the session's merchant, only while
the session is live, amount ≤ per-tx cap, id unique within the session. Emits `InvoiceCreated`.

### 3. Settle (agent)

`settleInvoice(sessionId, invoiceId)` — only the session's agent, only while live, only
once, only within the remaining budget. Pays the merchant from escrow and emits
`PaymentSettled(sessionId, invoiceId, merchant, amount, timestamp)` — **the receipt**.

### 4. Revoke / refund (principal, or anyone after expiry)

- `revokeSession(sessionId)` — principal only, any time while live: marks revoked, refunds `budget − spent`.
- `refundExpired(sessionId)` — anyone, only after expiry: same refund, closes the session.
- `topUp(sessionId, amount)` — principal only, while live: adds to the budget (needs a fresh approval).

### 5. Verify a receipt

Anyone can check a payment without trusting the demo: open the transaction on
`https://explorer-test.qday.info/tx/<hash>` and look for the `PaymentSettled` event,
or call `getInvoice(sessionId, invoiceId)` — `paid == true` — and `getSession(sessionId)`.

## Technologies

| Layer | Choice | Why |
|---|---|---|
| Smart contracts | Solidity 0.8.24, Foundry | Fast local testing, fuzz + invariant campaigns |
| Contract libs | OpenZeppelin (ERC-20, SafeERC20, ReentrancyGuard, Pausable, Ownable) | Audited primitives, no reinvented escrow |
| Token | tUSD8 (ERC-20, 6 decimals) on Aevum Testnet | The challenge's stablecoin |
| Demo UI | Single static page, **viem** (ESM via CDN), MetaMask | No build step; the page *is* the deliverable |
| CLI demo | Node 20+, **viem** only | Same flow headlessly, provable without a browser |
| Demo hosting | Zero-dependency Node static server (`demo/server.mjs`), Docker image | `docker run -p 8080:8080` serves the demo anywhere |
| Network | QDay Aevum Testnet (chain 44005) | Challenge network; see starter kit |

## How to run the demo

### Browser demo (MetaMask)

```bash
# Option A — Docker (serves the page on http://localhost:8080)
docker build -t aevum-agent-pay .
docker run --rm -p 8080:8080 aevum-agent-pay

# Option B — no Docker, just Node
node demo/server.mjs          # http://localhost:8080

# Option C — any static server, e.g.
npx serve demo                 # http://localhost:3000
```

Then open the page, click **Connect MetaMask** (it adds the Aevum Testnet, chain 44005,
automatically), and walk the numbered steps:

1. **Approve tUSD8** — allow AgentPay to pull the budget.
2. **Create session** — agent, merchant, budget, per-tx cap, duration.
3. **Create invoice** — as the merchant, against the session.
4. **Settle invoice** — as the agent; the receipt appears with an explorer link.
5. **Receipt** — the `PaymentSettled` event, verifiable on the explorer.

**Principal controls** at the bottom cover top-up, revoke + refund, and refund-expired.
Revert reasons surface in the UI (e.g. try settling the same invoice twice and watch
it fail with `InvoiceAlreadyPaid`). The demo wallet plays all three roles by default;
paste different agent/merchant addresses to split the roles across wallets.

> ✅ **Live on testnet:** `demo/config.js` points at the deployed AgentPay
> [`0xd02dc020614FceC7847bF038106A9373ee899D0c`](https://explorer-test.qday.info/address/0xd02dc020614FceC7847bF038106A9373ee899D0c).
> `node demo/live-demo.mjs` replays the full flow on chain 44005 with real tUSD8.

### CLI demo (headless, local anvil — no browser, no wallet)

```bash
anvil                                    # terminal 1: local chain on :8545
cd demo && npm install && node cli-demo.mjs   # terminal 2
```

It deploys MockTUSD8 + AgentPay, funds a session, invoices, settles, prints the
receipt, then proves the safety controls (double-settle reverts, revoke refunds).
Expected output (addresses vary per run):

```
── Step 5: Payment receipt — PaymentSettled (verifiable on-chain) ──
  sessionId : 0
  invoiceId : 0xdbdd9a56…  ("invoice-001")
  merchant  : 0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC
  amount    : 10 tUSD8
  tx hash   : 0x2888d491…
  ✓ Merchant balance is now 10 tUSD8
  ✓ Session remaining budget: 90 tUSD8
── Step 6: Safety controls ──
  ✓ Double-settle reverted as designed — no double payment possible
  ✓ Session 0 revoked — 90 tUSD8 unspent refunded to the principal
  END-TO-END FLOW COMPLETE — settlement verified on-chain.
```

## How to run the tests

```bash
forge build
forge test            # 66 tests: unit + fuzz + invariant, ~2.5 min
```

| Suite | Tests | Covers |
|---|---|---|
| `test/AgentPay.t.sol` | unit | session/invoice/settle/revoke/refund/top-up happy paths + every revert (caps, expiry, roles, duplicates, double-settle) |
| `test/AgentPayFuzz.t.sol` | fuzz | randomised budgets/caps/amounts/durations — caps and budgets never exceeded |
| `test/AgentPayInvariant.t.sol` | invariant (128 runs × 500 calls) | escrow accounting holds under random interleaved actions: `token balance == Σ(budget − spent)` over live sessions, no invoice ever paid twice |

Latest run: **66 passed, 0 failed, 0 skipped** (2026-12-04, Foundry).

## Testnet deployment

| Item | Value |
|---|---|
| Network | QDay Aevum Testnet |
| Chain ID | 44005 |
| RPC | `https://rpc-test.qday.info` |
| Explorer | `https://explorer-test.qday.info` |
| Faucet | `https://faucet.qday.info/en` |
| tUSD8 | `0x456569838f1d43009A91ebA4263147Afd7233483` (ERC-20, 6 decimals) |
| Deployer | `0x772C42a4A0fe758C5a67Ee2FF4B3A47eB0e5b5a1` |
| **AgentPay** | [`0xd02dc020614FceC7847bF038106A9373ee899D0c`](https://explorer-test.qday.info/address/0xd02dc020614FceC7847bF038106A9373ee899D0c) |

**Status: deployed + live-verified 2026-12-10.** Deploy tx
[`0x1b25cb2ffaaa5ea1f17bddcb3162358f6b9ccc27fd01728718c405b25321b581`](https://explorer-test.qday.info/tx/0x1b25cb2ffaaa5ea1f17bddcb3162358f6b9ccc27fd01728718c405b25321b581).
Live smoke test (`demo/live-demo.mjs`, session 0): principal escrowed 4 tUSD8
(cap 2), merchant invoiced 1.5 tUSD8, agent settled —
[settle tx](https://explorer-test.qday.info/tx/0x21030468be1af9b58556ee73580553ef41f5e96da4091dcc5be5159be6f5dc77),
`PaymentSettled` emitted, merchant received 1.5 tUSD8; double-settle reverts
`InvoiceAlreadyPaid`; revoke refunded the unspent 2.5 tUSD8
([revoke tx](https://explorer-test.qday.info/tx/0x3a107c7e31170e33e517d6c7beb5a2c3120d29bc334ea19c5d3c60445880ad30)).
Full tx list in `deployments/aevum-testnet.json`.

Deployment command used:

```bash
export PRIVATE_KEY=$(cat deployer.key)   # never committed; see .gitignore
forge script script/Deploy.s.sol --rpc-url https://rpc-test.qday.info --broadcast
```

MockTUSD8 was never deployed to testnet.

## Judging-criteria mapping

| Criterion (weight) | Where it is addressed |
|---|---|
| UX & presentation (15) | `demo/index.html` — numbered step-by-step flow, live session status, balance display, revert reasons shown in plain language, works on mobile widths |
| Demo (10) | Browser demo (MetaMask + Aevum Testnet) **and** `demo/cli-demo.mjs` — the same flow headlessly against anvil, reproducible in one command; edge/failure handling demoed (double-settle revert) |
| Documentation (10) | This README: problem, architecture + state machine, workflows, technologies, setup, deployment status, limitations, roadmap |
| Innovation (20) | x402-style payment requests + on-chain scoped sessions for AI agents: least-privilege delegation with budget/per-tx cap/expiry, verifiable `PaymentSettled` receipts, principal revoke — a payment primitive for autonomous agents, not a template dapp |
| Technical quality & platform integration (15) | `AgentPay` on the Aevum Testnet with the real tUSD8; 66 Foundry tests (unit/fuzz/invariant); idempotent settlement; events as the audit trail; `demo/agentpay-abi.json` generated from the compiled artifact |
| Real-world utility (15) | Solves delegated agent spending — AI assistants, shopping agents, payroll bots — with a path to mainnet (swap tUSD8 for any ERC-20, add ERC-8004 agent identity for confirmation-of-payee) |
| Safety, trust & controls (15) | On-chain caps/expiry/roles, reentrancy + pause guards, idempotent settlement, instant revoke + refund, full event audit trail, no keys in the repo |

## Limitations & roadmap

- **Single merchant per session** by design (least privilege); multi-merchant sessions or a merchant allow-list are a follow-up.
- **No indexer yet**: receipts are read from events via the explorer / `getLogs`. A subgraph (The Graph/Envio) indexing `PaymentSettled` would give instant receipt history in the UI.
- **No ERC-8004 agent identity** yet: agent addresses are raw for now; registering agents in the ERC-8004 registry would add confirmation-of-payee.
- **Gas is paid by the caller in tQDAY**; a future iteration could add ERC-4337 paymasters so the agent's settle is gasless (paid in tUSD8).

## Pre-submit checklist (from the starter kit)

- [x] README lets a stranger run the project (browser demo, CLI demo, tests)
- [x] No private keys, `.env` files or API keys in the repo or commit history (`.gitignore` covers `deployer.key`, `.env`, `out/`, `cache/`, `node_modules/`). The only keys in the repo are anvil's publicly-known deterministic *test* keys in `demo/cli-demo.mjs`, labelled as such — worthless outside a local anvil chain.
- [x] Contract/app targets the official testnet (chain 44005, real tUSD8), not another network
- [x] Contract deployed on the official testnet — [`0xd02dc020614FceC7847bF038106A9373ee899D0c`](https://explorer-test.qday.info/address/0xd02dc020614FceC7847bF038106A9373ee899D0c), live smoke settled 1.5 tUSD8
- [ ] Demo video link (top-5 presentation; to be recorded once deployed)
- [ ] Repo public, team registered on DoraHacks (submission step, not in this repo)

## Project layout

```
├── src/
│   ├── AgentPay.sol          # core escrow / sessions / invoices / settlement
│   └── MockTUSD8.sol         # test-only tUSD8 stand-in (never deploy to testnet)
├── test/                     # unit + fuzz + invariant (66 tests)
├── script/
│   ├── Deploy.s.sol          # testnet deploy (real tUSD8, key via env/file)
│   └── SmokeTest.s.sol       # local anvil end-to-end smoke test
├── demo/
│   ├── index.html            # browser demo (viem via CDN, MetaMask)
│   ├── config.js             # chain + token + deployed AgentPay address
│   ├── agentpay-abi.json     # ABI generated from out/AgentPay.sol/AgentPay.json
│   ├── cli-demo.mjs          # headless end-to-end demo (anvil)
│   ├── server.mjs            # zero-dependency static server (port 8080)
│   └── package.json          # viem only
├── deployments/
│   └── aevum-testnet.json    # deployment record (status: deployed, live smoke txs)
├── Dockerfile                # serves the demo on :8080
├── foundry.toml
└── README.md
```

## License

MIT — see [LICENSE](LICENSE).
