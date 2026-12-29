// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {PermitTypes} from "./PermitTypes.sol";

/// @notice EIP-712 struct hashes. These are the links in the chain, before domain separation.
/// @dev All signed fields are static. The transported signatures never enter either encoding.
library PermitHashing {
    function hashHop(PermitTypes.DelegationHop memory hop) internal pure returns (bytes32) {
        return keccak256(
            abi.encode(
                PermitTypes.DELEGATION_HOP_TYPEHASH,
                hop.hopIndex,
                hop.delegator,
                hop.delegatee,
                hop.agentId,
                hop.allowedCapsMask,
                hop.maxValuePerCall,
                hop.allowedTarget,
                hop.allowedRecipient,
                hop.minOutFloor,
                hop.swapAuthVersion,
                hop.transferAuthVersion,
                hop.prevHopHash,
                hop.deadline
            )
        );
    }

    function hashPermit(PermitTypes.ExecutionPermit memory permit) internal pure returns (bytes32) {
        return keccak256(
            abi.encode(
                PermitTypes.EXECUTION_PERMIT_TYPEHASH,
                permit.delegationTipHash,
                permit.owner,
                permit.executor,
                permit.agentId,
                permit.capabilityId,
                permit.target,
                permit.calldataHash,
                permit.value,
                permit.authVersion,
                permit.policyVersion,
                permit.nonce,
                permit.deadline
            )
        );
    }
}
