// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Wire fields for the first protocol version. Signatures are transported but never hashed as fields.
library PermitTypes {
    uint8 internal constant CAP_SWAP = 0;
    uint8 internal constant CAP_TRANSFER = 1;
    uint8 internal constant CAP_LEND = 2; // Reserved.
    uint8 internal constant MAX_HOPS = 4;
    uint256 internal constant SUPPORTED_CAPS_MASK = (uint256(1) << CAP_SWAP) | (uint256(1) << CAP_TRANSFER);

    struct DelegationHop {
        uint8 hopIndex;
        address delegator;
        address delegatee;
        uint256 agentId;
        uint256 allowedCapsMask;
        uint256 maxValuePerCall;
        address allowedTarget;
        address allowedRecipient;
        uint256 minOutFloor;
        uint64 swapAuthVersion;
        uint64 transferAuthVersion;
        bytes32 prevHopHash;
        uint64 deadline;
        bytes signature;
    }

    struct ExecutionPermit {
        bytes32 delegationTipHash;
        address owner;
        address executor;
        uint256 agentId;
        uint8 capabilityId;
        address target;
        bytes32 calldataHash;
        uint256 value;
        uint64 authVersion;
        uint64 policyVersion;
        uint256 nonce;
        uint64 deadline;
        bytes gatewaySignature;
    }

    bytes32 internal constant DELEGATION_HOP_TYPEHASH = keccak256(
        "DelegationHop(uint8 hopIndex,address delegator,address delegatee,uint256 agentId,"
        "uint256 allowedCapsMask,uint256 maxValuePerCall,address allowedTarget,address allowedRecipient,"
        "uint256 minOutFloor,uint64 swapAuthVersion,uint64 transferAuthVersion,bytes32 prevHopHash,uint64 deadline)"
    );

    bytes32 internal constant EXECUTION_PERMIT_TYPEHASH = keccak256(
        "ExecutionPermit(bytes32 delegationTipHash,address owner,address executor,uint256 agentId,"
        "uint8 capabilityId,address target,bytes32 calldataHash,uint256 value,uint64 authVersion,"
        "uint64 policyVersion,uint256 nonce,uint64 deadline)"
    );
}
