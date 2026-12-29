// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {AgentDelegationRegistry} from "../src/AgentDelegationRegistry.sol";
import {IERC8004IdentityRegistry} from "../src/interfaces/IERC8004IdentityRegistry.sol";
import {PermitTypes} from "../src/libraries/PermitTypes.sol";
import {MockIdentityRegistry} from "../src/mocks/MockIdentityRegistry.sol";

contract ReviewRecoveryTest is Test {
    uint8 private constant SWAP = PermitTypes.CAP_SWAP;
    uint8 private constant TRANSFER = PermitTypes.CAP_TRANSFER;
    bytes32 private constant A = keccak256("review-a");
    bytes32 private constant B = keccak256("review-b");
    bytes32 private constant C = keccak256("review-c");
    bytes32 private constant D = keccak256("review-d");

    address private admin = makeAddr("admin");
    address private guardian = makeAddr("guardian");
    address private controller = makeAddr("controller");
    address private first = makeAddr("first");
    address private second = makeAddr("second");
    address private third = makeAddr("third");
    address private alice = makeAddr("alice");

    AgentDelegationRegistry private registry;
    MockIdentityRegistry private identity;
    uint256 private agent;
    uint256 private other;

    function setUp() public {
        identity = new MockIdentityRegistry();
        vm.startPrank(controller);
        agent = identity.register("ipfs://planner");
        other = identity.register("ipfs://executor");
        vm.stopPrank();
        registry = new AgentDelegationRegistry(admin, guardian, IERC8004IdentityRegistry(address(identity)));

        vm.startPrank(admin);
        registry.setReviewer(first, true);
        registry.setReviewer(second, true);
        registry.setReviewer(third, true);
        registry.setReviewer(controller, true);
        vm.stopPrank();
    }

    function _pause() private {
        vm.prank(guardian);
        registry.pauseCapability(agent, TRANSFER, "review required");
    }

    function _vote(address reviewer, bytes32 receipt, uint64 round, bool passed) private {
        vm.prank(reviewer);
        registry.submitReviewReceipt(receipt, agent, TRANSFER, round, passed);
    }

    function _assertPaused(uint64 round, uint8 passes) private view {
        assertTrue(registry.isCapabilityPaused(agent, TRANSFER));
        assertEq(registry.reviewRound(agent, TRANSFER), round);
        assertEq(registry.consecutivePassCount(agent, TRANSFER), passes);
    }

    function test_PauseAndRecoveryLeaveOtherScopesAndOwnerRevocationIntact() public {
        vm.prank(alice);
        registry.revokeCapability(agent, TRANSFER);
        vm.expectEmit(address(registry));
        emit AgentDelegationRegistry.CapabilityPaused(agent, TRANSFER, guardian, 1, "review required");
        _pause();
        _assertPaused(1, 0);
        assertFalse(registry.isCapabilityPaused(agent, SWAP));
        assertFalse(registry.isCapabilityPaused(other, TRANSFER));

        _vote(first, A, 1, true);
        _assertPaused(1, 1);
        assertTrue(registry.processedReceipts(A));
        vm.expectEmit(address(registry));
        emit AgentDelegationRegistry.ReviewSubmitted(agent, TRANSFER, second, B, 1, true);
        vm.expectEmit(address(registry));
        emit AgentDelegationRegistry.CapabilityRecovered(agent, TRANSFER, 1);
        _vote(second, B, 1, true);

        assertFalse(registry.isCapabilityPaused(agent, TRANSFER));
        assertTrue(registry.processedReceipts(B));
        assertEq(registry.consecutivePassCount(agent, TRANSFER), 0);
        assertTrue(registry.isCapabilityRevoked(alice, agent, TRANSFER));
        assertEq(registry.getCapabilityAuthVersion(alice, agent, TRANSFER), 1);

        _pause();
        _assertPaused(2, 0);
        vm.expectRevert(
            abi.encodeWithSelector(AgentDelegationRegistry.StaleReviewRound.selector, uint64(2), uint64(1))
        );
        _vote(first, C, 1, true);
        assertFalse(registry.processedReceipts(C));
        _assertPaused(2, 0);
    }

    function test_OnlyGuardianCanPauseAndCannotEraseAValidFirstVote() public {
        vm.expectRevert(abi.encodeWithSelector(AgentDelegationRegistry.UnauthorizedGuardian.selector, admin));
        vm.prank(admin);
        registry.pauseCapability(agent, TRANSFER, "review required");
        _pause();
        _vote(first, A, 1, true);
        vm.expectRevert(AgentDelegationRegistry.AlreadyPaused.selector);
        _pause();
        vm.expectRevert(AgentDelegationRegistry.ReviewRestartNotRequired.selector);
        vm.prank(guardian);
        registry.restartReview(agent, TRANSFER);
        _assertPaused(1, 1);
    }

    function test_RejectsReviewOrRestartOutsideAPause() public {
        vm.expectRevert(AgentDelegationRegistry.NotPaused.selector);
        _vote(first, A, 0, true);
        vm.expectRevert(AgentDelegationRegistry.NotPaused.selector);
        vm.prank(guardian);
        registry.restartReview(agent, TRANSFER);
        assertFalse(registry.processedReceipts(A));
    }

    function test_OnlyAuthorizedNonControllerCanReview() public {
        _pause();
        vm.expectRevert(abi.encodeWithSelector(AgentDelegationRegistry.UnauthorizedReviewer.selector, alice));
        _vote(alice, A, 1, true);
        vm.expectRevert(
            abi.encodeWithSelector(AgentDelegationRegistry.ControllerCannotReview.selector, controller)
        );
        _vote(controller, A, 1, true);
        assertFalse(registry.processedReceipts(A));
        _assertPaused(1, 0);
    }

    function test_ReceiptIdsAreGlobalAndReviewerVotesAreDistinct() public {
        _pause();
        _vote(first, A, 1, true);
        vm.expectRevert(abi.encodeWithSelector(AgentDelegationRegistry.DuplicateReviewReceipt.selector, A));
        _vote(second, A, 1, true);
        vm.expectRevert(abi.encodeWithSelector(AgentDelegationRegistry.DuplicateReviewer.selector, first));
        _vote(first, B, 1, true);
        _assertPaused(1, 1);
        assertFalse(registry.processedReceipts(B));

        vm.prank(guardian);
        registry.pauseCapability(other, SWAP, "separate pause");
        vm.expectRevert(abi.encodeWithSelector(AgentDelegationRegistry.DuplicateReviewReceipt.selector, A));
        vm.prank(second);
        registry.submitReviewReceipt(A, other, SWAP, 1, true);
        assertEq(registry.consecutivePassCount(other, SWAP), 0);

        _vote(second, B, 1, true);
        assertFalse(registry.isCapabilityPaused(agent, TRANSFER));
        assertTrue(registry.isCapabilityPaused(other, SWAP));
    }

    function test_FailureStartsANewRoundAndNeverRecyclesReceiptIds() public {
        _pause();
        _vote(first, A, 1, true);
        vm.expectEmit(address(registry));
        emit AgentDelegationRegistry.ReviewSubmitted(agent, TRANSFER, second, B, 1, false);
        vm.expectEmit(address(registry));
        emit AgentDelegationRegistry.ReviewRoundReset(agent, TRANSFER, second, 2);
        _vote(second, B, 1, false);
        _assertPaused(2, 0);
        assertTrue(registry.processedReceipts(B));
        vm.expectRevert(
            abi.encodeWithSelector(AgentDelegationRegistry.StaleReviewRound.selector, uint64(2), uint64(1))
        );
        _vote(second, C, 1, true);
        vm.expectRevert(abi.encodeWithSelector(AgentDelegationRegistry.DuplicateReviewReceipt.selector, A));
        _vote(second, A, 2, true);
        _assertPaused(2, 0);
        _vote(first, C, 2, true);
        _assertPaused(2, 1);
        _vote(second, D, 2, true);
        assertFalse(registry.isCapabilityPaused(agent, TRANSFER));
    }

    function test_OwnershipChangeRequiresRestartAndExcludesBothControllers() public {
        _pause();
        _vote(first, A, 1, true);
        vm.prank(controller);
        identity.transferFrom(controller, first, agent);

        vm.expectRevert(AgentDelegationRegistry.ReviewRestartRequired.selector);
        _vote(second, B, 1, true);
        assertFalse(registry.processedReceipts(B));
        _assertPaused(1, 1);

        vm.expectRevert(abi.encodeWithSelector(AgentDelegationRegistry.UnauthorizedGuardian.selector, second));
        vm.prank(second);
        registry.restartReview(agent, TRANSFER);
        vm.expectEmit(address(registry));
        emit AgentDelegationRegistry.ReviewRestarted(agent, TRANSFER, guardian, 2);
        vm.prank(guardian);
        registry.restartReview(agent, TRANSFER);
        _assertPaused(2, 0);

        vm.expectRevert(
            abi.encodeWithSelector(AgentDelegationRegistry.ControllerCannotReview.selector, controller)
        );
        _vote(controller, B, 2, true);
        vm.expectRevert(
            abi.encodeWithSelector(AgentDelegationRegistry.ControllerCannotReview.selector, first)
        );
        _vote(first, B, 2, true);
        _vote(second, B, 2, true);
        _assertPaused(2, 1);
        _vote(third, C, 2, true);
        assertFalse(registry.isCapabilityPaused(agent, TRANSFER));
    }

    function test_ReviewerRemovalInvalidatesFirstVoteAndAllowsRestart() public {
        _pause();
        _vote(first, A, 1, true);
        vm.prank(admin);
        registry.setReviewer(first, false);

        vm.expectRevert(AgentDelegationRegistry.ReviewRestartRequired.selector);
        _vote(second, B, 1, true);
        _assertPaused(1, 1);
        assertFalse(registry.processedReceipts(B));

        vm.prank(guardian);
        registry.restartReview(agent, TRANSFER);
        _assertPaused(2, 0);
        _vote(second, B, 2, true);
        _assertPaused(2, 1);
        _vote(third, C, 2, true);
        assertFalse(registry.isCapabilityPaused(agent, TRANSFER));
    }

    function test_RestoringReviewerStatusCannotReviveAnOldVote() public {
        _pause();
        _vote(first, A, 1, true);
        vm.startPrank(admin);
        registry.setReviewer(first, false);
        registry.setReviewer(first, true);
        vm.stopPrank();

        vm.expectRevert(AgentDelegationRegistry.ReviewRestartRequired.selector);
        _vote(second, B, 1, true);
        vm.prank(guardian);
        registry.restartReview(agent, TRANSFER);
        _assertPaused(2, 0);
        _vote(first, C, 2, true);
        _assertPaused(2, 1);
    }

    function test_ApproverCanReportFailureAndResetTheRound() public {
        _pause();
        vm.expectRevert(AgentDelegationRegistry.InvalidReceiptId.selector);
        _vote(first, bytes32(0), 1, true);
        _vote(first, A, 1, true);
        _vote(first, B, 1, false);
        _assertPaused(2, 0);
        assertTrue(registry.processedReceipts(B));
    }

    function test_PermanentRevocationCannotBeClearedByReviewOrRestart() public {
        _pause();
        _vote(first, A, 1, true);
        vm.prank(admin);
        registry.revokeAgent(agent);

        vm.expectRevert(abi.encodeWithSelector(AgentDelegationRegistry.PermanentlyRevoked.selector, agent));
        _vote(second, B, 1, true);
        vm.expectRevert(abi.encodeWithSelector(AgentDelegationRegistry.PermanentlyRevoked.selector, agent));
        vm.prank(guardian);
        registry.restartReview(agent, TRANSFER);
        assertFalse(registry.processedReceipts(B));
        assertFalse(registry.isAgentActive(agent));
    }
}
