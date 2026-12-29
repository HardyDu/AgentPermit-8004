// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IGatewayBinding, IMockDeFiVault} from "../src/interfaces/IMockDeFiVault.sol";
import {MockDeFiVault} from "../src/mocks/MockDeFiVault.sol";

/// @dev This fixture plays the bound caller for isolated ledger tests only.
contract MockDeFiVaultTest is Test, IGatewayBinding {
    MockDeFiVault private ledger;
    address private alice = makeAddr("alice");
    address private bob = makeAddr("bob");

    function setUp() public {
        ledger = new MockDeFiVault();
        ledger.seedBalance(alice, 500e6);
    }

    function vault() external view returns (IMockDeFiVault) {
        return ledger;
    }

    function test_OnlyInitializerCanSeedAndBindOnce() public {
        vm.startPrank(bob);
        vm.expectRevert(MockDeFiVault.OnlyInitializer.selector);
        ledger.seedBalance(bob, 1);
        vm.expectRevert(MockDeFiVault.OnlyInitializer.selector);
        ledger.bindGateway(this);
        vm.stopPrank();

        vm.expectEmit(address(ledger));
        emit MockDeFiVault.GatewayBound(address(this));
        ledger.bindGateway(this);
        assertEq(ledger.gateway(), address(this));
        vm.expectRevert(MockDeFiVault.AlreadyBound.selector);
        ledger.bindGateway(this);
        vm.expectRevert(MockDeFiVault.AlreadyBound.selector);
        ledger.seedBalance(bob, 1);
        assertEq(ledger.balanceOf(bob), 0);
    }

    function test_GatewayMustBeAContractPointingBackToThisLedger() public {
        MockDeFiVault other = new MockDeFiVault();
        vm.expectRevert(MockDeFiVault.InvalidGateway.selector);
        ledger.bindGateway(IGatewayBinding(bob));
        vm.expectRevert(MockDeFiVault.InvalidGateway.selector);
        other.bindGateway(this);
        assertEq(other.gateway(), address(0));
        assertEq(ledger.gateway(), address(0));
    }

    function test_OperationsRequireTheBoundGateway() public {
        vm.expectRevert(MockDeFiVault.OnlyGateway.selector);
        ledger.transferOut(alice, bob, 40e6);
        vm.expectRevert(MockDeFiVault.OnlyGateway.selector);
        ledger.swap(alice, 40e6, 0);
        ledger.bindGateway(this);
        vm.startPrank(alice);
        vm.expectRevert(MockDeFiVault.OnlyGateway.selector);
        ledger.transferOut(alice, bob, 40e6);
        vm.expectRevert(MockDeFiVault.OnlyGateway.selector);
        ledger.swap(alice, 40e6, 0);
        vm.stopPrank();
        assertEq(ledger.balanceOf(alice), 500e6);
        assertEq(ledger.balanceOf(bob), 0);
        assertEq(ledger.wethBalanceOf(alice), 0);
    }

    function test_ExactRateIncludesOneInputAtom() public {
        ledger.bindGateway(this);
        assertEq(ledger.swap(alice, 1, 500_000_000), 500_000_000);
        assertEq(ledger.swap(alice, 40e6, 0.02 ether), 0.02 ether);
        assertEq(ledger.wethBalanceOf(alice), 0.02 ether + 500_000_000);
        assertEq(ledger.balanceOf(alice), 460e6 - 1);
    }

    function test_TransferConservesInputAndChecksBalance() public {
        ledger.bindGateway(this);
        ledger.transferOut(alice, bob, 500e6);
        assertEq(ledger.balanceOf(alice), 0);
        assertEq(ledger.balanceOf(bob), 500e6);
        vm.expectRevert(abi.encodeWithSelector(MockDeFiVault.InsufficientBalance.selector, 0, 1));
        ledger.transferOut(alice, bob, 1);
        assertEq(ledger.balanceOf(bob), 500e6);
    }

    function test_SeedingIsBoundedByTheMaximumPossibleConversion() public {
        MockDeFiVault fresh = new MockDeFiVault();
        uint256 maximum = type(uint256).max / 500_000_000;
        fresh.seedBalance(alice, maximum);
        vm.expectRevert(MockDeFiVault.InvalidAmount.selector);
        fresh.seedBalance(bob, 1);
        assertEq(fresh.balanceOf(alice), maximum);
    }
}
