// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ExecutionChecks} from "./helpers/ExecutionChecks.sol";
import {ExecutionPermitGateway as Gateway} from "../src/ExecutionPermitGateway.sol";
import {IMockDeFiVault as Vault} from "../src/interfaces/IMockDeFiVault.sol";
import {MockDeFiVault} from "../src/mocks/MockDeFiVault.sol";
import {PermitTypes as T} from "../src/libraries/PermitTypes.sol";

contract PermitGatewayFuzzTest is ExecutionChecks {
    // Enumerate allowed sets explicitly so the oracle does not repeat the gateway's bitwise predicate.
    function testFuzz_NarrowingLimitsAlwaysEnforced(
        uint8 parentSeed,
        uint8 childSeed,
        uint96 limitSeed,
        uint96 childLimitSeed,
        uint96 amountSeed,
        bool transfer
    ) public {
        uint256 parent = bound(parentSeed, 1, 3);
        uint256 child = bound(childSeed, 1, 3);
        uint256 initial = bound(limitSeed, 20e6, 200e6);
        uint256 narrowed = bound(childLimitSeed, 20e6, 200e6);
        uint256 amount = bound(amountSeed, 20e6, 200e6);
        uint8 cap = transfer ? TRANSFER : SWAP;
        T.DelegationHop[] memory h = buildChain(alice, 2);
        h[0].allowedCapsMask = parent;
        h[1].allowedCapsMask = child;
        h[0].maxValuePerCall = initial;
        h[1].maxValuePerCall = narrowed;
        signChain(h);
        bytes memory data = transfer ? transferData(amount) : swapData(amount, FLOOR);
        T.ExecutionPermit memory p = issue(h, cap, amount, 1, data);
        if (parent != 3 && parent != child) {
            reject(h, p, data, abi.encodeWithSelector(Gateway.CapabilitiesExpanded.selector, 1));
        } else if (initial < narrowed) {
            reject(h, p, data, abi.encodeWithSelector(Gateway.LimitIncreased.selector, 1));
        } else if ((transfer && child == 1) || (!transfer && child == 2)) {
            reject(h, p, data, abi.encodeWithSelector(Gateway.CapabilityNotAllowed.selector, cap));
        } else if (amount > narrowed) {
            reject(h, p, data, abi.encodeWithSelector(Gateway.InvalidValue.selector, amount, narrowed));
        } else {
            execute(h, p, data);
            assertEq(vault.balanceOf(alice), SEED - amount);
            assertTrue(gateway.usedNonces(alice, 1));
        }
        // Every generated amount must also be executable under a matching, narrow grant.
        h[0].allowedCapsMask = 3;
        h[1].allowedCapsMask = transfer ? 2 : 1;
        h[0].maxValuePerCall = 200e6;
        h[1].maxValuePerCall = amount;
        signChain(h);
        uint256 before = vault.balanceOf(alice);
        execute(h, issue(h, cap, amount, 2, data), data);
        assertEq(vault.balanceOf(alice), before - amount);
    }

    function testFuzz_AnySingleBitFlipInCalldataReverts(uint16 position, bool transfer, uint8 depth) public {
        T.DelegationHop[] memory h = buildChain(alice, bound(depth, 1, 4));
        bytes memory data = transfer ? transferData(40e6) : swapData(40e6, FLOOR);
        T.ExecutionPermit memory p = issue(h, transfer ? TRANSFER : SWAP, 40e6, 3, data);
        uint256 bit = bound(position, 0, data.length * 8 - 1);
        bytes memory changed = bytes.concat(data);
        bytes8 masks = hex"0102040810204080";
        changed[bit / 8] ^= masks[bit % 8];
        assertNotEq(keccak256(changed), keccak256(data));
        reject(h, p, changed, abi.encodeWithSelector(Gateway.CalldataHashMismatch.selector));
        execute(h, p, data);
        assertEq(vault.balanceOf(alice), 460e6);
    }

    function testFuzz_DeadlineMonotonicity(uint16 a, uint16 b, uint16 c, uint16 elapsed) public {
        T.DelegationHop[] memory h = buildChain(alice, 2);
        h[0].deadline = START + a;
        h[1].deadline = START + b;
        signChain(h);
        bytes memory data = transferData(40e6);
        T.ExecutionPermit memory p = issue(h, TRANSFER, 40e6, 4, data);
        p.deadline = START + c;
        p.gatewaySignature = signPermit(p);
        vm.warp(START + elapsed);
        if (elapsed > a) {
            reject(h, p, data, abi.encodeWithSelector(Gateway.HopExpired.selector, 0));
        } else if (b > a) {
            reject(h, p, data, abi.encodeWithSelector(Gateway.DeadlineExtended.selector, 1));
        } else if (elapsed > b) {
            reject(h, p, data, abi.encodeWithSelector(Gateway.HopExpired.selector, 1));
        } else if (elapsed > c) {
            reject(h, p, data, abi.encodeWithSelector(Gateway.PermitExpired.selector));
        } else if (c > b) {
            reject(h, p, data, abi.encodeWithSelector(Gateway.PermitOutlivesDelegation.selector));
        } else {
            execute(h, p, data);
            assertTrue(gateway.usedNonces(alice, 4));
        }
        // Independently exercise the inclusive boundary on every run.
        h[0].deadline = START + elapsed;
        h[1].deadline = START + elapsed;
        signChain(h);
        p = issue(h, TRANSFER, 40e6, 5, data);
        p.deadline = START + elapsed;
        p.gatewaySignature = signPermit(p);
        execute(h, p, data);
        assertTrue(gateway.usedNonces(alice, 5));
    }

    function testFuzz_UniqueNonceCannotReplay(uint256 nonce, uint96 amountSeed) public {
        uint256 amount = bound(amountSeed, 1, 60e6);
        T.DelegationHop[] memory h = buildChain(alice, 2);
        T.DelegationHop[] memory reverse = buildChain(bob, 1);
        reverse[0].allowedRecipient = alice;
        signChain(reverse);
        bytes memory data = transferData(amount);
        bytes memory back = abi.encodeCall(Vault.transferOut, (bob, alice, amount));
        T.ExecutionPermit memory payout = issue(h, TRANSFER, amount, nonce, data);
        T.ExecutionPermit memory repayment = issue(reverse, TRANSFER, amount, nonce, back);
        reject(
            reverse,
            repayment,
            back,
            abi.encodeWithSelector(MockDeFiVault.InsufficientBalance.selector, 0, amount)
        );
        execute(h, payout, data);
        reject(h, payout, data, abi.encodeWithSelector(Gateway.NonceAlreadyUsed.selector, alice, nonce));
        assertFalse(gateway.usedNonces(bob, nonce));
        execute(reverse, repayment, back);
        reject(
            reverse, repayment, back, abi.encodeWithSelector(Gateway.NonceAlreadyUsed.selector, bob, nonce)
        );
        assertEq(vault.balanceOf(alice), SEED);
        assertEq(vault.balanceOf(bob), 0);
    }
}
