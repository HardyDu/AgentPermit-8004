// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {IMockDeFiVault} from "../src/interfaces/IMockDeFiVault.sol";
import {PermitTypes as T} from "../src/libraries/PermitTypes.sol";
import {PermitHashing} from "../src/libraries/PermitHashing.sol";
import {TypedData} from "./helpers/TypedData.sol";

// Foundry 1.7.1 provides this independent JSON encoder. The pinned forge-std predates its interface.
interface ITypedDataVm {
    function eip712HashTypedData(string calldata jsonData) external pure returns (bytes32 digest);
}

contract PermitHashingTest is Test {
    function test_TypeHashesMatchPublishedWireSchema() public pure {
        assertEq(
            T.DELEGATION_HOP_TYPEHASH, 0xe476b7ee4600fc0865f1c72578eec5d26049416abb7559d80e1a455b8585239b
        );
        assertEq(
            T.EXECUTION_PERMIT_TYPEHASH, 0xe1944fa0912abc4ca90822cac6bf66db9c4d9759a746ed70f597f901c4b49d15
        );
    }

    address private constant ALICE = 0x1111111111111111111111111111111111111111;
    address private constant PLANNER = 0x2222222222222222222222222222222222222222;
    address private constant EXECUTOR = 0x3333333333333333333333333333333333333333;
    address private constant BOB = 0x4444444444444444444444444444444444444444;
    address private constant VAULT = 0x5555555555555555555555555555555555555555;
    address private constant GATEWAY = 0x6666666666666666666666666666666666666666;

    function _first() private pure returns (T.DelegationHop memory hop) {
        hop.delegator = ALICE;
        hop.delegatee = PLANNER;
        hop.allowedCapsMask = 3;
        hop.maxValuePerCall = 100e6;
        hop.allowedTarget = VAULT;
        hop.allowedRecipient = BOB;
        hop.minOutFloor = 0.01 ether;
        hop.swapAuthVersion = 2;
        hop.transferAuthVersion = 4;
        hop.deadline = 2_000_001_800;
    }

    function _second() private pure returns (T.DelegationHop memory hop) {
        hop = _first();
        hop.prevHopHash = PermitHashing.hashHop(hop);
        hop.hopIndex = 1;
        hop.agentId = 1;
        hop.delegator = PLANNER;
        hop.delegatee = EXECUTOR;
        hop.maxValuePerCall = 60e6;
        hop.swapAuthVersion = 6;
        hop.transferAuthVersion = 8;
        hop.deadline = 2_000_000_600;
    }

    function _permit() private pure returns (T.ExecutionPermit memory permit) {
        permit.delegationTipHash = PermitHashing.hashHop(_second());
        permit.owner = ALICE;
        permit.executor = EXECUTOR;
        permit.agentId = 1;
        permit.capabilityId = T.CAP_TRANSFER;
        permit.target = VAULT;
        permit.calldataHash = keccak256(abi.encodeCall(IMockDeFiVault.transferOut, (ALICE, BOB, 40e6)));
        permit.value = 40e6;
        permit.authVersion = 8;
        permit.policyVersion = 3;
        permit.nonce = 17;
        permit.deadline = 2_000_000_300;
    }

    function _checkVector(string memory file, bytes32 structHash, bytes32 expected) private view {
        string memory json = vm.readFile(string.concat("test/fixtures/eip712/", file, ".json"));
        bytes32 fromWalletJson = ITypedDataVm(address(vm)).eip712HashTypedData(json);
        assertEq(fromWalletJson, expected);
        assertEq(TypedData.digest(TypedData.domainSeparator(31337, GATEWAY), structHash), expected);
    }

    function test_HopHashesMatchIndependentWalletJsonAndLinkInOrder() public view {
        assertEq(
            TypedData.domainSeparator(31337, GATEWAY),
            0xc91e8e28f664d786c9b89e5ad050c44018575f4fe2b0f46a38ad069557d3a08c
        );
        T.DelegationHop memory second = _second();
        assertEq(second.prevHopHash, 0x01fa73643e9528cb8ff4633dda94feef2b7d524104a6254c1eb05443cff7e5f9);
        _checkVector(
            "hop-0", second.prevHopHash, 0x964ddcb85670b89efcdbfbec097855a64a28e88b4664362ee87debb0e2277e1b
        );
        _checkVector(
            "hop-1",
            PermitHashing.hashHop(second),
            0x887e2afe515e0a3251d48d5ca830e45da7374aa9c3ef9551139af146b96d4164
        );
    }

    function test_TransferPermitMatchesIndependentWalletJson() public view {
        T.ExecutionPermit memory permit = _permit();
        assertEq(permit.delegationTipHash, 0x82ea622695c92a9e82effee0a99c248a9ea15172518b8e719dd8d6262285e79f);
        assertEq(permit.calldataHash, 0x4f0252d9f17173058fa47078898034b6e7181a85f4d8ad4736b4b7ca5c067667);
        assertEq(
            PermitHashing.hashPermit(permit),
            0x7b8ea448ed3fca4575deee1658e82dff0f1bf6d216b41761311f4e41c70e0834
        );
        _checkVector(
            "transfer",
            PermitHashing.hashPermit(permit),
            0x53a37815b01c71b7a744251f0f3eaf227c0abae88e698d4da942a0fcaa1ef350
        );
    }

    function test_SignatureBytesAreExcludedButSignedFieldsMatter() public pure {
        T.DelegationHop memory hop = _second();
        bytes32 beforeHop = PermitHashing.hashHop(hop);
        hop.signature = hex"123456";
        assertEq(PermitHashing.hashHop(hop), beforeHop);
        hop.transferAuthVersion++;
        assertNotEq(PermitHashing.hashHop(hop), beforeHop);

        T.ExecutionPermit memory permit = _permit();
        bytes32 beforePermit = PermitHashing.hashPermit(permit);
        permit.gatewaySignature = hex"010203";
        assertEq(PermitHashing.hashPermit(permit), beforePermit);
        permit.value++;
        assertNotEq(PermitHashing.hashPermit(permit), beforePermit);
    }

    function test_OneMessageProducesDifferentDigestsAcrossDomains() public {
        bytes32 message = PermitHashing.hashHop(_first());
        bytes32 digest = TypedData.digest(TypedData.domainSeparator(31337, GATEWAY), message);
        bytes32 otherChain = TypedData.digest(TypedData.domainSeparator(31338, GATEWAY), message);
        bytes32 otherGateway = TypedData.digest(TypedData.domainSeparator(31337, address(this)), message);
        assertNotEq(digest, otherChain);
        assertNotEq(digest, otherGateway);

        (address signer, uint256 key) = makeAddrAndKey("sample signer");
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        assertEq(ECDSA.recover(digest, v, r, s), signer);
        assertNotEq(ECDSA.recover(otherChain, v, r, s), signer);
        assertNotEq(ECDSA.recover(otherGateway, v, r, s), signer);
    }
}
