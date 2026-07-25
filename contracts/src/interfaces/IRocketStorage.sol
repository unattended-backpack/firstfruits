// SPDX-License-Identifier: LicenseRef-VPL WITH AGPL-3.0-only
pragma solidity 0.8.36;

/**
  @custom:benediction DEVS BENEDICAT ET PROTEGAT CONTRACTVM MEVM
  @title IRocketStorage
  @author Tim Clancy <tim-clancy.gwei>
  @custom:terry "Is this too much voodoo for the next ten centuries?"

  A minimal interface to Rocket Pool's eternal storage contract. RocketStorage
  is the only stable address in the Rocket Pool protocol; all other contract
  addresses must be looked up through it, since Rocket Pool upgrades its
  contracts by re-pointing these entries.

  @custom:date July 23rd, 2026.
*/
interface IRocketStorage {

  /**
    Retrieve the address stored under a particular key.

    @param _key The key to look up, e.g.
      keccak256("contract.addressrocketDepositPool").

    @return _ The address stored under `_key`.
  */
  function getAddress (
    bytes32 _key
  ) external view returns (address);

  /**
    Retrieve the uint256 stored under a particular key.

    @param _key The key to look up, e.g.
      keccak256("network.balance.total").

    @return _ The value stored under `_key`.
  */
  function getUint (
    bytes32 _key
  ) external view returns (uint256);

  /**
    Store a uint256 under a particular key. The real RocketStorage restricts
    this to registered Rocket Pool network contracts.

    @param _key The key to store `_value` under.
    @param _value The value to store.
  */
  function setUint (
    bytes32 _key,
    uint256 _value
  ) external;
}

