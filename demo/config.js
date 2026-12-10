// Aevum Agent Pay — demo configuration.
//
// HOW TO POINT THE DEMO AT A DEPLOYED CONTRACT
// ---------------------------------------------
// 1. Deploy AgentPay to the QDay Aevum Testnet (see README.md "Testnet
//    deployment") and copy the deployed contract address below.
// 2. Reload demo/index.html — the page reads this file at load time.
//
// Deployed 2026-12-10; live smoke test in demo/live-demo.mjs, record in
// deployments/aevum-testnet.json.

export const config = {
  // QDay Aevum Testnet (chain 44005) — see starter-kit.txt §2.
  chainId: 44005,
  chainName: "QDay Aevum Testnet",
  rpcUrl: "https://rpc-test.qday.info",
  explorerUrl: "https://explorer-test.qday.info",

  // Real tUSD8 on the Aevum Testnet: ERC-20, 6 decimals.
  tusd8Address: "0x456569838f1d43009A91ebA4263147Afd7233483",

  // AgentPay contract address on the Aevum Testnet (deployed 2026-12-10).
  agentPayAddress: "0xd02dc020614FceC7847bF038106A9373ee899D0c",
};

export const AGENT_PAY_NOT_DEPLOYED =
  config.agentPayAddress === "0x0000000000000000000000000000000000000000";
