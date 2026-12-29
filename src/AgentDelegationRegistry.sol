// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IERC8004IdentityRegistry} from "./interfaces/IERC8004IdentityRegistry.sol";
import {IAgentDelegationRegistry} from "./interfaces/IAgentDelegationRegistry.sol";
import {PermitTypes} from "./libraries/PermitTypes.sol";

/// @notice Local governance for Agent identities in a single external ERC-8004 registry.
/// @dev The contract owner administers roles. Only funds owners change their own authorization records.
contract AgentDelegationRegistry is Ownable, IAgentDelegationRegistry {
    error InvalidAddress();
    error UnauthorizedGuardian(address caller);
    error UnauthorizedPolicyManager(address caller);
    error UnauthorizedReviewer(address caller);
    error UnsupportedCapability(uint8 capId);
    error UnknownAgent(uint256 agentId);
    error PermanentlyRevoked(uint256 agentId);
    error UnchangedState();
    error AlreadyPaused();
    error NotPaused();
    error InvalidReceiptId();
    error DuplicateReviewReceipt(bytes32 receiptId);
    error StaleReviewRound(uint64 expected, uint64 supplied);
    error ControllerCannotReview(address reviewer);
    error DuplicateReviewer(address reviewer);
    error ReviewRestartRequired();
    error ReviewRestartNotRequired();

    event ReviewerUpdated(address indexed reviewer, bool enabled, address indexed admin);
    event AgentRevoked(uint256 indexed agentId, address indexed admin);
    event CapabilityRevoked(
        address indexed fundsOwner, uint256 indexed agentId, uint8 indexed capId, uint64 version
    );
    event CapabilityReauthorized(
        address indexed fundsOwner, uint256 indexed agentId, uint8 indexed capId, uint64 version
    );
    event PolicyVersionBumped(address indexed target, uint64 version, address indexed manager);
    event CapabilityPaused(
        uint256 indexed agentId, uint8 indexed capId, address indexed guardian, uint64 round, string reason
    );
    event ReviewRestarted(
        uint256 indexed agentId, uint8 indexed capId, address indexed guardian, uint64 round
    );
    event ReviewSubmitted(
        uint256 indexed agentId,
        uint8 indexed capId,
        address indexed reviewer,
        bytes32 receiptId,
        uint64 round,
        bool passed
    );
    event CapabilityRecovered(uint256 indexed agentId, uint8 indexed capId, uint64 round);
    event ReviewRoundReset(
        uint256 indexed agentId, uint8 indexed capId, address indexed reviewer, uint64 newRound
    );

    struct Authorization {
        uint64 version;
        bool revoked;
    }

    // A fixed threshold of two needs only one pending approval, regardless of the number of rounds.
    struct Review {
        address originalController;
        uint64 round;
        bool paused;
        address roundController;
        address firstReviewer;
        uint64 firstReviewerVersion;
    }

    IERC8004IdentityRegistry public immutable identityRegistry;
    address public immutable guardian;
    uint8 public constant RECOVERY_THRESHOLD = 2;
    mapping(uint256 => bool) public agentRevoked;
    mapping(address => bool) public isReviewer;
    mapping(address => uint64) private _reviewerVersion;
    mapping(bytes32 => bool) public processedReceipts;
    mapping(address => uint64) private _policyVersion;
    mapping(address => mapping(uint256 => mapping(uint8 => Authorization))) private _authorizations;
    mapping(uint256 => mapping(uint8 => Review)) private _reviews;

    constructor(address admin, address guardian_, IERC8004IdentityRegistry identityRegistry_) Ownable(admin) {
        if (guardian_ == address(0) || address(identityRegistry_).code.length == 0) revert InvalidAddress();
        guardian = guardian_;
        identityRegistry = identityRegistry_;
    }

    modifier onlyGuardian() {
        if (msg.sender != guardian) revert UnauthorizedGuardian(msg.sender);
        _;
    }

    function isAgentActive(uint256 agentId) public view returns (bool) {
        return !agentRevoked[agentId] && _controller(agentId) != address(0);
    }

    function isCurrentController(uint256 agentId, address candidate) external view returns (bool) {
        return candidate != address(0) && !agentRevoked[agentId] && _controller(agentId) == candidate;
    }

    function setReviewer(address reviewer, bool enabled) external onlyOwner {
        if (reviewer == address(0)) revert InvalidAddress();
        if (isReviewer[reviewer] == enabled) revert UnchangedState();
        isReviewer[reviewer] = enabled;
        // Removing and later re-adding a reviewer must not revive an earlier vote.
        _reviewerVersion[reviewer]++;
        emit ReviewerUpdated(reviewer, enabled, msg.sender);
    }

    function revokeAgent(uint256 agentId) external onlyOwner {
        _requireActive(agentId);
        agentRevoked[agentId] = true;
        emit AgentRevoked(agentId, msg.sender);
    }

    function revokeCapability(uint256 agentId, uint8 capId) external {
        uint64 version = _setRevoked(agentId, capId, true);
        emit CapabilityRevoked(msg.sender, agentId, capId, version);
    }

    function reauthorizeCapability(uint256 agentId, uint8 capId) external {
        uint64 version = _setRevoked(agentId, capId, false);
        emit CapabilityReauthorized(msg.sender, agentId, capId, version);
    }

    function getCapabilityAuthVersion(address fundsOwner, uint256 agentId, uint8 capId)
        external
        view
        returns (uint64)
    {
        _checkCapability(capId);
        return _authorizations[fundsOwner][agentId][capId].version;
    }

    function isCapabilityRevoked(address fundsOwner, uint256 agentId, uint8 capId)
        external
        view
        returns (bool)
    {
        _checkCapability(capId);
        return _authorizations[fundsOwner][agentId][capId].revoked;
    }

    function bumpPolicyVersion(address target) external {
        if (msg.sender != guardian && msg.sender != owner()) revert UnauthorizedPolicyManager(msg.sender);
        if (target == address(0)) revert InvalidAddress();
        emit PolicyVersionBumped(target, ++_policyVersion[target], msg.sender);
    }

    function getPolicyVersion(address target) external view returns (uint64) {
        return _policyVersion[target];
    }

    function isCapabilityPaused(uint256 agentId, uint8 capId) external view returns (bool) {
        _checkCapability(capId);
        return _reviews[agentId][capId].paused;
    }

    function reviewRound(uint256 agentId, uint8 capId) external view returns (uint64) {
        _checkCapability(capId);
        return _reviews[agentId][capId].round;
    }

    /// @notice Number of approvals in the pending round. A completed round has no pending approvals.
    function consecutivePassCount(uint256 agentId, uint8 capId) external view returns (uint8) {
        _checkCapability(capId);
        return _reviews[agentId][capId].firstReviewer == address(0) ? 0 : 1;
    }

    function pauseCapability(uint256 agentId, uint8 capId, string calldata reason) external onlyGuardian {
        _checkCapability(capId);
        address controller = _requireActive(agentId);
        Review storage review = _reviews[agentId][capId];
        if (review.paused) revert AlreadyPaused();
        review.paused = true;
        review.originalController = controller;
        _nextRound(review, controller);
        emit CapabilityPaused(agentId, capId, msg.sender, review.round, reason);
    }

    function restartReview(uint256 agentId, uint8 capId) external onlyGuardian {
        _checkCapability(capId);
        address controller = _requireActive(agentId);
        Review storage review = _reviews[agentId][capId];
        if (!review.paused) revert NotPaused();
        if (!_needsRestart(review, controller)) revert ReviewRestartNotRequired();
        _nextRound(review, controller);
        emit ReviewRestarted(agentId, capId, msg.sender, review.round);
    }

    function submitReviewReceipt(bytes32 receiptId, uint256 agentId, uint8 capId, uint64 round, bool passed)
        external
    {
        if (!isReviewer[msg.sender]) revert UnauthorizedReviewer(msg.sender);
        if (receiptId == bytes32(0)) revert InvalidReceiptId();
        if (processedReceipts[receiptId]) revert DuplicateReviewReceipt(receiptId);
        _checkCapability(capId);
        address controller = _requireActive(agentId);
        Review storage review = _reviews[agentId][capId];
        if (!review.paused) revert NotPaused();
        if (review.round != round) revert StaleReviewRound(review.round, round);
        if (_needsRestart(review, controller)) revert ReviewRestartRequired();
        if (msg.sender == review.originalController || msg.sender == controller) {
            revert ControllerCannotReview(msg.sender);
        }
        if (passed && review.firstReviewer == msg.sender) revert DuplicateReviewer(msg.sender);

        processedReceipts[receiptId] = true;
        emit ReviewSubmitted(agentId, capId, msg.sender, receiptId, round, passed);
        if (!passed) {
            _nextRound(review, controller);
            emit ReviewRoundReset(agentId, capId, msg.sender, review.round);
        } else if (review.firstReviewer == address(0)) {
            review.firstReviewer = msg.sender;
            review.firstReviewerVersion = _reviewerVersion[msg.sender];
        } else {
            review.paused = false;
            review.firstReviewer = address(0);
            review.firstReviewerVersion = 0;
            emit CapabilityRecovered(agentId, capId, round);
        }
    }

    function _checkCapability(uint8 capId) private pure {
        if (((uint256(1) << capId) & PermitTypes.SUPPORTED_CAPS_MASK) == 0) {
            revert UnsupportedCapability(capId);
        }
    }

    function _setRevoked(uint256 agentId, uint8 capId, bool revoked) private returns (uint64) {
        _checkCapability(capId);
        _requireActive(agentId);
        Authorization storage auth = _authorizations[msg.sender][agentId][capId];
        if (auth.revoked == revoked) revert UnchangedState();
        auth.revoked = revoked;
        return ++auth.version;
    }

    /// @dev A failed or malformed ownership query never establishes an identity.
    function _controller(uint256 agentId) private view returns (address) {
        (bool ok, bytes memory result) =
            address(identityRegistry).staticcall(abi.encodeCall(IERC8004IdentityRegistry.ownerOf, (agentId)));
        if (!ok || result.length != 32) return address(0);
        uint256 value = abi.decode(result, (uint256));
        if (value > type(uint160).max) return address(0);
        return abi.decode(result, (address));
    }

    function _requireActive(uint256 agentId) private view returns (address controller) {
        if (agentRevoked[agentId]) revert PermanentlyRevoked(agentId);
        controller = _controller(agentId);
        if (controller == address(0)) revert UnknownAgent(agentId);
    }

    function _needsRestart(Review storage review, address controller) private view returns (bool) {
        return controller != review.roundController
            || (review.firstReviewer != address(0)
                && (!isReviewer[review.firstReviewer]
                    || review.firstReviewerVersion != _reviewerVersion[review.firstReviewer]));
    }

    function _nextRound(Review storage review, address controller) private {
        review.round++;
        review.roundController = controller;
        review.firstReviewer = address(0);
        review.firstReviewerVersion = 0;
    }
}
