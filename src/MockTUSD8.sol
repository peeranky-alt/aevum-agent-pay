// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @title MockTUSD8 — test-only stand-in for the tUSD8 stablecoin
/// @notice Mirrors the real tUSD8 on the QDay Aevum Testnet: an ERC-20 with
///  6 decimals. Anyone may mint in tests so sessions can be funded freely.
/// @dev TEST-ONLY. Never deploy this contract to testnet or mainnet — on the
///  real network AgentPay must be constructed with the real tUSD8 address
///  0x456569838f1d43009A91ebA4263147Afd7233483.
contract MockTUSD8 is ERC20 {
    constructor() ERC20("Test USD8", "tUSD8") {}

    /// @notice tUSD8 uses 6 decimals, not the ERC-20 default of 18.
    function decimals() public pure override returns (uint8) {
        return 6;
    }

    /// @notice Public mint for tests: give `to` `amount` tUSD8 (6 decimals).
    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}
