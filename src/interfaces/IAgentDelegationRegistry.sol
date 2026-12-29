// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Read-only checks for one Agent in one fixed ERC-8004 registry.
interface IAgentDelegationRegistry {
    function isAgentActive(uint256 agentId) external view returns (bool);

    /// @dev Requires both local activity and a current external ownership match.
    function isCurrentController(uint256 agentId, address candidate) external view returns (bool);

    function isCapabilityPaused(uint256 agentId, uint8 capId) external view returns (bool);
    function reviewRound(uint256 agentId, uint8 capId) external view returns (uint64);
    function consecutivePassCount(uint256 agentId, uint8 capId) external view returns (uint8);
    function isCapabilityRevoked(address fundsOwner, uint256 agentId, uint8 capId)
        external
        view
        returns (bool);
    function getCapabilityAuthVersion(address fundsOwner, uint256 agentId, uint8 capId)
        external
        view
        returns (uint64);
    function getPolicyVersion(address target) external view returns (uint64);
}
