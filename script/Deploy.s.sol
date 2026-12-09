// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {AgentPay} from "../src/AgentPay.sol";

/// @title Deploy AgentPay to the QDay Aevum Testnet (chain 44005)
/// @notice Deploys AgentPay with the REAL tUSD8 address as constructor arg.
///  NEVER deploys MockTUSD8 — the mock is test-only and must never reach
///  testnet. The deployer private key is NEVER hardcoded here: it is read
///  from the PRIVATE_KEY env var, or (fallback) from the file named by
///  DEPLOYER_KEY_PATH (default "deployer.key") relative to the project root.
///  Usage (once the deployer holds tQDAY gas):
///    export PRIVATE_KEY=$(cat deployer.key)
///    forge script script/Deploy.s.sol --rpc-url https://rpc-test.qday.info --broadcast
///  For local testing, TUSD8_ADDRESS may override the real token address
///  (e.g. a locally deployed MockTUSD8 on anvil). On testnet it MUST be
///  left unset so the real tUSD8 address is used.
contract Deploy is Script {
    /// @notice Real tUSD8 on the QDay Aevum Testnet (ERC-20, 6 decimals).
    address public constant TUSD8 = 0x456569838f1d43009A91ebA4263147Afd7233483;

    /// @notice Expected throwaway testnet deployer.
    address public constant EXPECTED_DEPLOYER = 0x772C42a4A0fe758C5a67Ee2FF4B3A47eB0e5b5a1;

    function run() external returns (AgentPay agentPay) {
        uint256 deployerPk = _loadPrivateKey();
        address deployer = vm.addr(deployerPk);
        require(deployer == EXPECTED_DEPLOYER, "Deploy: unexpected deployer address");

        address token = vm.envOr("TUSD8_ADDRESS", TUSD8);
        console.log("Deployer:", deployer);
        console.log("tUSD8:   ", token);
        console.log("Chain ID:", block.chainid);

        vm.startBroadcast(deployerPk);
        agentPay = new AgentPay(token);
        vm.stopBroadcast();

        console.log("AgentPay deployed at:", address(agentPay));
    }

    /// @notice Load the deployer key from PRIVATE_KEY env, else from the
    ///  file at DEPLOYER_KEY_PATH (default "deployer.key").
    function _loadPrivateKey() internal returns (uint256) {
        uint256 pk = vm.envOr("PRIVATE_KEY", uint256(0));
        if (pk != 0) return pk;

        string memory path = vm.envOr("DEPLOYER_KEY_PATH", string("deployer.key"));
        string memory raw = vm.readFile(path);
        bytes memory b = bytes(raw);
        uint256 len = b.length;
        // Trim trailing whitespace / newline from the file contents.
        while (
            len > 0 &&
            (b[len - 1] == 0x0a || b[len - 1] == 0x0d || b[len - 1] == 0x20 || b[len - 1] == 0x09)
        ) {
            len--;
        }
        bytes memory trimmed = new bytes(len);
        for (uint256 i; i < len; i++) {
            trimmed[i] = b[i];
        }
        return vm.parseUint(string(trimmed));
    }
}
