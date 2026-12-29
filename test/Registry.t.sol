// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {AgentDelegationRegistry} from "../src/AgentDelegationRegistry.sol";
import {IERC8004IdentityRegistry} from "../src/interfaces/IERC8004IdentityRegistry.sol";
import {MockIdentityRegistry} from "../src/mocks/MockIdentityRegistry.sol";
import {PermitTypes} from "../src/libraries/PermitTypes.sol";

contract RegistryTest is Test {
    AgentDelegationRegistry private registry;
    MockIdentityRegistry private identity;
    address private admin = makeAddr("admin");
    address private guardian = makeAddr("guardian");
    address private alice = makeAddr("alice");
    address private bob = makeAddr("bob");
    address private planner = makeAddr("planner");
    address private executor = makeAddr("executor");
    uint8 private constant SWAP = PermitTypes.CAP_SWAP;
    uint8 private constant TRANSFER = PermitTypes.CAP_TRANSFER;

    function setUp() public {
        identity = new MockIdentityRegistry();
        vm.prank(planner);
        assertEq(identity.register("ipfs://planner"), 0);
        vm.prank(executor);
        assertEq(identity.register("ipfs://executor"), 1);
        registry = new AgentDelegationRegistry(admin, guardian, IERC8004IdentityRegistry(address(identity)));
    }

    function test_DeploymentRejectsInvalidRolesOrIdentitySource() public {
        IERC8004IdentityRegistry source = IERC8004IdentityRegistry(address(identity));
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableInvalidOwner.selector, address(0)));
        new AgentDelegationRegistry(address(0), guardian, source);
        vm.expectRevert(AgentDelegationRegistry.InvalidAddress.selector);
        new AgentDelegationRegistry(admin, address(0), source);
        vm.expectRevert(AgentDelegationRegistry.InvalidAddress.selector);
        new AgentDelegationRegistry(admin, guardian, IERC8004IdentityRegistry(alice));
    }

    function test_OnlyCurrentOwnerControlsAnActiveAgent() public {
        assertTrue(registry.isCurrentController(0, planner));
        assertFalse(registry.isCurrentController(0, alice));
        assertFalse(registry.isCurrentController(0, admin));
        assertFalse(registry.isCurrentController(0, address(0)));
        vm.prank(planner);
        identity.transferFrom(planner, bob, 0);
        assertFalse(registry.isCurrentController(0, planner));
        assertTrue(registry.isCurrentController(0, bob));
        assertTrue(registry.isCurrentController(1, executor));
    }

    function test_UnknownIdentityCannotEnterGovernance() public {
        assertFalse(registry.isAgentActive(2));
        assertFalse(registry.isCurrentController(2, address(0)));
        bytes memory unknown =
            abi.encodeWithSelector(AgentDelegationRegistry.UnknownAgent.selector, uint256(2));
        vm.expectRevert(unknown);
        vm.prank(alice);
        registry.revokeCapability(2, TRANSFER);
        vm.expectRevert(unknown);
        vm.prank(guardian);
        registry.pauseCapability(2, SWAP, "unknown");
        vm.expectRevert(unknown);
        vm.prank(admin);
        registry.revokeAgent(2);
        assertFalse(registry.agentRevoked(2));
    }

    function test_UnreadableOrMalformedOwnershipNeverEstablishesControl() public {
        bytes memory query = abi.encodeCall(IERC8004IdentityRegistry.ownerOf, (uint256(0)));
        vm.mockCallRevert(address(identity), query, hex"01");
        assertFalse(registry.isAgentActive(0));
        vm.clearMockedCalls();
        vm.mockCall(address(identity), query, hex"01");
        assertFalse(registry.isCurrentController(0, planner));
        vm.clearMockedCalls();
        vm.mockCall(address(identity), query, abi.encode(type(uint256).max));
        assertFalse(registry.isAgentActive(0));
        vm.clearMockedCalls();
        vm.mockCall(address(identity), query, abi.encode(address(0)));
        assertFalse(registry.isAgentActive(0));
        vm.clearMockedCalls();
        assertTrue(registry.isCurrentController(0, planner));
    }

    function test_RevocationIsScopedToOneOwnerAgentAndCapability() public {
        _assertUntouchedScopes();
        vm.prank(alice);
        registry.revokeCapability(0, TRANSFER);
        assertEq(registry.getCapabilityAuthVersion(alice, 0, TRANSFER), 1);
        assertTrue(registry.isCapabilityRevoked(alice, 0, TRANSFER));
        _assertUntouchedScopes();

        vm.prank(alice);
        registry.reauthorizeCapability(0, TRANSFER);
        assertEq(registry.getCapabilityAuthVersion(alice, 0, TRANSFER), 2);
        assertFalse(registry.isCapabilityRevoked(alice, 0, TRANSFER));
        _assertUntouchedScopes();
    }

    function _assertUntouchedScopes() private view {
        assertEq(registry.getCapabilityAuthVersion(bob, 0, TRANSFER), 0);
        assertFalse(registry.isCapabilityRevoked(bob, 0, TRANSFER));
        assertEq(registry.getCapabilityAuthVersion(alice, 1, TRANSFER), 0);
        assertFalse(registry.isCapabilityRevoked(alice, 1, TRANSFER));
        assertEq(registry.getCapabilityAuthVersion(alice, 0, SWAP), 0);
        assertFalse(registry.isCapabilityRevoked(alice, 0, SWAP));
    }

    function test_GuardianUpdatesOnlySelectedTargetAcrossMultiplePolicyChanges() public {
        address target = makeAddr("target");
        address other = makeAddr("otherTarget");
        vm.prank(alice);
        registry.revokeCapability(0, TRANSFER);
        assertEq(registry.getPolicyVersion(target), 0);
        vm.startPrank(guardian);
        registry.bumpPolicyVersion(target);
        vm.expectEmit(address(registry));
        emit AgentDelegationRegistry.PolicyVersionBumped(target, 2, guardian);
        registry.bumpPolicyVersion(target);
        vm.stopPrank();
        assertEq(registry.getPolicyVersion(target), 2);
        assertEq(registry.getPolicyVersion(other), 0);
        assertEq(registry.getCapabilityAuthVersion(alice, 0, TRANSFER), 1);
        assertTrue(registry.isCapabilityRevoked(alice, 0, TRANSFER));
        _assertUntouchedScopes();
    }

    function test_AuthorizationEventsAndRepeatedTransitions() public {
        vm.startPrank(alice);
        vm.expectRevert(AgentDelegationRegistry.UnchangedState.selector);
        registry.reauthorizeCapability(0, TRANSFER);
        vm.expectEmit(address(registry));
        emit AgentDelegationRegistry.CapabilityRevoked(alice, 0, TRANSFER, 1);
        registry.revokeCapability(0, TRANSFER);
        vm.expectRevert(AgentDelegationRegistry.UnchangedState.selector);
        registry.revokeCapability(0, TRANSFER);
        vm.expectEmit(address(registry));
        emit AgentDelegationRegistry.CapabilityReauthorized(alice, 0, TRANSFER, 2);
        registry.reauthorizeCapability(0, TRANSFER);
        vm.expectRevert(AgentDelegationRegistry.UnchangedState.selector);
        registry.reauthorizeCapability(0, TRANSFER);
        vm.stopPrank();
        assertEq(registry.getCapabilityAuthVersion(alice, 0, TRANSFER), 2);
    }

    function test_OtherAccountsCannotClearAliceRevocation() public {
        vm.prank(alice);
        registry.revokeCapability(0, SWAP);
        vm.expectRevert(AgentDelegationRegistry.UnchangedState.selector);
        vm.prank(admin);
        registry.reauthorizeCapability(0, SWAP);
        vm.startPrank(bob);
        registry.revokeCapability(0, SWAP);
        registry.reauthorizeCapability(0, SWAP);
        vm.stopPrank();
        assertTrue(registry.isCapabilityRevoked(alice, 0, SWAP));
        assertEq(registry.getCapabilityAuthVersion(alice, 0, SWAP), 1);
        assertFalse(registry.isCapabilityRevoked(bob, 0, SWAP));
        assertEq(registry.getCapabilityAuthVersion(bob, 0, SWAP), 2);
    }

    function test_OwnerReauthorizationCannotClearGuardianPause() public {
        vm.prank(guardian);
        registry.pauseCapability(0, TRANSFER, "manual review");
        vm.startPrank(alice);
        registry.revokeCapability(0, TRANSFER);
        registry.reauthorizeCapability(0, TRANSFER);
        vm.stopPrank();
        assertTrue(registry.isCapabilityPaused(0, TRANSFER));
        assertEq(registry.reviewRound(0, TRANSFER), 1);
    }

    function test_UnsupportedCapabilitiesRejectReadsAndWrites() public {
        uint8 reserved = PermitTypes.CAP_LEND;
        bytes memory unsupported =
            abi.encodeWithSelector(AgentDelegationRegistry.UnsupportedCapability.selector, reserved);
        vm.expectRevert(unsupported);
        registry.revokeCapability(0, reserved);
        vm.expectRevert(unsupported);
        registry.isCapabilityRevoked(alice, 0, reserved);
        vm.expectRevert(unsupported);
        vm.prank(guardian);
        registry.pauseCapability(0, reserved, "reserved");
        vm.expectRevert(
            abi.encodeWithSelector(AgentDelegationRegistry.UnsupportedCapability.selector, uint8(255))
        );
        registry.getCapabilityAuthVersion(alice, 0, 255);
    }

    function test_OnlyAdminCanManageReviewers() public {
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, guardian));
        vm.prank(guardian);
        registry.setReviewer(alice, true);
        vm.startPrank(admin);
        vm.expectRevert(AgentDelegationRegistry.InvalidAddress.selector);
        registry.setReviewer(address(0), true);
        vm.expectEmit(address(registry));
        emit AgentDelegationRegistry.ReviewerUpdated(alice, true, admin);
        registry.setReviewer(alice, true);
        vm.expectRevert(AgentDelegationRegistry.UnchangedState.selector);
        registry.setReviewer(alice, true);
        assertTrue(registry.isReviewer(alice));
        registry.setReviewer(alice, false);
        assertFalse(registry.isReviewer(alice));
        vm.stopPrank();
    }

    function test_PermanentRevocationCannotBeReversedByAnOwner() public {
        vm.prank(alice);
        registry.revokeCapability(0, TRANSFER);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, planner));
        vm.prank(planner);
        registry.revokeAgent(0);
        vm.expectEmit(address(registry));
        emit AgentDelegationRegistry.AgentRevoked(0, admin);
        vm.prank(admin);
        registry.revokeAgent(0);
        bytes memory revoked =
            abi.encodeWithSelector(AgentDelegationRegistry.PermanentlyRevoked.selector, uint256(0));
        vm.expectRevert(revoked);
        vm.prank(alice);
        registry.reauthorizeCapability(0, TRANSFER);
        vm.expectRevert(revoked);
        vm.prank(admin);
        registry.revokeAgent(0);
        assertTrue(registry.agentRevoked(0));
        assertFalse(registry.isAgentActive(0));
        assertFalse(registry.isCurrentController(0, planner));
        assertEq(identity.ownerOf(0), planner);
        assertTrue(registry.isAgentActive(1));
        assertEq(registry.getCapabilityAuthVersion(alice, 0, TRANSFER), 1);
    }

    function test_OnlyAdminOrGuardianCanUpdateANonzeroPolicyTarget() public {
        vm.expectRevert(
            abi.encodeWithSelector(AgentDelegationRegistry.UnauthorizedPolicyManager.selector, planner)
        );
        vm.prank(planner);
        registry.bumpPolicyVersion(alice);
        vm.expectRevert(AgentDelegationRegistry.InvalidAddress.selector);
        vm.prank(guardian);
        registry.bumpPolicyVersion(address(0));
        vm.expectEmit(address(registry));
        emit AgentDelegationRegistry.PolicyVersionBumped(alice, 1, admin);
        vm.prank(admin);
        registry.bumpPolicyVersion(alice);
        assertEq(registry.getPolicyVersion(alice), 1);
    }
}
