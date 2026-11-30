// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {SignalOracle} from "../src/SignalOracle.sol";
import {DataTreasury} from "../src/DataTreasury.sol";

/// @notice Deploys the Data Hedge on-chain stack: the SignalOracle (alt-data engine) and the
///         DataTreasury (fee flywheel). Governance defaults to the broadcasting account; the
///         signal TTL defaults to 1 hour. Override via env: SIGNAL_TTL.
///
/// Usage:
///   forge script script/Deploy.s.sol --rpc-url elysium --broadcast --private-key $PRIVATE_KEY
contract DeployScript is Script {
    function run() external returns (SignalOracle oracle, DataTreasury treasury) {
        address gov = msg.sender;
        uint64 ttl = uint64(vm.envOr("SIGNAL_TTL", uint256(1 hours)));

        vm.startBroadcast();
        oracle = new SignalOracle(gov, ttl);
        treasury = new DataTreasury(gov);
        vm.stopBroadcast();

        console2.log("SignalOracle:", address(oracle));
        console2.log("DataTreasury:", address(treasury));
        console2.log("Governance:", gov);
        console2.log("Signal TTL (s):", ttl);
    }
}
