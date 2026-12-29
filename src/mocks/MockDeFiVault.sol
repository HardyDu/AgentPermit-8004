// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IGatewayBinding, IMockDeFiVault} from "../interfaces/IMockDeFiVault.sol";

/// @notice A closed test ledger. It never receives, approves, or transfers real tokens.
/// @dev Seed the ledger before binding. Once bound, only the gateway can change balances.
contract MockDeFiVault is IMockDeFiVault {
    error OnlyInitializer();
    error AlreadyBound();
    error InvalidGateway();
    error OnlyGateway();
    error InvalidAccount();
    error InvalidAmount();
    error InsufficientBalance(uint256 available, uint256 required);
    error InsufficientOutput(uint256 actual, uint256 minimum);

    event BalanceSeeded(address indexed user, uint256 amount);
    event GatewayBound(address indexed gateway);

    // At 2,000 mock USDC per mock WETH, a 6-decimal input atom buys exactly 500,000,000 wei.
    uint256 public constant OUTPUT_PER_INPUT_UNIT = 1e18 / (2_000 * 1e6);
    address public immutable initializer = msg.sender;
    address public gateway;
    mapping(address => uint256) public balanceOf;
    mapping(address => uint256) public wethBalanceOf;
    uint256 private _totalSeeded;

    modifier beforeBinding() {
        if (msg.sender != initializer) revert OnlyInitializer();
        if (gateway != address(0)) revert AlreadyBound();
        _;
    }

    modifier onlyGateway() {
        if (gateway == address(0) || msg.sender != gateway) revert OnlyGateway();
        _;
    }

    function seedBalance(address user, uint256 amount) external beforeBinding {
        if (user == address(0)) revert InvalidAccount();
        // Bound the entire ledger so every possible conversion fits in a uint256.
        if (amount == 0 || amount > type(uint256).max / OUTPUT_PER_INPUT_UNIT - _totalSeeded) {
            revert InvalidAmount();
        }
        _totalSeeded += amount;
        balanceOf[user] += amount;
        emit BalanceSeeded(user, amount);
    }

    function bindGateway(IGatewayBinding candidate) external beforeBinding {
        if (address(candidate).code.length == 0) revert InvalidGateway();
        if (address(candidate.vault()) != address(this)) revert InvalidGateway();
        gateway = address(candidate);
        emit GatewayBound(address(candidate));
    }

    function swap(address user, uint256 amountIn, uint256 minOut)
        external
        onlyGateway
        returns (uint256 amountOut)
    {
        _debit(user, amountIn);
        amountOut = amountIn * OUTPUT_PER_INPUT_UNIT;
        if (amountOut < minOut) revert InsufficientOutput(amountOut, minOut);
        wethBalanceOf[user] += amountOut;
        emit SwapExecuted(user, amountIn, amountOut);
    }

    function transferOut(address user, address to, uint256 amount) external onlyGateway {
        if (to == address(0)) revert InvalidAccount();
        _debit(user, amount);
        balanceOf[to] += amount;
        emit TransferExecuted(user, to, amount);
    }

    function _debit(address user, uint256 amount) private {
        if (user == address(0)) revert InvalidAccount();
        if (amount == 0) revert InvalidAmount();
        uint256 available = balanceOf[user];
        if (amount > available) revert InsufficientBalance(available, amount);
        balanceOf[user] = available - amount;
    }
}
