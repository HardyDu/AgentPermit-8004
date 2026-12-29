// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {AgentDelegationRegistry} from "../src/AgentDelegationRegistry.sol";
import {ExecutionPermitGateway} from "../src/ExecutionPermitGateway.sol";
import {IERC8004IdentityRegistry} from "../src/interfaces/IERC8004IdentityRegistry.sol";
import {IMockDeFiVault} from "../src/interfaces/IMockDeFiVault.sol";
import {PermitHashing} from "../src/libraries/PermitHashing.sol";
import {PermitTypes as T} from "../src/libraries/PermitTypes.sol";
import {MockDeFiVault} from "../src/mocks/MockDeFiVault.sol";
import {MockIdentityRegistry} from "../src/mocks/MockIdentityRegistry.sol";
import {TypedData} from "./helpers/TypedData.sol";

/// @dev Each test receives a new ledger and identities. No Anvil snapshot or external signer is required.
abstract contract BaseTest is Test {
    uint64 internal constant START = 2_000_000_000;
    uint256 internal constant SEED = 500e6;
    uint256 internal constant FLOOR = 0.01 ether;
    uint8 internal constant SWAP = T.CAP_SWAP;
    uint8 internal constant TRANSFER = T.CAP_TRANSFER;

    address internal admin = makeAddr("admin");
    address internal guardian = makeAddr("guardian");
    address internal reviewerA = makeAddr("reviewerA");
    address internal reviewerB = makeAddr("reviewerB");
    address internal outsider = makeAddr("outsider");
    address internal alice;
    address internal bob;
    address internal planner;
    address internal strategist;
    address internal riskAgent;
    address internal executor;
    address internal signer;

    mapping(address => uint256) internal agentId;
    mapping(address => uint256) private _testKeys;
    IERC8004IdentityRegistry internal identity;
    AgentDelegationRegistry internal registry;
    MockDeFiVault internal vault;
    ExecutionPermitGateway internal gateway;

    function setUp() public virtual {
        vm.warp(START);
        alice = _actor("alice");
        bob = _actor("bob");
        signer = _actor("gatewaySigner");
        identity = _deployIdentity();
        planner = _agent("planner");
        executor = _agent("executor");
        strategist = _agent("strategist");
        riskAgent = _agent("riskAgent");

        registry = new AgentDelegationRegistry(admin, guardian, identity);
        vm.startPrank(admin);
        registry.setReviewer(reviewerA, true);
        registry.setReviewer(reviewerB, true);
        vm.stopPrank();

        vault = new MockDeFiVault();
        vault.seedBalance(alice, SEED);
        gateway = new ExecutionPermitGateway(registry, vault, signer);
        vault.bindGateway(gateway);
        vm.label(address(identity), "IdentityRegistry");
        vm.label(address(registry), "Registry");
        vm.label(address(vault), "Vault");
        vm.label(address(gateway), "Gateway");
    }

    function _deployIdentity() internal virtual returns (IERC8004IdentityRegistry) {
        return IERC8004IdentityRegistry(address(new MockIdentityRegistry()));
    }

    function _actor(string memory name) private returns (address actor) {
        uint256 key;
        (actor, key) = makeAddrAndKey(name);
        _testKeys[actor] = key;
    }

    function _agent(string memory name) private returns (address actor) {
        actor = _actor(name);
        vm.prank(actor);
        agentId[actor] = identity.register(string.concat("ipfs://", name));
    }

    function domain() internal view returns (bytes32) {
        return TypedData.domainSeparator(block.chainid, address(gateway));
    }

    function _sign(address account, bytes32 structHash) private view returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(_testKeys[account], TypedData.digest(domain(), structHash));
        return abi.encodePacked(r, s, v);
    }

    function signHop(T.DelegationHop memory hop) internal view returns (bytes memory) {
        return _sign(hop.delegator, PermitHashing.hashHop(hop));
    }

    function signPermit(T.ExecutionPermit memory permit) internal view returns (bytes memory) {
        return _sign(signer, PermitHashing.hashPermit(permit));
    }

    /// @dev A one-hop path goes directly to Executor. Longer paths insert distinct intermediaries.
    function buildChain(address owner, uint256 length) internal view returns (T.DelegationHop[] memory hops) {
        require(length > 0 && length <= T.MAX_HOPS, "invalid fixture length");
        address[3] memory middle = [planner, strategist, riskAgent];
        hops = new T.DelegationHop[](length);
        for (uint8 i; i < length; ++i) {
            T.DelegationHop memory hop = hops[i];
            hop.hopIndex = i;
            hop.delegator = i == 0 ? owner : hops[i - 1].delegatee;
            hop.delegatee = i + 1 == length ? executor : middle[i];
            hop.agentId = agentId[hop.delegatee];
            hop.allowedCapsMask = T.SUPPORTED_CAPS_MASK;
            hop.maxValuePerCall = i == 0 ? 100e6 : 60e6;
            hop.allowedTarget = address(vault);
            hop.allowedRecipient = bob;
            hop.minOutFloor = FLOOR;
            hop.swapAuthVersion = registry.getCapabilityAuthVersion(owner, hop.agentId, SWAP);
            hop.transferAuthVersion = registry.getCapabilityAuthVersion(owner, hop.agentId, TRANSFER);
            hop.deadline = START + (i == 0 ? 30 minutes : 10 minutes);
        }
        signChain(hops);
    }

    function signChain(T.DelegationHop[] memory hops) internal view {
        bytes32 previous;
        for (uint256 i; i < hops.length; ++i) {
            hops[i].prevHopHash = previous;
            hops[i].signature = signHop(hops[i]);
            previous = PermitHashing.hashHop(hops[i]);
        }
    }

    function issue(T.DelegationHop[] memory hops, uint8 cap, uint256 value, uint256 nonce, bytes memory data)
        internal
        view
        returns (T.ExecutionPermit memory permit)
    {
        T.DelegationHop memory last = hops[hops.length - 1];
        permit.delegationTipHash = PermitHashing.hashHop(last);
        permit.owner = hops[0].delegator;
        permit.executor = last.delegatee;
        permit.agentId = last.agentId;
        permit.capabilityId = cap;
        permit.target = last.allowedTarget;
        permit.calldataHash = keccak256(data);
        permit.value = value;
        permit.authVersion = registry.getCapabilityAuthVersion(permit.owner, last.agentId, cap);
        permit.policyVersion = registry.getPolicyVersion(permit.target);
        permit.nonce = nonce;
        permit.deadline = START + 5 minutes;
        permit.gatewaySignature = signPermit(permit);
    }

    function transferData(uint256 amount) internal view returns (bytes memory) {
        return abi.encodeCall(IMockDeFiVault.transferOut, (alice, bob, amount));
    }

    function swapData(uint256 amount, uint256 minOut) internal view returns (bytes memory) {
        return abi.encodeCall(IMockDeFiVault.swap, (alice, amount, minOut));
    }

    function execute(T.DelegationHop[] memory hops, T.ExecutionPermit memory permit, bytes memory data)
        internal
        returns (bytes memory)
    {
        vm.prank(executor);
        return gateway.executeWithPermit(hops, permit, data);
    }
}
