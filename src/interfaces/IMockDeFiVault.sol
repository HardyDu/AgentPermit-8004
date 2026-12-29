// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice The only two ledger operations supported by the execution gateway.
interface IMockDeFiVault {
    event SwapExecuted(address indexed user, uint256 amountIn, uint256 amountOut);
    event TransferExecuted(address indexed user, address indexed to, uint256 amount);

    function gateway() external view returns (address);
    function swap(address user, uint256 amountIn, uint256 minOut) external returns (uint256 amountOut);
    function transferOut(address user, address to, uint256 amount) external;
}

/// @notice Used during one-time binding to confirm that the gateway points back to this vault.
interface IGatewayBinding {
    function vault() external view returns (IMockDeFiVault);
}
