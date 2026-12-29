// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {ExecutionChecks} from "./helpers/ExecutionChecks.sol";
import {ExecutionPermitGateway as Gateway} from "../src/ExecutionPermitGateway.sol";
import {MockDeFiVault} from "../src/mocks/MockDeFiVault.sol";
import {PermitTypes as T} from "../src/libraries/PermitTypes.sol";

/// @dev Model only what this state machine changes. It does not read production state to decide success.
contract GatewayHandler is ExecutionChecks {
    uint64 private version;
    uint64 private round;
    bool private withdrawn;
    bool private paused;
    bool private disabled;
    address private firstVote;
    uint256 private receipt;
    uint256 private paid;
    uint256 private exchanged;
    uint256 private spentBits;
    uint256 public successes;
    uint256 public denials;
    uint256 public rollbacks;
    uint256 public replays;
    uint256 public toggles;
    uint256 public pauses;
    uint256 public failures;
    uint256 public reviews;
    uint256 public recoveries;
    uint256 public shutdowns;

    function toggleUserPermission() public {
        if (disabled) return;
        vm.prank(alice);
        if (withdrawn) registry.reauthorizeCapability(agentId[planner], TRANSFER);
        else registry.revokeCapability(agentId[planner], TRANSFER);
        withdrawn = !withdrawn;
        ++version;
        ++toggles;
    }

    function startReview() public {
        if (disabled || paused) return;
        vm.prank(guardian);
        registry.pauseCapability(agentId[planner], TRANSFER, "Model");
        paused = true;
        firstVote = address(0);
        ++round;
        ++pauses;
    }

    function approveReview(bool chooseFirst) public {
        if (disabled || !paused) return;
        address voter = chooseFirst ? reviewerA : reviewerB;
        // Keep votes independent even when consecutive generated choices coincide.
        if (voter == firstVote) voter = voter == reviewerA ? reviewerB : reviewerA;
        submit(voter, ++receipt, agentId[planner], true);
        ++reviews;
        if (firstVote == address(0)) {
            firstVote = voter;
        } else {
            firstVote = address(0);
            paused = false;
            ++recoveries;
        }
    }

    function failReview() public {
        if (disabled || !paused) return;
        submit(reviewerA, ++receipt, agentId[planner], false);
        ++round;
        firstVote = address(0);
        ++failures;
    }

    function disableAgent(uint8 trigger) public {
        if (disabled || trigger % 4 != 0) return;
        vm.prank(admin);
        registry.revokeAgent(agentId[planner]);
        disabled = true;
        ++shutdowns;
    }

    // A small nonce space deliberately makes collisions frequent across capabilities and paths.
    function attempt(uint8 seed, bool transfer, bool bypassPlanner) public {
        uint256 nonce = seed % 16;
        uint8 cap = transfer ? TRANSFER : SWAP;
        T.DelegationHop[] memory h = buildChain(alice, bypassPlanner ? 1 : 2);
        bytes memory data = transfer ? transferData(1e6) : swapData(1e6, 0);
        if (!transfer) {
            for (uint256 i; i < h.length; ++i) {
                h[i].minOutFloor = 0;
            }
            signChain(h);
        }
        T.ExecutionPermit memory p = issue(h, cap, 1e6, nonce, data);
        uint256 id = agentId[planner];
        bytes memory reason;
        if (!bypassPlanner && disabled) {
            reason = abi.encodeWithSelector(Gateway.InactiveAgent.selector, id);
        } else if (!bypassPlanner && transfer && paused) {
            reason = abi.encodeWithSelector(Gateway.CapabilityPaused.selector, id, cap);
        } else if (!bypassPlanner && transfer && withdrawn) {
            reason = abi.encodeWithSelector(Gateway.CapabilityRevoked.selector, id, cap);
        } else if (_spent(nonce)) {
            reason = abi.encodeWithSelector(Gateway.NonceAlreadyUsed.selector, alice, nonce);
        }
        if (reason.length != 0) {
            reject(h, p, data, reason);
            ++denials;
            return;
        }
        execute(h, p, data);
        if (transfer) paid += 1e6;
        else exchanged += 1e6;
        spentBits |= uint256(1) << nonce;
        ++successes;
        reject(h, p, data, abi.encodeWithSelector(Gateway.NonceAlreadyUsed.selector, alice, nonce));
        ++replays;
    }

    function failAtVault() public {
        T.DelegationHop[] memory h = buildChain(alice, 1);
        bytes memory data = swapData(40e6, 0.02 ether + 1);
        T.ExecutionPermit memory p = issue(h, SWAP, 40e6, 100, data);
        reject(
            h,
            p,
            data,
            abi.encodeWithSelector(MockDeFiVault.InsufficientOutput.selector, 0.02 ether, 0.02 ether + 1)
        );
        ++rollbacks;
    }

    function _spent(uint256 n) private view returns (bool) {
        return ((spentBits >> n) & 1) == 1;
    }

    function assertModel() external view {
        uint256 id = agentId[planner];
        assertEq(registry.isAgentActive(id), !disabled);
        assertEq(registry.isCapabilityRevoked(alice, id, TRANSFER), withdrawn);
        assertEq(registry.isCapabilityPaused(id, TRANSFER), paused);
        assertEq(registry.reviewRound(id, TRANSFER), round);
        assertEq(registry.consecutivePassCount(id, TRANSFER), firstVote == address(0) ? 0 : 1);
        assertEq(registry.getCapabilityAuthVersion(alice, id, TRANSFER), version);
        assertEq(registry.getCapabilityAuthVersion(alice, id, SWAP), 0);
        assertEq(registry.getCapabilityAuthVersion(bob, id, TRANSFER), 0);
        assertEq(registry.getCapabilityAuthVersion(alice, agentId[executor], TRANSFER), 0);
        assertFalse(registry.isCapabilityPaused(id, SWAP));
        assertEq(vault.balanceOf(alice), SEED - paid - exchanged);
        assertEq(vault.balanceOf(bob), paid);
        assertEq(vault.wethBalanceOf(alice), exchanged * 1e12 / 2000);
        assertEq(successes, replays);
        assertFalse(gateway.usedNonces(alice, 100));
        for (uint256 n; n < 16; ++n) {
            assertEq(gateway.usedNonces(alice, n), _spent(n));
        }
    }
}

