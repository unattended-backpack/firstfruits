// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {FirstFruits} from "../contracts/FirstFruits.sol";

/// @notice Deploys FirstFruits.
/// @dev Environment:
///        ROCKET_STORAGE — RocketStorage address for the target chain.
///                         Mainnet: 0x1d8f8f00cfa6758d7bE78336684788Fb0ee0Fa46
///        OWNER          — initial owner (defaults to the broadcaster).
///
///      forge script script/Deploy.s.sol --rpc-url $RPC_URL --broadcast
contract Deploy is Script {
    function run() external returns (FirstFruits ff) {
        address rocketStorage = vm.envAddress("ROCKET_STORAGE");
        address initialOwner = vm.envOr("OWNER", msg.sender);

        vm.startBroadcast();
        ff = new FirstFruits(rocketStorage, initialOwner);
        vm.stopBroadcast();
    }
}
