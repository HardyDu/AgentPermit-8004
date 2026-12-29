// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @dev Test-side EIP-712 encoding. Does not query the contract for its domain or digest.
library TypedData {
    function domainSeparator(uint256 chainId, address gateway) internal pure returns (bytes32) {
        return keccak256(
            abi.encode(
                keccak256(
                    "EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"
                ),
                keccak256("AgentPermit-8004"),
                keccak256("1"),
                chainId,
                gateway
            )
        );
    }

    function digest(bytes32 domain, bytes32 structHash) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked(hex"1901", domain, structHash));
    }
}
