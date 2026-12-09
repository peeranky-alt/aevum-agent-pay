# Aevum Builder Challenge #1 — submission pack (prepared 2026-12-04)

Deadline: Dec 11, 2026, 09:00 WAT (16:00 HKT / 08:00 UTC). Submit at dorahacks.io/hackathon/qday.
Registered solo as Francis Ikenna (peeranky-alt, Senior Developer 4+ yrs) on 2026-12-04.
Build: "Aevum Agent Pay" — x402-style agent payment escrow, 66 Foundry tests passing,
local commit 1bc3717 in ~/workspace/hunting/aevum-builder-challenge-1/.

## Pre-submit checklist (from starter kit) — status 2026-12-04 evening
- [ ] Submitted before deadline — not yet; aim Dec 10 to avoid portal slowness.
- [ ] Repo public, opens logged-out — BLOCKED on Ade creating public repo
      `aevum-agent-pay` under peeranky-alt (browser not signed in; password not retried).
      Then Muse pushes; verify logged-out view.
- [x] No private keys/.env/API keys in repo — deployer.key is git-ignored; re-verify
      `git log -p` / tracked files before push. (deployer.address, starter-kit.* untracked.)
- [x] README lets a stranger run it — 19 KB README with architecture, flows, tests.
      Update the "PENDING — not deployed" banner once deployed.
- [ ] Contract deployed on official testnet — BLOCKED on faucet. Deployer
      0x772C42a4A0fe758C5a67Ee2FF4B3A47eB0e5b5a1 holds 0 tQDAY. Web faucet needs
      ~0.0001 ETH or 1 USDT/USDC on Ethereum mainnet; Discord #faucet was out of
      funds 2026-12-04 ~16:34 WAT. Deploy is one command (see DEPLOY.md);
      predicted AgentPay 0xd02dc020614FceC7847bF038106A9373ee899D0c at nonce 0.
- [ ] Demo video link works without login — script below; record after deploy so the
      demo shows live testnet activity (judging: Demo 10 pts, live on-chain activity).
- [x] Team members listed/registered — solo.

## DoraHacks submission text (draft)
Title: Aevum Agent Pay — x402-style agent payment escrow on QDay Aevum Testnet

Problem: AI agents can browse and negotiate but cannot pay safely. A funded agent
wallet can be drained; human approval per payment defeats autonomy. There is no cap,
no expiry, no clawback, and no verifiable receipt.

Solution: A principal funds a scoped session in tUSD8 for exactly one agent and one
merchant — budget, per-transaction cap, expiry — escrowed in the AgentPay contract.
The merchant raises an invoice (x402-style payment request); the agent settles it
from escrow; settlement is idempotent (retried settles revert InvoiceAlreadyPaid);
PaymentSettled is the on-chain receipt. The principal can revoke for an instant
refund of the unspent remainder, top up, or let anyone refund an expired session.
The agent never holds funds and never sees a private key. Unlike allowance-based
agent rails, where each payment pulls from the principal's own wallet, the budget
here is pre-committed and segregated per agent–merchant pair: the principal's main
wallet is never exposed, a compromised agent can reach only its own session's
remaining budget, and revoke/refund stay open even while the contract is paused.

Tech: Solidity + Foundry (66 unit/fuzz/invariant tests), tUSD8 (ERC-20, 6 decimals)
on QDay Aevum Testnet (chain 44005), browser demo UI + headless CLI demo, Docker.

Links to fill at submit time: GitHub repo, deployed AgentPay address + explorer link,
demo video link.

## Demo video script (3–5 min, record after deploy)
1. (0:00) Problem in one line; show README architecture diagram.
2. (0:30) Principal creates a session: budget, per-tx cap, expiry — show tx on explorer.
3. (1:15) Merchant invoice → agent settles → PaymentSettled receipt on explorer.
4. (2:00) Failure handling: settle same invoice again → InvoiceAlreadyPaid revert;
   invoice above cap → revert.
5. (2:45) Principal revokes → unspent tUSD8 refunded; show balances before/after.
6. (3:30) Tests: `forge test` 66 passing; close with roadmap (multi-merchant
   sessions, recurring session top-ups). Note: ERC-8004 agent identity was dropped
   from the roadmap 2026-12-05 — a live testnet product in this space already
   ships it, so it no longer differentiates.

