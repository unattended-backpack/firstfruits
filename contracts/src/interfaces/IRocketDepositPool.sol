// SPDX-License-Identifier: LicenseRef-VPL WITH AGPL-3.0-only
pragma solidity 0.8.36;

/**
  @custom:benediction DEVS BENEDICAT ET PROTEGAT CONTRACTVM MEVM
  @title IRocketDepositPool
  @author Tim Clancy <tim-clancy.gwei>
  @custom:terry "Is this too much voodoo for the next ten centuries?"

  A minimal interface to Rocket Pool's deposit pool. Depositing mints rETH to
  the caller at the current exchange rate, less the protocol deposit fee.
  Deposits revert when they are disabled, below the minimum deposit, or above
  the pool's remaining capacity.

  @custom:date July 23rd, 2026.
*/
interface IRocketDepositPool {

  /**
    Deposit the Ether sent with this call, minting rETH to the caller at the
    current exchange rate, less the protocol deposit fee.
  */
  function deposit () external payable;

  /**
    Retrieve the current Ether balance of the deposit pool.

    @return _ The current Ether balance of the deposit pool.
  */
  function getBalance () external view returns (uint256);

  /**
    Retrieve the maximum additional Ether deposit the pool will accept.

    @return _ The maximum additional Ether deposit the pool will accept.
  */
  function getMaximumDepositAmount () external view returns (uint256);
}

