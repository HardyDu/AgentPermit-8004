// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ExecutionChecks} from "./helpers/ExecutionChecks.sol";
import {ExecutionPermitGateway as Gateway} from "../src/ExecutionPermitGateway.sol";
import {PermitTypes as T} from "../src/libraries/PermitTypes.sol";

contract GatewayGovernanceTest is ExecutionChecks {
    enum Change {
        Moved,
        Paused,
        Withdrawn,
        Disabled
    }

    function _isolation(bool intermediate, Change change) private {
        T.DelegationHop[] memory path = buildChain(alice, 2);
        T.DelegationHop[] memory other = buildChain(alice, 1);
        // Construct both grants and permits before changing live state.
        if (!intermediate) {
            other[0].delegatee = strategist;
            other[0].agentId = agentId[strategist];
            signChain(other);
        }
        bytes memory data = transferData(40e6);
        T.ExecutionPermit memory p = issue(path, TRANSFER, 40e6, 51, data);
        T.ExecutionPermit memory unrelated = issue(other, TRANSFER, 40e6, 52, data);
        uint256 id = agentId[intermediate ? planner : executor];
        bytes memory reason;
        if (change == Change.Moved) {
            address controller = intermediate ? planner : executor;
            vm.prank(controller);
            identity.transferFrom(controller, outsider, id);
            reason = abi.encodeWithSelector(Gateway.ControllerMismatch.selector, id);
        } else if (change == Change.Paused) {
            vm.prank(guardian);
            registry.pauseCapability(id, TRANSFER, "Review");
            reason = abi.encodeWithSelector(Gateway.CapabilityPaused.selector, id, TRANSFER);
        } else if (change == Change.Withdrawn) {
            vm.prank(alice);
            registry.revokeCapability(id, TRANSFER);
            reason = abi.encodeWithSelector(Gateway.CapabilityRevoked.selector, id, TRANSFER);
        } else {
            vm.prank(admin);
            registry.revokeAgent(id);
            reason = abi.encodeWithSelector(Gateway.InactiveAgent.selector, id);
        }
        reject(path, p, data, reason);
        vm.prank(unrelated.executor);
        gateway.executeWithPermit(other, unrelated, data);
        assertEq(vault.balanceOf(bob), 40e6);
        assertFalse(gateway.usedNonces(alice, 51));
        assertTrue(gateway.usedNonces(alice, 52));
    }

    function test_MiddleIdentityMoved() public {
        _isolation(true, Change.Moved);
    }

    function test_LastIdentityMoved() public {
        _isolation(false, Change.Moved);
    }

    function test_MiddlePaused() public {
        _isolation(true, Change.Paused);
    }

    function test_LastPaused() public {
        _isolation(false, Change.Paused);
    }

    function test_MiddleUserRevoked() public {
        _isolation(true, Change.Withdrawn);
    }

    function test_LastUserRevoked() public {
        _isolation(false, Change.Withdrawn);
    }

    function test_MiddlePermanentlyDisabled() public {
        _isolation(true, Change.Disabled);
    }

    function test_LastPermanentlyDisabled() public {
        _isolation(false, Change.Disabled);
    }

    function _versionCycle(address controller) private {
        T.DelegationHop[] memory before = buildChain(alice, 2);
        bytes memory data = transferData(40e6);
        T.ExecutionPermit memory first = issue(before, TRANSFER, 40e6, 53, data);
        uint256 id = agentId[controller];
        vm.prank(alice);
        registry.revokeCapability(id, TRANSFER);
        T.DelegationHop[] memory during = buildChain(alice, 2);
        T.ExecutionPermit memory second = issue(during, TRANSFER, 40e6, 54, data);
        reject(during, second, data, abi.encodeWithSelector(Gateway.CapabilityRevoked.selector, id, TRANSFER));
        vm.prank(alice);
        registry.reauthorizeCapability(id, TRANSFER);
        bytes memory stale = abi.encodeWithSelector(Gateway.AuthVersionMismatch.selector, id);
        reject(before, first, data, stale);
        reject(during, second, data, stale);
        // Refreshing only the authorizer signature cannot update a stale upstream delegation.
        reject(before, issue(before, TRANSFER, 40e6, 55, data), data, stale);
        T.DelegationHop[] memory renewed = buildChain(alice, 2);
        assertEq(registry.getCapabilityAuthVersion(alice, id, TRANSFER), 2);
        assertEq(registry.getCapabilityAuthVersion(alice, id, SWAP), 0);
        execute(renewed, issue(renewed, TRANSFER, 40e6, 55, data), data);
        assertEq(vault.balanceOf(bob), 40e6);
    }

    function test_MiddleNeedsNewDelegationAfterReauthorization() public {
        _versionCycle(planner);
    }

    function test_LastNeedsNewDelegationAfterReauthorization() public {
        _versionCycle(executor);
    }

    function test_ReviewRecoveryCannotRestoreUserRevocation() public {
        uint256 id = agentId[planner];
        vm.prank(guardian);
        registry.pauseCapability(id, TRANSFER, "Incident");
        vm.prank(alice);
        registry.revokeCapability(id, TRANSFER);
        submit(reviewerA, 71, id, true);
        submit(reviewerB, 72, id, true);
        assertFalse(registry.isCapabilityPaused(id, TRANSFER));
        T.DelegationHop[] memory path = buildChain(alice, 2);
        bytes memory data = transferData(40e6);
        reject(
            path,
            issue(path, TRANSFER, 40e6, 56, data),
            data,
            abi.encodeWithSelector(Gateway.CapabilityRevoked.selector, id, TRANSFER)
        );
    }

    function test_PermitVersionMustAlsoMatchLastIdentity() public {
        T.DelegationHop[] memory path = buildChain(alice, 2);
        bytes memory data = transferData(40e6);
        T.ExecutionPermit memory p = issue(path, TRANSFER, 40e6, 57, data);
        p.authVersion++;
        p.gatewaySignature = signPermit(p);
        reject(path, p, data, abi.encodeWithSelector(Gateway.AuthVersionMismatch.selector, agentId[executor]));
    }
}
