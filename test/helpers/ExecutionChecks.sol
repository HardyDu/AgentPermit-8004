// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {BaseTest} from "../BaseTest.t.sol";
import {PermitTypes as T} from "../../src/libraries/PermitTypes.sol";

/// @dev Check exact revert bytes including arguments, as well as externally visible effects.
abstract contract ExecutionChecks is BaseTest {
    function _state(T.ExecutionPermit memory p) internal view returns (bytes32) {
        return keccak256(
            abi.encode(
                vault.balanceOf(alice),
                vault.balanceOf(bob),
                vault.balanceOf(outsider),
                vault.wethBalanceOf(alice),
                vault.wethBalanceOf(bob),
                gateway.usedNonces(p.owner, p.nonce)
            )
        );
    }

    function reject(
        T.DelegationHop[] memory hops,
        T.ExecutionPermit memory p,
        bytes memory data,
        bytes memory reason
    ) internal {
        rejectAs(executor, hops, p, data, reason);
    }

    function rejectAs(
        address caller,
        T.DelegationHop[] memory hops,
        T.ExecutionPermit memory p,
        bytes memory data,
        bytes memory reason
    ) internal {
        bytes32 beforeState = _state(p);
        vm.prank(caller);
        (bool success, bytes memory returned) =
            address(gateway).call(abi.encodeCall(gateway.executeWithPermit, (hops, p, data)));
        assertFalse(success, "Unexpected execution");
        assertEq(returned, reason, "Wrong rule rejected the call");
        assertEq(_state(p), beforeState, "Failed execution changed balances or nonce");
    }

    function submit(address reviewer, uint256 receipt, uint256 id, bool passed) internal {
        uint64 round = registry.reviewRound(id, TRANSFER);
        vm.prank(reviewer);
        registry.submitReviewReceipt(bytes32(receipt), id, TRANSFER, round, passed);
    }
}
