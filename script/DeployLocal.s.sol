// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {IReferenceIdentity, ReferenceIdentityFixture} from "../test/helpers/ReferenceIdentityFixture.sol";
import {AgentDelegationRegistry} from "../src/AgentDelegationRegistry.sol";
import {ExecutionPermitGateway} from "../src/ExecutionPermitGateway.sol";
import {MockDeFiVault} from "../src/mocks/MockDeFiVault.sol";

/// @notice Local Anvil demonstration only. Test identities are publicly reproducible and must never hold real assets.
contract DeployLocal is Script, ReferenceIdentityFixture {
    function role(string memory label) internal pure returns (address) {
        return vm.addr(uint256(keccak256(abi.encodePacked("AgentPermit/local/v1/", label))));
    }

    function run() external returns (ExecutionPermitGateway gateway) {
        require(block.chainid == 31337, "Use an isolated Anvil instance");
        address deployer = msg.sender;
        vm.startBroadcast(deployer);
        IReferenceIdentity identity = _deployReferenceIdentity();
        string[4] memory names = ["planner", "executor", "strategist", "risk"];
        for (uint256 i; i < names.length; ++i) {
            uint256 id = identity.register(string.concat("ipfs://local-demo/", names[i]));
            require(id == i, "Unexpected identity ID");
            identity.transferFrom(deployer, role(names[i]), id);
            require(identity.ownerOf(id) == role(names[i]), "Wrong controller");
        }
        AgentDelegationRegistry registry = new AgentDelegationRegistry(deployer, role("guardian"), identity);
        registry.setReviewer(role("reviewerA"), true);
        registry.setReviewer(role("reviewerB"), true);
        MockDeFiVault vault = new MockDeFiVault();
        vault.seedBalance(role("alice"), 500e6);
        gateway = new ExecutionPermitGateway(registry, vault, role("authorizer"));
        vault.bindGateway(gateway);
        require(
            vault.gateway() == address(gateway) && address(gateway.vault()) == address(vault),
            "Binding mismatch"
        );
        require(vault.balanceOf(role("alice")) == 500e6, "Bad seed");
        vm.stopBroadcast();
    }
}
