// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.24;

/// @notice Minimal interface to Rocket Pool's eternal storage contract.
/// @dev RocketStorage is the only stable address in the Rocket Pool protocol;
///      all other contract addresses must be looked up through it, since Rocket
///      Pool upgrades its contracts by re-pointing these entries.
interface IRocketStorage {
    function getAddress(bytes32 key) external view returns (address);
}
