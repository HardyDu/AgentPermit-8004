// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {CommonBase} from "forge-std/Base.sol";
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

/// @dev The interoperability tests and local deployment use the same pinned upstream proxy.
abstract contract ReferenceIdentityFixture is CommonBase {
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
        require(keccak256(bytes(identity.getVersion())) == keccak256("2.0.0"), "Wrong registry version");
    }

    function _deploy(bytes memory creationCode) private returns (address deployed) {
        assembly ("memory-safe") {
            deployed := create(0, add(creationCode, 0x20), mload(creationCode))
        }
        require(deployed.code.length > 0, "Failed to deploy the upstream contract");
    }
}
