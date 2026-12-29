// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC8004IdentityRegistry} from "../../src/interfaces/IERC8004IdentityRegistry.sol";

interface IReferenceBootstrap {
    function initialize(address identityRegistry) external;
    function upgradeToAndCall(address implementation, bytes calldata data) external payable;
}

interface IReferenceIdentity is IERC8004IdentityRegistry {
    function initialize() external;
    function getVersion() external pure returns (string memory);
    function getAgentWallet(uint256 agentId) external view returns (address);
    function tokenURI(uint256 agentId) external view returns (string memory);
    function approve(address operator, uint256 agentId) external;
    function isAuthorizedOrOwner(address operator, uint256 agentId) external view returns (bool);
}

/// @dev Shared by the M1 ownership tests and the M2 end-to-end gateway test.
abstract contract ReferenceIdentityFixture is Test {
    function _deployReferenceIdentity() internal returns (IReferenceIdentity identity) {
        string memory fixture = vm.readFile("test/fixtures/identity/creation.json");
        address bootstrap = _deploy(vm.parseJsonBytes(fixture, ".HardhatMinimalUUPS"));
        bytes memory init = abi.encodeCall(IReferenceBootstrap.initialize, (address(0)));
        address proxy =
            _deploy(bytes.concat(vm.parseJsonBytes(fixture, ".ERC1967Proxy"), abi.encode(bootstrap, init)));
        address implementation = _deploy(vm.parseJsonBytes(fixture, ".IdentityRegistryUpgradeable"));
        IReferenceBootstrap(proxy)
            .upgradeToAndCall(implementation, abi.encodeCall(IReferenceIdentity.initialize, ()));
        identity = IReferenceIdentity(proxy);
        assertEq(identity.getVersion(), "2.0.0");
    }

    function _deploy(bytes memory creationCode) private returns (address deployed) {
        assembly ("memory-safe") {
            deployed := create(0, add(creationCode, 0x20), mload(creationCode))
        }
        assertGt(deployed.code.length, 0, "Failed to deploy the upstream contract");
    }
}
