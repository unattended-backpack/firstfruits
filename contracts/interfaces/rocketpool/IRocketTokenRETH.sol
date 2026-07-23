// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @notice Interface to the rETH token.
/// @dev rETH is a non-rebasing, value-accruing token: balances are constant
///      and the rETH:ETH exchange rate rises as staking rewards accrue.
///      `burn()` redeems rETH for ETH at the current rate, provided the
///      protocol holds enough liquid ETH collateral; it sends the ETH to the
///      caller with a 2300-gas `transfer`.
interface IRocketTokenRETH is IERC20 {
    function getEthValue(uint256 rethAmount) external view returns (uint256);
    function getRethValue(uint256 ethAmount) external view returns (uint256);
    function getExchangeRate() external view returns (uint256);
    function getTotalCollateral() external view returns (uint256);
    function burn(uint256 rethAmount) external;
}
