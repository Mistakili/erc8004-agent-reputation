// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script, console2} from "forge-std/Script.sol";
import {IdentityRegistry} from "../src/IdentityRegistry.sol";

/// @notice Deploys IdentityRegistry and registers the first agent (agentId #1).
///         Reads the deployer key from DEPLOYER_PRIVATE_KEY and the agent's
///         tokenURI from EDGE_AGENT_URI (a hosted registration JSON).
contract DeployIdentityRegistry is Script {
    function run() external {
        uint256 deployerKey = vm.envUint("DEPLOYER_PRIVATE_KEY");
        string memory agentURI = vm.envOr(
            "EDGE_AGENT_URI",
            string("https://soliris.pro/api/arena/agents/edge-nba-001")
        );

        vm.startBroadcast(deployerKey);

        IdentityRegistry registry = new IdentityRegistry();
        console2.log("IdentityRegistry deployed at:", address(registry));

        uint256 agentId = registry.register(agentURI);
        console2.log("Agent registered as agentId:", agentId);
        console2.log("  tokenURI:", agentURI);
        console2.log("  owner:", registry.ownerOf(agentId));

        vm.stopBroadcast();
    }
}
