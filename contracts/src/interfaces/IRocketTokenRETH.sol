// SPDX-License-Identifier: LicenseRef-VPL WITH AGPL-3.0-only
pragma solidity 0.8.36;

/**
  @custom:benediction DEVS BENEDICAT ET PROTEGAT CONTRACTVM MEVM
  @title IRocketTokenRETH
  @author Tim Clancy <tim-clancy.gwei>
  @custom:terry "Is this too much voodoo for the next ten centuries?"

  An interface to the rETH token. rETH is a non-rebasing, value-accruing token:
  balances are constant and the rETH:Ether exchange rate rises as staking
  rewards accrue. Burning redeems rETH for Ether at the current rate, provided
  the protocol holds enough liquid Ether collateral; the Ether is sent to the
  caller with a 2300-gas `transfer`.

  @custom:date July 23rd, 2026.
*/
interface IRocketTokenRETH {

  /**
    Retrieve the total supply of rETH.

    @return _ The total supply of rETH.
  */
  function totalSupply () external view returns (uint256);

  /**
    Retrieve the rETH balance of a particular account.

    @param _account The account to retrieve the balance of.

    @return _ The rETH balance of `_account`.
  */
  function balanceOf (
    address _account
  ) external view returns (uint256);

  /**
    Retrieve the remaining rETH that a spender may move on behalf of an owner.

    @param _owner The account whose rETH is approved for spending.
    @param _spender The account approved to spend the rETH of `_owner`.

    @return _ The remaining rETH allowance of `_spender` for `_owner`.
  */
  function allowance (
    address _owner,
    address _spender
  ) external view returns (uint256);

  /**
    Approve a spender to move rETH on behalf of the caller.

    @param _spender The account to approve for spending.
    @param _amount The amount of rETH to approve `_spender` to spend.

    @return _ Whether the approval succeeded.
  */
  function approve (
    address _spender,
    uint256 _amount
  ) external returns (bool);

  /**
    Transfer rETH from the caller to a recipient.

    @param _to The recipient of the transfer.
    @param _amount The amount of rETH to transfer.

    @return _ Whether the transfer succeeded.
  */
  function transfer (
    address _to,
    uint256 _amount
  ) external returns (bool);

  /**
    Transfer rETH between accounts using the caller's allowance.

    @param _from The account to transfer rETH from.
    @param _to The recipient of the transfer.
    @param _amount The amount of rETH to transfer.

    @return _ Whether the transfer succeeded.
  */
  function transferFrom (
    address _from,
    address _to,
    uint256 _amount
  ) external returns (bool);

  /**
    Convert an amount of rETH into its current Ether value.

    @param _rethAmount The amount of rETH to value.

    @return _ The Ether value of `_rethAmount`.
  */
  function getEthValue (
    uint256 _rethAmount
  ) external view returns (uint256);

  /**
    Convert an amount of Ether into its current rETH value.

    @param _etherAmount The amount of Ether to value.

    @return _ The rETH value of `_etherAmount`.
  */
  function getRethValue (
    uint256 _etherAmount
  ) external view returns (uint256);

  /**
    Retrieve the current Ether value of one full rETH.

    @return _ The Ether value of one full rETH.
  */
  function getExchangeRate () external view returns (uint256);

  /**
    Retrieve the amount of liquid Ether collateral available for burns.

    @return _ The amount of liquid Ether collateral available.
  */
  function getTotalCollateral () external view returns (uint256);

  /**
    Burn an amount of the caller's rETH, redeeming it for Ether at the current
    exchange rate.

    @param _rethAmount The amount of rETH to burn.
  */
  function burn (
    uint256 _rethAmount
  ) external;
}