## Field note (2026-12-05)
A live Aevum testnet product in the same agent-payments space (Aevum Pay,
aevum-pay.vercel.app — challenge entry or not unconfirmed) shipped its V4 today:
255 tests, 21,383 payments netted live across V2–V4. Its model is non-custodial
allowance pulls; our escrowed, segregated session is the contrast to lead with
(see Solution above). The gap that matters is live testnet activity: they are
deployed and accumulating it, we are not yet — the two steps below are the whole
distance. Aim to submit Dec 10, not Dec 11.

## Field note (2026-12-06)
A second published entry in the same space, Parapet (Confirmation of Payee for
agent invoice payments, published 2026-12-02, aiwithghost.com), is already
deployed with a live demo, demo video and public MIT repo. Its published
evidence: 187 hostile attempts across 15 categories run against the deployed
contracts, 245 resulting transactions re-verifiable from chain by a keyless
script. Its model: payee name-vs-address check, per-payment cap, daily budget,
approval band, expiring agent key, optional one-time-code lock. Contrast to
keep leading with: our budget is pre-committed and segregated in escrow per
agent–merchant pair, settlement is idempotent per invoice, and revoke/refund
stay open even while paused. The gap is unchanged and now sharper: deployed
entries are accumulating verifiable live activity, ours has none until the
repo + faucet steps land. Do not claim Parapet's custody model — its article
does not state escrow vs allowance.

## Remaining Ade steps (only these)
1. Create public GitHub repo `aevum-agent-pay` (empty, no README/license at creation).
2. Faucet path: retry Discord /faucet with the DEPLOYER address once refilled, or fund
   deployer with 0.0001 ETH on Ethereum mainnet to unlock the web faucet.
Everything after that (push, deploy, demo, submit prep) is Muse's.

## Fallback variant — prepared 2026-12-07 (only if Ade approves; not submitted)
Trigger: faucet still blocked on Dec 9, repo created and pushed. Submit Dec 10,
a day ahead of the Dec 11 09:00 WAT close. Faucet routes stay open in parallel;
if funds land before submit, use the main text above with the real address instead.

Honesty rules for this variant:
- Do NOT claim testnet deployment or testnet settlement. Deliverable 2
  (Aevum integration evidence) is the weak point: the starter kit accepts a
  functional demo/prototype/Docker image for the live-deployment deliverable,
  but settlement traffic is meant to happen on Aevum Testnet, so eligibility
  and integration points are not guaranteed. Say so plainly in the text.
- Lead with what is verifiable: public repo, 66 passing Foundry tests
  (unit/fuzz/invariant), Docker image, local demo recording, tUSD8 interface
  and chain-44005 config in code, deploy script proven on anvil + dry-run
  clean against the live RPC, predicted address at nonce 0.

DoraHacks text swaps (replace the Links line and add one paragraph):
"Deployment status, honestly: the contract is not yet deployed to Aevum
Testnet. The deployer wallet holds 0 tQDAY; the web faucet requires a small
mainnet balance and the Discord faucet was out of funds, so deployment is
blocked on faucet funding only. Everything else is ready: the deploy script
is proven locally and simulates cleanly against the live Aevum RPC, and the
contract will land at the predicted address once funded. The demo video shows
the full flow against a local deployment with a mock tUSD8; the shipped code
targets the real tUSD8 on chain 44005."

Demo recording (local, per script above): run the CLI demo / local anvil flow,
show session create -> invoice settle -> double-settle revert -> revoke refund,
then `forge test` 66 passing. Caption the local/mock nature on screen; do not
present explorer pages that do not exist.

Pre-submit re-checks on the day:
- [ ] Repo public, opens logged-out; no deployer.key/.env tracked (re-verified
      2026-12-07: 1,222 tracked files, only OpenZeppelin "Keyed" filenames match
      a key grep; deployer.key git-ignored and untracked).
- [ ] README PENDING banner still accurate; update only if actually deployed.
- [ ] Demo video link works without login.
- [ ] Ade's explicit approval for the fallback submit itself.
