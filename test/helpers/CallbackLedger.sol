// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IMockDeFiVault} from "../../src/interfaces/IMockDeFiVault.sol";

/// @dev Isolated ledger used only to exercise the gateway's callback guard.
contract CallbackLedger is IMockDeFiVault {
    address public gateway;
    bytes public rejection;
    bytes private _request;
    uint256 public calls;
    mapping(address => uint256) public balanceOf;

    function configure(address verifier, address owner, uint256 seed, bytes calldata request) external {
        require(gateway == address(0));
        gateway = verifier;
        _request = request;
        balanceOf[owner] = seed;
    }

    function transferOut(address user, address to, uint256 amount) external {
        require(msg.sender == gateway);
        ++calls;
        balanceOf[user] -= amount;
        balanceOf[to] += amount;
        if (calls == 1) {
            (bool success, bytes memory reason) = gateway.call(_request);
            require(!success, "Nested execution succeeded");
            rejection = reason;
        }
        emit TransferExecuted(user, to, amount);
    }

    function swap(address, uint256, uint256) external pure returns (uint256) {
        revert("Unused operation");
    }
}
