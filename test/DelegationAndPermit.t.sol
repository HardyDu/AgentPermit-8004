// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {BaseTest} from "./BaseTest.t.sol";
import {TypedData} from "./helpers/TypedData.sol";
import {ExecutionPermitGateway} from "../src/ExecutionPermitGateway.sol";
import {IMockDeFiVault} from "../src/interfaces/IMockDeFiVault.sol";
import {PermitHashing} from "../src/libraries/PermitHashing.sol";
import {PermitTypes as T} from "../src/libraries/PermitTypes.sol";
import {MockDeFiVault} from "../src/mocks/MockDeFiVault.sol";

contract DelegationAndPermitTest is BaseTest {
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
}
