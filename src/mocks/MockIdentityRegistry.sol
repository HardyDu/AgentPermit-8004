// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";

/// @notice Unit-test substitute. The integration suite separately deploys the upstream contracts.
contract MockIdentityRegistry is ERC721 {
    uint256 private _nextId;

    constructor() ERC721("Test Agent", "TST") {}

    function register(string calldata) external returns (uint256 agentId) {
        agentId = _nextId++;
        _mint(msg.sender, agentId);
    }
}
