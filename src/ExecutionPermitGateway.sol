// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Address} from "@openzeppelin/contracts/utils/Address.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {IAgentDelegationRegistry} from "./interfaces/IAgentDelegationRegistry.sol";
import {IGatewayBinding, IMockDeFiVault} from "./interfaces/IMockDeFiVault.sol";
import {PermitHashing} from "./libraries/PermitHashing.sol";
import {PermitTypes as T} from "./libraries/PermitTypes.sol";

/// @notice Verifies a chain of EOA delegations and one execution permit against current Agent state.
/// @dev Every deployment signs for one registry, one vault and one authorizer. No native value is accepted.
contract ExecutionPermitGateway is EIP712, ReentrancyGuard, IGatewayBinding {
    error InvalidConfiguration();
    error InvalidHopCount(uint256 count);
    error InvalidHopIndex(uint256 index);
    error InvalidDelegator(uint256 index);
    error InvalidDelegatee(uint256 index);
    error DuplicateAgent(uint256 agentId);
    error InvalidPreviousHash(uint256 index);
    error InvalidCapabilityMask(uint256 index);
    error InvalidHopLimit(uint256 index);
    error InvalidHopRecipient(uint256 index);
    error ConstraintsChanged(uint256 index);
    error CapabilitiesExpanded(uint256 index);
    error LimitIncreased(uint256 index);
    error DeadlineExtended(uint256 index);
    error HopExpired(uint256 index);
    error InvalidHopSignature(uint256 index);
    error InvalidTip();
    error InvalidExecutor();
    error InvalidFinalAgent();
    error InvalidTarget();
    error PermitExpired();
    error PermitOutlivesDelegation();
    error CapabilityNotAllowed(uint8 capabilityId);
    error InvalidValue(uint256 value, uint256 limit);
    error CalldataHashMismatch();
    error InvalidPermitSignature();
    error InvalidCallLength(uint256 length);
    error InvalidFunction(bytes4 selector);
    error InvalidFundsOwner();
    error AmountMismatch();
    error RecipientMismatch();
    error MinimumOutputTooLow();
    error InactiveAgent(uint256 agentId);
    error ControllerMismatch(uint256 agentId);
    error CapabilityPaused(uint256 agentId, uint8 capabilityId);
    error CapabilityRevoked(uint256 agentId, uint8 capabilityId);
    error AuthVersionMismatch(uint256 agentId);
    error PolicyVersionMismatch();
    error NonceAlreadyUsed(address owner, uint256 nonce);

    event PermitExecuted(
        address indexed owner,
        uint256 indexed agentId,
        uint8 indexed capabilityId,
        address target,
        uint256 nonce,
        uint256 value
    );

    IAgentDelegationRegistry public immutable registry;
    IMockDeFiVault public immutable vault;
    address public immutable gatewaySigner;
    mapping(address owner => mapping(uint256 nonce => bool)) public usedNonces;

    constructor(IAgentDelegationRegistry registry_, IMockDeFiVault vault_, address signer_)
        EIP712("AgentPermit-8004", "1")
    {
        if (
            address(registry_).code.length == 0 || address(vault_).code.length == 0 || signer_ == address(0)
                || vault_.gateway() != address(0)
        ) revert InvalidConfiguration();
        registry = registry_;
        vault = vault_;
        gatewaySigner = signer_;
    }

    function domainSeparator() external view returns (bytes32) {
        return _domainSeparatorV4();
    }

    /// @return result The original vault return data. A reverted call also rolls back nonce consumption.
    function executeWithPermit(
        T.DelegationHop[] calldata hops,
        T.ExecutionPermit calldata permit,
        bytes calldata callData
    ) external nonReentrant returns (bytes memory result) {
        if (hops.length == 0 || hops.length > T.MAX_HOPS) {
            revert InvalidHopCount(hops.length);
        }
        if (permit.capabilityId != T.CAP_TRANSFER && permit.capabilityId != T.CAP_SWAP) {
            revert CapabilityNotAllowed(permit.capabilityId);
        }
        bytes32 tip = _verifyChain(hops, permit.owner);
        T.DelegationHop calldata last = hops[hops.length - 1];
        _verifyPermit(permit, last, tip, callData);
        _checkOperation(permit, last, callData);
        _checkLiveState(hops, permit);

        if (usedNonces[permit.owner][permit.nonce]) revert NonceAlreadyUsed(permit.owner, permit.nonce);
        usedNonces[permit.owner][permit.nonce] = true;
        result = Address.functionCall(address(vault), callData);
        emit PermitExecuted(
            permit.owner, permit.agentId, permit.capabilityId, permit.target, permit.nonce, permit.value
        );
    }

    function _verifyChain(T.DelegationHop[] calldata hops, address owner) private view returns (bytes32 tip) {
        address expectedDelegator = owner;
        for (uint256 i; i < hops.length; ++i) {
            T.DelegationHop calldata hop = hops[i];
            if (hop.hopIndex != i) revert InvalidHopIndex(i);
            if (hop.delegator != expectedDelegator || hop.delegator == address(0)) {
                revert InvalidDelegator(i);
            }
            if (hop.delegatee == address(0)) revert InvalidDelegatee(i);
            if (hop.prevHopHash != tip) revert InvalidPreviousHash(i);
            if (hop.allowedCapsMask == 0 || (hop.allowedCapsMask & ~T.SUPPORTED_CAPS_MASK) != 0) {
                revert InvalidCapabilityMask(i);
            }
            if (hop.maxValuePerCall == 0) revert InvalidHopLimit(i);
            if (
                (hop.allowedCapsMask & (uint256(1) << T.CAP_TRANSFER)) != 0
                    && hop.allowedRecipient == address(0)
            ) {
                revert InvalidHopRecipient(i);
            }
            if (hop.allowedTarget == address(0)) revert InvalidTarget();
            if (i != 0) _checkNarrowing(hops[i - 1], hop, i);
            // Four hops imply at most six comparisons. ID zero is a valid ERC-8004 identity.
            for (uint256 j; j < i; ++j) {
                if (hops[j].agentId == hop.agentId) revert DuplicateAgent(hop.agentId);
            }
            if (_expired(hop.deadline)) revert HopExpired(i);
            tip = PermitHashing.hashHop(hop);
            if (!_signedBy(tip, hop.signature, hop.delegator)) revert InvalidHopSignature(i);
            expectedDelegator = hop.delegatee;
        }
    }

    function _checkNarrowing(T.DelegationHop calldata parent, T.DelegationHop calldata child, uint256 index)
        private
        pure
    {
        if (
            child.allowedTarget != parent.allowedTarget || child.allowedRecipient != parent.allowedRecipient
                || child.minOutFloor != parent.minOutFloor
        ) revert ConstraintsChanged(index);
        if ((child.allowedCapsMask & ~parent.allowedCapsMask) != 0) revert CapabilitiesExpanded(index);
        if (child.maxValuePerCall > parent.maxValuePerCall) revert LimitIncreased(index);
        if (child.deadline > parent.deadline) revert DeadlineExtended(index);
    }

    function _verifyPermit(
        T.ExecutionPermit calldata permit,
        T.DelegationHop calldata last,
        bytes32 tip,
        bytes calldata data
    ) private view {
        if (permit.delegationTipHash != tip) revert InvalidTip();
        if (permit.executor != msg.sender || permit.executor != last.delegatee) revert InvalidExecutor();
        if (permit.agentId != last.agentId) revert InvalidFinalAgent();
        if (permit.target != last.allowedTarget || permit.target != address(vault)) revert InvalidTarget();
        if (_expired(permit.deadline)) revert PermitExpired();
        if (permit.deadline > last.deadline) revert PermitOutlivesDelegation();
        if ((last.allowedCapsMask & (uint256(1) << permit.capabilityId)) == 0) {
            revert CapabilityNotAllowed(permit.capabilityId);
        }
        if (permit.value == 0 || permit.value > last.maxValuePerCall) {
            revert InvalidValue(permit.value, last.maxValuePerCall);
        }
        if (keccak256(data) != permit.calldataHash) revert CalldataHashMismatch();
        if (!_signedBy(PermitHashing.hashPermit(permit), permit.gatewaySignature, gatewaySigner)) {
            revert InvalidPermitSignature();
        }
    }

    /// @dev Both allowed ABIs have exactly three static words. Comparing full address words also
    /// rejects non-canonical padding without truncating the input or relying on decoder panics.
    function _checkOperation(
        T.ExecutionPermit calldata permit,
        T.DelegationHop calldata last,
        bytes calldata data
    ) private pure {
        if (data.length != 4 + 3 * 32) revert InvalidCallLength(data.length);
        bytes4 selector = bytes4(data[:4]);
        (uint256 userWord, uint256 second, uint256 third) = abi.decode(data[4:], (uint256, uint256, uint256));
        if (userWord != uint256(uint160(permit.owner))) revert InvalidFundsOwner();
        if (permit.capabilityId == T.CAP_TRANSFER) {
            if (selector != IMockDeFiVault.transferOut.selector) revert InvalidFunction(selector);
            if (second != uint256(uint160(last.allowedRecipient))) revert RecipientMismatch();
            if (third != permit.value) revert AmountMismatch();
        } else {
            if (selector != IMockDeFiVault.swap.selector) revert InvalidFunction(selector);
            if (second != permit.value) revert AmountMismatch();
            if (third < last.minOutFloor) revert MinimumOutputTooLow();
        }
    }

    function _checkLiveState(T.DelegationHop[] calldata hops, T.ExecutionPermit calldata permit)
        private
        view
    {
        uint8 cap = permit.capabilityId;
        for (uint256 i; i < hops.length; ++i) {
            T.DelegationHop calldata hop = hops[i];
            uint256 id = hop.agentId;
            // M1 checks activity and current ownership together. On failure, distinguish the reason.
            if (!registry.isCurrentController(id, hop.delegatee)) {
                if (!registry.isAgentActive(id)) revert InactiveAgent(id);
                revert ControllerMismatch(id);
            }
            if (registry.isCapabilityPaused(id, cap)) revert CapabilityPaused(id, cap);
            if (registry.isCapabilityRevoked(permit.owner, id, cap)) revert CapabilityRevoked(id, cap);
            uint64 live = registry.getCapabilityAuthVersion(permit.owner, id, cap);
            uint64 signed = cap == T.CAP_SWAP ? hop.swapAuthVersion : hop.transferAuthVersion;
            if (live != signed || (i == hops.length - 1 && permit.authVersion != live)) {
                revert AuthVersionMismatch(id);
            }
        }
        if (registry.getPolicyVersion(permit.target) != permit.policyVersion) revert PolicyVersionMismatch();
    }

    function _expired(uint64 deadline) private view returns (bool) {
        // Signed deadlines explicitly use inclusive chain time, not randomness or exact wall time.
        // forge-lint: disable-next-line(block-timestamp)
        return block.timestamp > deadline;
    }

    function _signedBy(bytes32 structHash, bytes calldata signature, address expected)
        private
        view
        returns (bool)
    {
        (address signer, ECDSA.RecoverError err,) = ECDSA.tryRecover(_hashTypedDataV4(structHash), signature);
        return err == ECDSA.RecoverError.NoError && signer == expected;
    }
}
