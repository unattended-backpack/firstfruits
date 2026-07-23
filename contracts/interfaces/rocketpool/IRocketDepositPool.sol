// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.24;

/// @notice Minimal interface to Rocket Pool's deposit pool.
/// @dev `deposit()` mints rETH to the caller at the current exchange rate,
///      less the protocol deposit fee. It reverts when deposits are disabled,
///      below the minimum deposit, or above the pool's remaining capacity.
interface IRocketDepositPool {
    function deposit() external payable;
    function getBalance() external view returns (uint256);
    function getMaximumDepositAmount() external view returns (uint256);
}
