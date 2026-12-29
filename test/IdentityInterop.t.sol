// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IReferenceIdentity, ReferenceIdentityFixture} from "./helpers/ReferenceIdentityFixture.sol";
import {AgentDelegationRegistry} from "../src/AgentDelegationRegistry.sol";

/// @dev Deploy the upstream ERC-8004 test bootstrap, proxy and implementation in Forge's local EVM.
contract IdentityInteropTest is Test, ReferenceIdentityFixture {
    string private constant AGENT_URI = "https://example.org/agent.json";

    address private admin = makeAddr("protocolAdmin");
    address private planner = makeAddr("planner");
    address private other = makeAddr("other");
    IReferenceIdentity private identity;
    AgentDelegationRegistry private registry;

    function setUp() public {
        identity = _deployReferenceIdentity();
        registry = new AgentDelegationRegistry(admin, makeAddr("guardian"), identity);
    }

    function test_ReferenceRegistrationUsesReturnedIdAndCurrentOwner() public {
        vm.prank(planner);
        uint256 id = identity.register(AGENT_URI);
        assertEq(id, 0, "The pinned registry starts at ID zero");
        assertEq(identity.tokenURI(id), AGENT_URI);
        assertEq(identity.ownerOf(id), planner);
        assertEq(identity.getAgentWallet(id), planner);
        assertTrue(registry.isAgentActive(id));
        assertTrue(registry.isCurrentController(id, planner));
        assertFalse(registry.isAgentActive(id + 1));
        assertFalse(registry.isCurrentController(id + 1, planner));
    }

    function test_ReferenceOperatorCanManageIdentityButIsNotController() public {
        vm.startPrank(planner);
        uint256 id = identity.register(AGENT_URI);
        identity.approve(other, id);
        vm.stopPrank();
        assertTrue(identity.isAuthorizedOrOwner(other, id));
        assertFalse(registry.isCurrentController(id, other));
        assertTrue(registry.isCurrentController(id, planner));
    }

    function test_ReferenceTransferUpdatesControllerWithoutCachedOwnership() public {
        vm.startPrank(planner);
        uint256 id = identity.register(AGENT_URI);
        assertTrue(registry.isCurrentController(id, planner));
        identity.transferFrom(planner, other, id);
        vm.stopPrank();
        assertEq(identity.ownerOf(id), other);
        assertEq(identity.getAgentWallet(id), address(0));
        assertFalse(registry.isCurrentController(id, planner));
        assertTrue(registry.isCurrentController(id, other));
        assertTrue(registry.isAgentActive(id));
    }

    function test_ProtocolRevocationSurvivesTransferAndLeavesReferenceNftIntact() public {
        vm.prank(planner);
        uint256 id = identity.register(AGENT_URI);
        vm.prank(admin);
        registry.revokeAgent(id);
        assertFalse(registry.isAgentActive(id));
        assertFalse(registry.isCurrentController(id, planner));
        assertEq(identity.ownerOf(id), planner);
        vm.prank(planner);
        identity.transferFrom(planner, other, id);
        assertEq(identity.ownerOf(id), other);
        assertFalse(registry.isAgentActive(id));
        assertFalse(registry.isCurrentController(id, other));
    }
}
