// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {BaseTest} from "./BaseTest.t.sol";
import {ReferenceIdentityFixture} from "./helpers/ReferenceIdentityFixture.sol";
import {IERC8004IdentityRegistry} from "../src/interfaces/IERC8004IdentityRegistry.sol";
import {PermitTypes as T} from "../src/libraries/PermitTypes.sol";

/// @notice The same signing and execution path, with a real reference proxy in place of the mock.
contract GatewayIdentityInteropTest is BaseTest, ReferenceIdentityFixture {
    function _deployIdentity() internal override returns (IERC8004IdentityRegistry) {
        return _deployReferenceIdentity();
    }

    function test_ReferenceRegistryBacksBothHopsOfExecutedTransfer() public {
        T.DelegationHop[] memory hops = buildChain(alice, 2);
        bytes memory data = transferData(40e6);
        T.ExecutionPermit memory permit = issue(hops, TRANSFER, 40e6, 17, data);
        assertEq(hops[0].agentId, 0);
        assertEq(hops[1].agentId, 1);
        assertEq(identity.ownerOf(hops[0].agentId), planner);
        assertEq(identity.ownerOf(hops[1].agentId), executor);
        // Only calls made during execution count. The assertions above cannot satisfy them.
        for (uint256 i; i < hops.length; ++i) {
            vm.expectCall(address(identity), abi.encodeCall(identity.ownerOf, (hops[i].agentId)), 1);
        }
        execute(hops, permit, data);
        assertEq(vault.balanceOf(alice), 460e6);
        assertEq(vault.balanceOf(bob), 40e6);
        assertTrue(gateway.usedNonces(alice, 17));
    }
}
