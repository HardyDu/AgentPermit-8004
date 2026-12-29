// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {ExecutionChecks} from "./helpers/ExecutionChecks.sol";
import {CallbackLedger} from "./helpers/CallbackLedger.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {AgentDelegationRegistry as Registry} from "../src/AgentDelegationRegistry.sol";
import {TypedData} from "./helpers/TypedData.sol";
import {ExecutionPermitGateway} from "../src/ExecutionPermitGateway.sol";
import {IMockDeFiVault} from "../src/interfaces/IMockDeFiVault.sol";
import {PermitHashing} from "../src/libraries/PermitHashing.sol";
import {PermitTypes as T} from "../src/libraries/PermitTypes.sol";
import {MockDeFiVault} from "../src/mocks/MockDeFiVault.sol";

contract DelegationAndPermitTest is ExecutionChecks {
    function test_HappyPath_TwoHopSwapAndTransfer() public {
        T.DelegationHop[] memory hops = buildChain(alice, 2);
        bytes memory transfer = transferData(40e6);
        bytes memory swap = swapData(40e6, 0.02 ether);
        T.ExecutionPermit memory first = issue(hops, TRANSFER, 40e6, 17, transfer);
        T.ExecutionPermit memory second = issue(hops, SWAP, 40e6, 18, swap);
        assertEq(first.delegationTipHash, second.delegationTipHash);
        assertEq(vault.balanceOf(alice), 500e6);
        assertEq(vault.balanceOf(bob), 0);
        assertFalse(gateway.usedNonces(alice, 17));
        assertFalse(gateway.usedNonces(alice, 18));

        vm.expectEmit(address(vault));
        emit IMockDeFiVault.TransferExecuted(alice, bob, 40e6);
        vm.expectEmit(address(gateway));
        emit ExecutionPermitGateway.PermitExecuted(
            alice, agentId[executor], TRANSFER, address(vault), 17, 40e6
        );
        bytes memory result = execute(hops, first, transfer);
        assertEq(result.length, 0);
        assertEq(vault.balanceOf(alice), 460e6);
        assertEq(vault.balanceOf(bob), 40e6);
        assertTrue(gateway.usedNonces(alice, 17));
        assertFalse(gateway.usedNonces(alice, 18));

        vm.expectEmit(address(vault));
        emit IMockDeFiVault.SwapExecuted(alice, 40e6, 0.02 ether);
        vm.expectEmit(address(gateway));
        emit ExecutionPermitGateway.PermitExecuted(alice, agentId[executor], SWAP, address(vault), 18, 40e6);
        result = execute(hops, second, swap);
        assertEq(abi.decode(result, (uint256)), 0.02 ether);
        assertEq(vault.balanceOf(alice), 420e6);
        assertEq(vault.wethBalanceOf(alice), 0.02 ether);
        assertEq(vault.balanceOf(bob), 40e6);
        assertTrue(gateway.usedNonces(alice, 18));
    }

    function test_SingleHopDirectToExecutor() public {
        T.DelegationHop[] memory hops = buildChain(alice, 1);
        assertEq(hops[0].delegatee, executor);
        assertEq(hops[0].prevHopHash, bytes32(0));
        bytes memory data = transferData(40e6);
        T.ExecutionPermit memory permit = issue(hops, TRANSFER, 40e6, 0, data);
        execute(hops, permit, data);
        assertEq(vault.balanceOf(alice), 460e6);
        assertEq(vault.balanceOf(bob), 40e6);
        assertTrue(gateway.usedNonces(alice, 0));
    }

    function test_TwoHopSwapFromFreshLedger() public {
        T.DelegationHop[] memory hops = buildChain(alice, 2);
        bytes memory data = swapData(40e6, FLOOR);
        T.ExecutionPermit memory permit = issue(hops, SWAP, 40e6, 19, data);
        assertEq(vault.wethBalanceOf(alice), 0);
        assertEq(abi.decode(execute(hops, permit, data), (uint256)), 0.02 ether);
        assertEq(vault.balanceOf(alice), 460e6);
        assertEq(vault.wethBalanceOf(alice), 0.02 ether);
    }

    function test_HappyPath_ThreeHopMonotonicNarrowing() public {
        T.DelegationHop[] memory hops = buildChain(alice, 3);
        hops[1].maxValuePerCall = 80e6;
        hops[1].deadline = START + 20 minutes;
        hops[2].allowedCapsMask = 1;
        hops[2].maxValuePerCall = 50e6;
        signChain(hops);
        assertEq(hops[0].delegatee, planner);
        assertEq(hops[1].delegatee, strategist);
        assertEq(hops[2].delegatee, executor);
        bytes memory data = swapData(40e6, FLOOR);
        T.ExecutionPermit memory permit = issue(hops, SWAP, 40e6, 20, data);
        execute(hops, permit, data);
        assertEq(vault.balanceOf(alice), 460e6);
        assertEq(vault.wethBalanceOf(alice), 0.02 ether);
        assertTrue(gateway.usedNonces(alice, 20));
    }

    function test_FourHopsReadEveryIdentityAndCapabilityAtExecution() public {
        T.DelegationHop[] memory hops = buildChain(alice, 4);
        bytes memory data = transferData(40e6);
        T.ExecutionPermit memory permit = issue(hops, TRANSFER, 40e6, 21, data);
        assertEq(hops[2].delegatee, riskAgent);
        // Set expectations after signing, so fixture reads cannot satisfy the gateway's checks.
        for (uint256 i; i < hops.length; ++i) {
            uint256 id = hops[i].agentId;
            vm.expectCall(
                address(registry), abi.encodeCall(registry.isCurrentController, (id, hops[i].delegatee)), 1
            );
            vm.expectCall(address(identity), abi.encodeCall(identity.ownerOf, (id)), 1);
            vm.expectCall(address(registry), abi.encodeCall(registry.isCapabilityPaused, (id, TRANSFER)), 1);
            vm.expectCall(
                address(registry), abi.encodeCall(registry.isCapabilityRevoked, (alice, id, TRANSFER)), 1
            );
            vm.expectCall(
                address(registry), abi.encodeCall(registry.getCapabilityAuthVersion, (alice, id, TRANSFER)), 1
            );
        }
        vm.expectCall(address(registry), abi.encodeCall(registry.getPolicyVersion, (address(vault))), 1);
        vm.expectCall(address(vault), data, 1);
        execute(hops, permit, data);
        assertEq(vault.balanceOf(alice), 460e6);
        assertEq(vault.balanceOf(bob), 40e6);
    }

    function test_IdenticalConstraintsAndInclusiveTimeAndValueLimits() public {
        T.DelegationHop[] memory hops = buildChain(alice, 2);
        hops[0].deadline = hops[1].deadline;
        hops[0].maxValuePerCall = hops[1].maxValuePerCall;
        signChain(hops);
        bytes memory data = transferData(60e6);
        T.ExecutionPermit memory permit = issue(hops, TRANSFER, 60e6, 22, data);
        permit.deadline = hops[1].deadline;
        permit.gatewaySignature = signPermit(permit);
        vm.warp(permit.deadline);
        execute(hops, permit, data);
        assertEq(vault.balanceOf(alice), 440e6);
        assertEq(vault.balanceOf(bob), 60e6);
        assertTrue(gateway.usedNonces(alice, 22));
    }

    function test_NonzeroVersionsAreIndependentForEveryAgentAndPolicy() public {
        vm.startPrank(alice);
        registry.revokeCapability(agentId[planner], TRANSFER);
        registry.reauthorizeCapability(agentId[planner], TRANSFER);
        for (uint256 i; i < 2; ++i) {
            registry.revokeCapability(agentId[executor], TRANSFER);
            registry.reauthorizeCapability(agentId[executor], TRANSFER);
        }
        vm.stopPrank();
        vm.prank(guardian);
        registry.bumpPolicyVersion(address(vault));
        T.DelegationHop[] memory hops = buildChain(alice, 2);
        bytes memory data = transferData(40e6);
        T.ExecutionPermit memory permit = issue(hops, TRANSFER, 40e6, 23, data);
        assertEq(hops[0].transferAuthVersion, 2);
        assertEq(hops[1].transferAuthVersion, 4);
        assertEq(permit.authVersion, 4);
        assertEq(permit.policyVersion, 1);
        execute(hops, permit, data);
        assertEq(vault.balanceOf(bob), 40e6);
    }

    function test_DomainLinksAndAllThreeSignersAgree() public {
        (
            bytes1 fields,
            string memory name,
            string memory version,
            uint256 chainId,
            address verifyingContract,,
        ) = gateway.eip712Domain();
        assertEq(fields, bytes1(0x0f));
        assertEq(name, "AgentPermit-8004");
        assertEq(version, "1");
        assertEq(chainId, block.chainid);
        assertEq(verifyingContract, address(gateway));
        assertEq(gateway.domainSeparator(), domain());

        T.DelegationHop[] memory hops = buildChain(alice, 2);
        bytes memory data = transferData(40e6);
        T.ExecutionPermit memory permit = issue(hops, TRANSFER, 40e6, 17, data);
        bytes32 root = PermitHashing.hashHop(hops[0]);
        bytes32 tip = PermitHashing.hashHop(hops[1]);
        assertEq(hops[1].prevHopHash, root);
        assertEq(permit.delegationTipHash, tip);
        assertEq(ECDSA.recover(TypedData.digest(domain(), root), hops[0].signature), alice);
        assertEq(ECDSA.recover(TypedData.digest(domain(), tip), hops[1].signature), planner);
        assertEq(
            ECDSA.recover(
                TypedData.digest(domain(), PermitHashing.hashPermit(permit)), permit.gatewaySignature
            ),
            signer
        );
        execute(hops, permit, data);
        assertEq(vault.balanceOf(bob), 40e6);
    }

    function test_VaultMinimumOutputFailureRollsBackDebitAndNonce() public {
        T.DelegationHop[] memory hops = buildChain(alice, 2);
        uint256 minOut = 0.02 ether + 1;
        bytes memory data = swapData(40e6, minOut);
        T.ExecutionPermit memory permit = issue(hops, SWAP, 40e6, 24, data);
        vm.expectRevert(abi.encodeWithSelector(MockDeFiVault.InsufficientOutput.selector, 0.02 ether, minOut));
        execute(hops, permit, data);
        assertEq(vault.balanceOf(alice), SEED);
        assertEq(vault.wethBalanceOf(alice), 0);
        assertFalse(gateway.usedNonces(alice, 24));
    }

    function test_SameUnconsumedPermitSucceedsAfterFunding() public {
        T.DelegationHop[] memory hops = buildChain(bob, 2);
        for (uint256 i; i < hops.length; ++i) {
            hops[i].allowedRecipient = alice;
        }
        signChain(hops);
        bytes memory data = abi.encodeCall(IMockDeFiVault.transferOut, (bob, alice, 40e6));
        T.ExecutionPermit memory permit = issue(hops, TRANSFER, 40e6, 25, data);
        vm.expectRevert(abi.encodeWithSelector(MockDeFiVault.InsufficientBalance.selector, 0, 40e6));
        execute(hops, permit, data);
        assertFalse(gateway.usedNonces(bob, 25));
        assertEq(vault.balanceOf(bob), 0);

        T.DelegationHop[] memory fundingHops = buildChain(alice, 2);
        bytes memory fundingData = transferData(40e6);
        T.ExecutionPermit memory funding = issue(fundingHops, TRANSFER, 40e6, 26, fundingData);
        execute(fundingHops, funding, fundingData);
        assertEq(vault.balanceOf(bob), 40e6);
        execute(hops, permit, data);
        assertTrue(gateway.usedNonces(bob, 25));
        assertEq(vault.balanceOf(bob), 0);
        assertEq(vault.balanceOf(alice), SEED);
    }

    function test_GatewayAndVaultBindingIsReciprocalAndFinal() public {
        assertEq(vault.gateway(), address(gateway));
        assertEq(address(gateway.vault()), address(vault));
        assertEq(address(gateway.registry()), address(registry));
        assertEq(gateway.gatewaySigner(), signer);
        vm.expectRevert(ExecutionPermitGateway.InvalidConfiguration.selector);
        new ExecutionPermitGateway(registry, vault, signer);
        vm.expectRevert(MockDeFiVault.AlreadyBound.selector);
        vault.bindGateway(gateway);
    }

    function test_Revert_PromptInjection_TamperedRecipientCalldata() public {
        T.DelegationHop[] memory hops = buildChain(alice, 2);
        bytes memory original = transferData(40e6);
        T.ExecutionPermit memory p = issue(hops, TRANSFER, 40e6, 30, original);
        bytes memory altered = abi.encodeCall(IMockDeFiVault.transferOut, (alice, outsider, 40e6));
        reject(hops, p, altered, abi.encodeWithSelector(ExecutionPermitGateway.CalldataHashMismatch.selector));
        assertEq(vault.balanceOf(outsider), 0);
        execute(hops, p, original);
        assertEq(vault.balanceOf(bob), 40e6);
    }

    function test_Revert_PromptInjection_ExceedsValueCap() public {
        T.DelegationHop[] memory hops = buildChain(alice, 2);
        bytes memory data = transferData(60e6 + 1);
        T.ExecutionPermit memory p = issue(hops, TRANSFER, 60e6 + 1, 31, data);
        reject(
            hops,
            p,
            data,
            abi.encodeWithSelector(ExecutionPermitGateway.InvalidValue.selector, 60e6 + 1, 60e6)
        );
        data = transferData(60e6);
        execute(hops, issue(hops, TRANSFER, 60e6, 31, data), data);
        assertEq(vault.balanceOf(bob), 60e6);
    }

    function test_PartialRevocation_BlocksTransferWhileKeepingSwapAlive() public {
        T.DelegationHop[] memory hops = buildChain(alice, 2);
        bytes memory data = transferData(40e6);
        bytes memory swap = swapData(40e6, FLOOR);
        T.ExecutionPermit memory oldTransfer = issue(hops, TRANSFER, 40e6, 32, data);
        T.ExecutionPermit memory oldSwap = issue(hops, SWAP, 40e6, 33, swap);
        uint256 id = agentId[planner];
        vm.prank(alice);
        registry.revokeCapability(id, TRANSFER);
        reject(
            hops,
            oldTransfer,
            data,
            abi.encodeWithSelector(ExecutionPermitGateway.CapabilityRevoked.selector, id, TRANSFER)
        );
        execute(hops, oldSwap, swap);
        assertEq(vault.wethBalanceOf(alice), 0.02 ether);
        assertEq(vault.balanceOf(bob), 0);
        assertFalse(gateway.usedNonces(alice, 32));
        assertTrue(gateway.usedNonces(alice, 33));
    }

    function test_Revert_PermitReplayAttack() public {
        T.DelegationHop[] memory hops = buildChain(alice, 2);
        bytes memory data = transferData(40e6);
        T.ExecutionPermit memory p = issue(hops, TRANSFER, 40e6, 34, data);
        execute(hops, p, data);
        reject(
            hops, p, data, abi.encodeWithSelector(ExecutionPermitGateway.NonceAlreadyUsed.selector, alice, 34)
        );
        assertEq(vault.balanceOf(alice), 460e6);
        assertEq(vault.balanceOf(bob), 40e6);
        assertTrue(gateway.usedNonces(alice, 34));
    }

    function _rejectExpansion(T.DelegationHop[] memory hops, bytes4 reason) private {
        signChain(hops);
        bytes memory data = transferData(40e6);
        reject(hops, issue(hops, TRANSFER, 40e6, 35, data), data, abi.encodeWithSelector(reason, 1));
    }

    function test_Revert_CrossHopPrivilegeEscalation() public {
        T.DelegationHop[] memory hops = buildChain(alice, 2);
        hops[0].allowedCapsMask = 2;
        _rejectExpansion(hops, ExecutionPermitGateway.CapabilitiesExpanded.selector);
        hops[0].allowedCapsMask = 3;
        hops[1].maxValuePerCall = 100e6 + 1;
        _rejectExpansion(hops, ExecutionPermitGateway.LimitIncreased.selector);
        hops[1].maxValuePerCall = 60e6;
        hops[1].deadline = hops[0].deadline + 1;
        _rejectExpansion(hops, ExecutionPermitGateway.DeadlineExtended.selector);
        hops[1].deadline = START + 10 minutes;
        hops[0].allowedTarget = outsider;
        _rejectExpansion(hops, ExecutionPermitGateway.ConstraintsChanged.selector);
        hops[0].allowedTarget = address(vault);
        hops[1].allowedRecipient = outsider;
        _rejectExpansion(hops, ExecutionPermitGateway.ConstraintsChanged.selector);
        hops[1].allowedRecipient = bob;
        hops[1].minOutFloor = FLOOR - 1;
        _rejectExpansion(hops, ExecutionPermitGateway.ConstraintsChanged.selector);
        hops[1].minOutFloor = FLOOR;
        signChain(hops);
        bytes memory data = transferData(40e6);
        execute(hops, issue(hops, TRANSFER, 40e6, 35, data), data);
        assertEq(vault.balanceOf(bob), 40e6);
    }

    function test_LocalizedPause_IsolatesOneCapabilityAndRecoversAfterConsecutiveReviews() public {
        uint256 id = agentId[planner];
        T.DelegationHop[] memory hops = buildChain(alice, 2);
        bytes memory data = transferData(40e6);
        bytes memory swap = swapData(40e6, FLOOR);
        T.ExecutionPermit memory transfer = issue(hops, TRANSFER, 40e6, 36, data);
        T.ExecutionPermit memory exchange = issue(hops, SWAP, 40e6, 37, swap);
        vm.prank(guardian);
        registry.pauseCapability(id, TRANSFER, "Local review");
        bytes memory reason =
            abi.encodeWithSelector(ExecutionPermitGateway.CapabilityPaused.selector, id, TRANSFER);
        reject(hops, transfer, data, reason);
        execute(hops, exchange, swap);
        submit(reviewerA, 1, id, true);
        vm.startPrank(reviewerB);
        vm.expectRevert(abi.encodeWithSelector(Registry.DuplicateReviewReceipt.selector, bytes32(uint256(1))));
        registry.submitReviewReceipt(bytes32(uint256(1)), id, TRANSFER, 1, true);
        vm.stopPrank();
        vm.prank(reviewerA);
        vm.expectRevert(abi.encodeWithSelector(Registry.DuplicateReviewer.selector, reviewerA));
        registry.submitReviewReceipt(bytes32(uint256(2)), id, TRANSFER, 1, true);
        submit(reviewerB, 3, id, false);
        assertEq(registry.consecutivePassCount(id, TRANSFER), 0);
        assertEq(registry.reviewRound(id, TRANSFER), 2);
        submit(reviewerB, 4, id, true);
        reject(hops, transfer, data, reason);
        submit(reviewerA, 5, id, true);
        execute(hops, transfer, data);
        assertFalse(registry.isCapabilityPaused(id, TRANSFER));
        assertEq(vault.balanceOf(bob), 40e6);
        assertEq(vault.wethBalanceOf(alice), 0.02 ether);
    }

    function test_Revert_ExpiredHopOrPermit() public {
        T.DelegationHop[] memory hops = buildChain(alice, 2);
        bytes memory data = transferData(40e6);
        T.ExecutionPermit memory p = issue(hops, TRANSFER, 40e6, 38, data);
        vm.warp(p.deadline + 1);
        reject(hops, p, data, abi.encodeWithSelector(ExecutionPermitGateway.PermitExpired.selector));
        vm.warp(hops[1].deadline + 1);
        reject(hops, p, data, abi.encodeWithSelector(ExecutionPermitGateway.HopExpired.selector, 1));
        vm.warp(hops[0].deadline + 1);
        reject(hops, p, data, abi.encodeWithSelector(ExecutionPermitGateway.HopExpired.selector, 0));
    }

    function test_Revert_PolicyVersionMismatch() public {
        T.DelegationHop[] memory hops = buildChain(alice, 2);
        bytes memory data = transferData(40e6);
        T.ExecutionPermit memory p = issue(hops, TRANSFER, 40e6, 39, data);
        vm.prank(guardian);
        registry.bumpPolicyVersion(address(vault));
        reject(hops, p, data, abi.encodeWithSelector(ExecutionPermitGateway.PolicyVersionMismatch.selector));
        execute(hops, issue(hops, TRANSFER, 40e6, 39, data), data);
        assertEq(vault.balanceOf(bob), 40e6);
    }

    function test_Revert_RevokedAgentCannotRecover() public {
        uint256 id = agentId[executor];
        T.DelegationHop[] memory hops = buildChain(alice, 2);
        bytes memory data = transferData(40e6);
        T.ExecutionPermit memory p = issue(hops, TRANSFER, 40e6, 40, data);
        vm.prank(guardian);
        registry.pauseCapability(id, TRANSFER, "Pending");
        submit(reviewerA, 1, id, true);
        vm.prank(alice);
        registry.revokeCapability(id, TRANSFER);
        vm.prank(admin);
        registry.revokeAgent(id);
        vm.prank(reviewerB);
        vm.expectRevert(abi.encodeWithSelector(Registry.PermanentlyRevoked.selector, id));
        registry.submitReviewReceipt(bytes32(uint256(2)), id, TRANSFER, 1, true);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Registry.PermanentlyRevoked.selector, id));
        registry.reauthorizeCapability(id, TRANSFER);
        reject(hops, p, data, abi.encodeWithSelector(ExecutionPermitGateway.InactiveAgent.selector, id));
    }

    function test_Revert_ReentrancyAttack() public {
        CallbackLedger probe = new CallbackLedger();
        vault = MockDeFiVault(address(probe));
        gateway = new ExecutionPermitGateway(registry, probe, signer);
        T.DelegationHop[] memory hops = buildChain(alice, 2);
        bytes memory data = transferData(40e6);
        T.ExecutionPermit memory p = issue(hops, TRANSFER, 40e6, 41, data);
        probe.configure(
            address(gateway), alice, SEED, abi.encodeCall(gateway.executeWithPermit, (hops, p, data))
        );
        execute(hops, p, data);
        assertEq(
            probe.rejection(), abi.encodeWithSelector(ReentrancyGuard.ReentrancyGuardReentrantCall.selector)
        );
        assertEq(probe.calls(), 1);
        assertEq(probe.balanceOf(alice), 460e6);
        assertEq(probe.balanceOf(bob), 40e6);
        assertTrue(gateway.usedNonces(alice, 41));
    }
}
