// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Script, console2} from "forge-std/Script.sol";
import {QuantumShieldReactive} from "../src/QuantumShield.sol";

contract DeployReactive is Script {
    function run() external returns (address reactive) {
        require(block.chainid == 5318007, "UNEXPECTED_CHAIN");
        uint256 privateKey = vm.envUint("PRIVATE_KEY");
        address pool = vm.envAddress("UNICHAIN_POOL_ADDRESS");
        address basePool = vm.envAddress("BASE_POOL_ADDRESS");
        uint256 deploymentFund = vm.envOr("REACTIVE_FUND_WEI", uint256(0));
        vm.startBroadcast(privateKey);
        reactive = address(new QuantumShieldReactive{value: deploymentFund}(pool, basePool, address(0), 500, 1_500, 1_000, 8, 3, 100));
        vm.stopBroadcast();
        console2.log("Reactive", reactive);
        console2.log("Reactive funding (wei)", deploymentFund);
    }
}
