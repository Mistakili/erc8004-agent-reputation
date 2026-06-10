// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script, console2} from "forge-std/Script.sol";
import {ReputationRegistry} from "../src/ReputationRegistry.sol";

/// @notice Deploys ReputationRegistry and initializes it pointing at the
///         already-deployed IdentityRegistry.
contract DeployReputationRegistry is Script {
    function run() external {
        uint256 deployerKey = vm.envUint("DEPLOYER_PRIVATE_KEY");
        address identityRegistry = vm.envAddress("IDENTITY_REGISTRY_ADDRESS");

        vm.startBroadcast(deployerKey);

        ReputationRegistry repo = new ReputationRegistry();
        console2.log("ReputationRegistry deployed at:", address(repo));

        repo.initialize(identityRegistry);
        console2.log("Initialized with IdentityRegistry:", identityRegistry);

        vm.stopBroadcast();
    }
}