contract PermitGatewayInvariantTest is Test {
    GatewayHandler private handler;

    function setUp() public {
        handler = new GatewayHandler();
        handler.setUp();
        bytes4[] memory choices = new bytes4[](7);
        choices[0] = handler.toggleUserPermission.selector;
        choices[1] = handler.startReview.selector;
        choices[2] = handler.approveReview.selector;
        choices[3] = handler.failReview.selector;
        choices[4] = handler.disableAgent.selector;
        choices[5] = handler.attempt.selector;
        choices[6] = handler.failAtVault.selector;
        targetContract(address(handler));
        targetSelector(FuzzSelector({addr: address(handler), selectors: choices}));
    }

    function invariant_LedgerAndAuthorityMatchIndependentModel() public view {
        handler.assertModel();
    }

    function afterInvariant() public {
        if (vm.envOr("AGENTPERMIT_RECORD_COUNTERS", false)) {
            string memory row = string.concat(
                vm.toString(handler.successes()),
                ",",
                vm.toString(handler.denials()),
                ",",
                vm.toString(handler.rollbacks()),
                ",",
                vm.toString(handler.replays()),
                ",",
                vm.toString(handler.toggles()),
                ",",
                vm.toString(handler.pauses()),
                ",",
                vm.toString(handler.failures()),
                ",",
                vm.toString(handler.reviews()),
                ",",
                vm.toString(handler.recoveries()),
                ",",
                vm.toString(handler.shutdowns())
            );
            vm.writeLine(".local/metrics/invariants.csv", row);
        }
        emit log_named_uint("successes", handler.successes());
        emit log_named_uint("denials", handler.denials());
        emit log_named_uint("rollbacks", handler.rollbacks());
        emit log_named_uint("replays", handler.replays());
        emit log_named_uint("toggles", handler.toggles());
        emit log_named_uint("pauses", handler.pauses());
        emit log_named_uint("failed reviews", handler.failures());
        emit log_named_uint("approvals", handler.reviews());
        emit log_named_uint("recoveries", handler.recoveries());
        emit log_named_uint("shutdowns", handler.shutdowns());
    }

    // Guaranteed witness for every kind of state transition, separate from random call counts.
    function test_StatefulLifecycleHasSuccessfulAndRejectedExecutions() public {
        handler.attempt(0, true, false);
        handler.toggleUserPermission();
        handler.attempt(1, true, false);
        handler.attempt(1, false, false);
        handler.toggleUserPermission();
        handler.startReview();
        handler.approveReview(true);
        handler.failReview();
        handler.approveReview(false);
        handler.attempt(2, true, false);
        handler.approveReview(true);
        handler.attempt(2, true, false);
        handler.failAtVault();
        handler.disableAgent(0);
        handler.attempt(3, false, false);
        handler.attempt(3, true, true);
        handler.assertModel();
        assertEq(handler.successes(), 4);
        assertEq(handler.denials(), 3);
        assertEq(handler.rollbacks(), 1);
        assertEq(handler.recoveries(), 1);
        assertEq(handler.shutdowns(), 1);
        afterInvariant();
    }
}
