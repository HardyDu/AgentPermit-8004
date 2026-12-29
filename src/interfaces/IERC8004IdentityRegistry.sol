// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice The ERC-8004 registration and ERC-721 ownership surface consumed by this project.
interface IERC8004IdentityRegistry {
    function register(string calldata agentURI) external returns (uint256 agentId);
    function ownerOf(uint256 agentId) external view returns (address);
    function transferFrom(address from, address to, uint256 agentId) external;
}
