// Aevum Agent Pay — demo configuration.
//
// HOW TO POINT THE DEMO AT A DEPLOYED CONTRACT
// ---------------------------------------------
// 1. Deploy AgentPay to the QDay Aevum Testnet (see README.md "Testnet
//    deployment") and copy the deployed contract address below.
// 2. Reload demo/index.html — the page reads this file at load time.
//
// Until then the placeholder below is intentionally NOT a real contract
// address (0x0000...0000), so every contract call fails fast with a clear
// "AgentPay is not deployed yet" message instead of silently calling the
// wrong contract. The demo is fully reviewable and runnable against a local
// anvil deployment: the CLI demo (demo/cli-demo.mjs) does exactly that.

export const config = {
  // QDay Aevum Testnet (chain 44005) — see starter-kit.txt §2.
  chainId: 44005,
  chainName: "QDay Aevum Testnet",
  rpcUrl: "https://rpc-test.qday.info",
  explorerUrl: "https://explorer-test.qday.info",

  // Real tUSD8 on the Aevum Testnet: ERC-20, 6 decimals.
  tusd8Address: "0x456569838f1d43009A91ebA4263147Afd7233483",

  // AgentPay contract address on the Aevum Testnet.
  // ⏳ PENDING — not deployed yet (deployer holds 0 tQDAY; the faucet step
  // is blocked on human verification). Fill this in after deployment and
  // record it in deployments/aevum-testnet.json.
  agentPayAddress: "0x0000000000000000000000000000000000000000",
};

export const AGENT_PAY_NOT_DEPLOYED =
  config.agentPayAddress === "0x0000000000000000000000000000000000000000";
