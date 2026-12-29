// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ExecutionChecks} from "./helpers/ExecutionChecks.sol";
import {ExecutionPermitGateway as Gateway} from "../src/ExecutionPermitGateway.sol";
import {IMockDeFiVault as Vault} from "../src/interfaces/IMockDeFiVault.sol";
import {PermitTypes as T} from "../src/libraries/PermitTypes.sol";

contract PermitBoundaryTest is ExecutionChecks {
    function _grant()
        private
        view
        returns (T.DelegationHop[] memory h, T.ExecutionPermit memory p, bytes memory data)
    {
        h = buildChain(alice, 2);
        data = transferData(40e6);
        p = issue(h, TRANSFER, 40e6, 60, data);
    }

    function test_ZeroAndFiveHopsFailAtCountCheck() public {
        (, T.ExecutionPermit memory p, bytes memory data) = _grant();
        reject(new T.DelegationHop[](0), p, data, abi.encodeWithSelector(Gateway.InvalidHopCount.selector, 0));
        reject(new T.DelegationHop[](5), p, data, abi.encodeWithSelector(Gateway.InvalidHopCount.selector, 5));
    }

    function test_IndexAndParentCommitmentAreBound() public {
        (T.DelegationHop[] memory h, T.ExecutionPermit memory p, bytes memory data) = _grant();
        h[1].hopIndex = 0;
        reject(h, p, data, abi.encodeWithSelector(Gateway.InvalidHopIndex.selector, 1));
        h[1].hopIndex = 1;
        h[1].prevHopHash = bytes32(0);
        h[1].signature = signHop(h[1]);
        reject(h, p, data, abi.encodeWithSelector(Gateway.InvalidPreviousHash.selector, 1));
        signChain(h);
        h[0].prevHopHash = bytes32(uint256(1));
        reject(h, p, data, abi.encodeWithSelector(Gateway.InvalidPreviousHash.selector, 0));
    }

    function test_WrongRootOrBrokenDelegatorOrRepeatedAgentRejected() public {
        (T.DelegationHop[] memory h, T.ExecutionPermit memory p, bytes memory data) = _grant();
        p.owner = bob;
        p.gatewaySignature = signPermit(p);
        reject(h, p, data, abi.encodeWithSelector(Gateway.InvalidDelegator.selector, 0));
        p = issue(h, TRANSFER, 40e6, 60, data);
        h[1].delegator = alice;
        reject(h, p, data, abi.encodeWithSelector(Gateway.InvalidDelegator.selector, 1));
        h[1].delegator = planner;
        h[1].agentId = h[0].agentId;
        signChain(h);
        reject(h, p, data, abi.encodeWithSelector(Gateway.DuplicateAgent.selector, h[0].agentId));
    }

    function test_GrantRequiresPositiveLimitSupportedMaskAndRecipient() public {
        (T.DelegationHop[] memory h, T.ExecutionPermit memory p, bytes memory data) = _grant();
        h[0].maxValuePerCall = 0;
        reject(h, p, data, abi.encodeWithSelector(Gateway.InvalidHopLimit.selector, 0));
        h[0].maxValuePerCall = 100e6;
        h[0].allowedCapsMask = 0;
        reject(h, p, data, abi.encodeWithSelector(Gateway.InvalidCapabilityMask.selector, 0));
        h[0].allowedCapsMask = 7;
        reject(h, p, data, abi.encodeWithSelector(Gateway.InvalidCapabilityMask.selector, 0));
        h[0].allowedCapsMask = 3;
        h[0].allowedRecipient = address(0);
        reject(h, p, data, abi.encodeWithSelector(Gateway.InvalidHopRecipient.selector, 0));
        h[0].allowedRecipient = bob;
        h[0].allowedTarget = address(0);
        reject(h, p, data, abi.encodeWithSelector(Gateway.InvalidTarget.selector));
        h[0].allowedTarget = address(vault);
        h[0].delegatee = address(0);
        reject(h, p, data, abi.encodeWithSelector(Gateway.InvalidDelegatee.selector, 0));
    }

    function test_WrongSignerForEitherHopAndMalformedSignature() public {
        (T.DelegationHop[] memory h, T.ExecutionPermit memory p, bytes memory data) = _grant();
        bytes memory first = h[0].signature;
        h[0].signature = h[1].signature;
        reject(h, p, data, abi.encodeWithSelector(Gateway.InvalidHopSignature.selector, 0));
        h[0].signature = first;
        h[1].signature = first;
        reject(h, p, data, abi.encodeWithSelector(Gateway.InvalidHopSignature.selector, 1));
        h[1].signature = hex"0102";
        reject(h, p, data, abi.encodeWithSelector(Gateway.InvalidHopSignature.selector, 1));
        signChain(h);
        p.gatewaySignature = h[0].signature;
        reject(h, p, data, abi.encodeWithSelector(Gateway.InvalidPermitSignature.selector));
        p.gatewaySignature = hex"";
        reject(h, p, data, abi.encodeWithSelector(Gateway.InvalidPermitSignature.selector));
    }

    function test_OtherChainSignaturesDoNotValidateForDelegationOrPermit() public {
        (T.DelegationHop[] memory h, T.ExecutionPermit memory p, bytes memory data) = _grant();
        // Read through a call boundary. Optimized Solidity may re-evaluate block.chainid across VM changes.
        (,,, uint256 chain,,,) = gateway.eip712Domain();
        vm.chainId(chain + 1);
        bytes memory wrongRoot = signHop(h[0]);
        bytes memory wrongPermit = signPermit(p);
        vm.chainId(chain);
        (,,, uint256 restored,,,) = gateway.eip712Domain();
        assertEq(restored, chain);
        bytes memory original = h[0].signature;
        h[0].signature = wrongRoot;
        reject(h, p, data, abi.encodeWithSelector(Gateway.InvalidHopSignature.selector, 0));
        h[0].signature = original;
        p.gatewaySignature = wrongPermit;
        reject(h, p, data, abi.encodeWithSelector(Gateway.InvalidPermitSignature.selector));
    }

    function test_OtherGatewayInDomainIsRejected() public {
        (T.DelegationHop[] memory h, T.ExecutionPermit memory p, bytes memory data) = _grant();
        Gateway current = gateway;
        gateway = Gateway(address(outsider));
        bytes memory other = signPermit(p);
        gateway = current;
        p.gatewaySignature = other;
        reject(h, p, data, abi.encodeWithSelector(Gateway.InvalidPermitSignature.selector));
    }

    function test_ExecutorBoundToCallerAndFinalDelegatee() public {
        (T.DelegationHop[] memory h, T.ExecutionPermit memory p, bytes memory data) = _grant();
        rejectAs(outsider, h, p, data, abi.encodeWithSelector(Gateway.InvalidExecutor.selector));
        p.executor = outsider;
        p.gatewaySignature = signPermit(p);
        rejectAs(outsider, h, p, data, abi.encodeWithSelector(Gateway.InvalidExecutor.selector));
    }

    function test_PermitBindsTipLastIdTargetAndExpiry() public {
        (T.DelegationHop[] memory h, T.ExecutionPermit memory p, bytes memory data) = _grant();
        p.delegationTipHash = h[1].prevHopHash;
        p.gatewaySignature = signPermit(p);
        reject(h, p, data, abi.encodeWithSelector(Gateway.InvalidTip.selector));
        p = issue(h, TRANSFER, 40e6, 60, data);
        p.agentId = h[0].agentId;
        p.gatewaySignature = signPermit(p);
        reject(h, p, data, abi.encodeWithSelector(Gateway.InvalidFinalAgent.selector));
        p = issue(h, TRANSFER, 40e6, 60, data);
        p.target = outsider;
        p.gatewaySignature = signPermit(p);
        reject(h, p, data, abi.encodeWithSelector(Gateway.InvalidTarget.selector));
        p = issue(h, TRANSFER, 40e6, 60, data);
        p.deadline = h[1].deadline + 1;
        p.gatewaySignature = signPermit(p);
        reject(h, p, data, abi.encodeWithSelector(Gateway.PermitOutlivesDelegation.selector));
    }

    function test_UnknownReservedOrMissingCapability() public {
        (T.DelegationHop[] memory h, T.ExecutionPermit memory p, bytes memory data) = _grant();
        p.capabilityId = 255;
        p.gatewaySignature = signPermit(p);
        reject(h, p, data, abi.encodeWithSelector(Gateway.CapabilityNotAllowed.selector, 255));
        p.capabilityId = T.CAP_LEND;
        p.gatewaySignature = signPermit(p);
        reject(h, p, data, abi.encodeWithSelector(Gateway.CapabilityNotAllowed.selector, T.CAP_LEND));
        h[1].allowedCapsMask = 1;
        signChain(h);
        reject(
            h,
            issue(h, TRANSFER, 40e6, 60, data),
            data,
            abi.encodeWithSelector(Gateway.CapabilityNotAllowed.selector, TRANSFER)
        );
    }

    function test_UnapprovedAmountBelowCapStillChangesTheCallHash() public {
        (T.DelegationHop[] memory h, T.ExecutionPermit memory p, bytes memory data) = _grant();
        bytes memory changed = transferData(50e6);
        reject(h, p, changed, abi.encodeWithSelector(Gateway.CalldataHashMismatch.selector));
        p.calldataHash = keccak256(changed);
        reject(h, p, changed, abi.encodeWithSelector(Gateway.InvalidPermitSignature.selector));
        execute(h, issue(h, TRANSFER, 40e6, 60, data), data);
        assertEq(vault.balanceOf(bob), 40e6);
    }

    // Issue the exact bytes under test so the signature and calldata commitment both pass.
    function _semantic(uint8 cap, bytes memory data, bytes memory reason) private {
        T.DelegationHop[] memory h = buildChain(alice, 2);
        T.ExecutionPermit memory p = issue(h, cap, 40e6, 61, data);
        assertEq(keccak256(data), p.calldataHash);
        reject(h, p, data, reason);
    }

    function test_SignedTransferWrongOwnerRecipientOrAmount() public {
        _semantic(
            TRANSFER,
            abi.encodeCall(Vault.transferOut, (bob, bob, 40e6)),
            abi.encodeWithSelector(Gateway.InvalidFundsOwner.selector)
        );
        _semantic(
            TRANSFER,
            abi.encodeCall(Vault.transferOut, (alice, outsider, 40e6)),
            abi.encodeWithSelector(Gateway.RecipientMismatch.selector)
        );
        _semantic(TRANSFER, transferData(40e6 + 1), abi.encodeWithSelector(Gateway.AmountMismatch.selector));
    }

    function test_SignedSwapWrongOwnerAmountOrMinimum() public {
        _semantic(
            SWAP,
            abi.encodeCall(Vault.swap, (bob, 40e6, FLOOR)),
            abi.encodeWithSelector(Gateway.InvalidFundsOwner.selector)
        );
        _semantic(SWAP, swapData(40e6 - 1, FLOOR), abi.encodeWithSelector(Gateway.AmountMismatch.selector));
        _semantic(
            SWAP, swapData(40e6, FLOOR - 1), abi.encodeWithSelector(Gateway.MinimumOutputTooLow.selector)
        );
    }

    function test_SignedSelectorsMustMatchCapability() public {
        _semantic(
            TRANSFER,
            swapData(40e6, FLOOR),
            abi.encodeWithSelector(Gateway.InvalidFunction.selector, Vault.swap.selector)
        );
        _semantic(
            SWAP,
            transferData(40e6),
            abi.encodeWithSelector(Gateway.InvalidFunction.selector, Vault.transferOut.selector)
        );
        _semantic(
            TRANSFER,
            abi.encodeWithSelector(bytes4(0xdeadbeef), alice, bob, 40e6),
            abi.encodeWithSelector(Gateway.InvalidFunction.selector, bytes4(0xdeadbeef))
        );
    }

    function test_SignedCallRequiresExactlyThreeCanonicalWords() public {
        _semantic(TRANSFER, hex"12", abi.encodeWithSelector(Gateway.InvalidCallLength.selector, 1));
        _semantic(
            TRANSFER,
            bytes.concat(transferData(40e6), hex"00"),
            abi.encodeWithSelector(Gateway.InvalidCallLength.selector, 101)
        );
        bytes memory padded = transferData(40e6);
        padded[4] = 0x01;
        _semantic(TRANSFER, padded, abi.encodeWithSelector(Gateway.InvalidFundsOwner.selector));
        padded = transferData(40e6);
        padded[36] = 0x01;
        _semantic(TRANSFER, padded, abi.encodeWithSelector(Gateway.RecipientMismatch.selector));
    }

    function test_NativeValueRejectedBeforeExecution() public {
        (T.DelegationHop[] memory h, T.ExecutionPermit memory p, bytes memory data) = _grant();
        bytes32 prior = _state(p);
        vm.deal(executor, 1);
        vm.prank(executor);
        (bool ok, bytes memory result) =
            address(gateway).call{value: 1}(abi.encodeCall(gateway.executeWithPermit, (h, p, data)));
        assertFalse(ok);
        assertEq(result.length, 0);
        assertEq(address(gateway).balance, 0);
        assertEq(executor.balance, 1);
        assertEq(prior, _state(p));
        execute(h, p, data);
        assertEq(vault.balanceOf(bob), 40e6);
    }

    function test_ZeroValueRejected() public {
        T.DelegationHop[] memory h = buildChain(alice, 2);
        bytes memory data = transferData(0);
        reject(
            h,
            issue(h, TRANSFER, 0, 62, data),
            data,
            abi.encodeWithSelector(Gateway.InvalidValue.selector, 0, 60e6)
        );
    }

    function test_BothOwnersCanConsumeTheSameNumberIndependently() public {
        (T.DelegationHop[] memory h, T.ExecutionPermit memory p, bytes memory data) = _grant();
        execute(h, p, data);
        assertFalse(gateway.usedNonces(bob, p.nonce));
        T.DelegationHop[] memory reverse = buildChain(bob, 1);
        reverse[0].allowedRecipient = alice;
        signChain(reverse);
        bytes memory back = abi.encodeCall(Vault.transferOut, (bob, alice, 40e6));
        execute(reverse, issue(reverse, TRANSFER, 40e6, p.nonce, back), back);
        assertTrue(gateway.usedNonces(alice, p.nonce));
        assertTrue(gateway.usedNonces(bob, p.nonce));
        assertEq(vault.balanceOf(alice), SEED);
    }
}
