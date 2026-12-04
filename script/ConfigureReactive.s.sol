// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Script, console2} from "forge-std/Script.sol";
import {QuantumShieldReactive} from "../src/QuantumShield.sol";

contract ConfigureReactive is Script {
    function run() external {
        require(block.chainid == 5318007, "UNEXPECTED_CHAIN");
        uint256 privateKey = vm.envUint("PRIVATE_KEY");
        address reactiveAddress = vm.envAddress("REACTIVE_ADDRESS");
        address vault = vm.envAddress("UNICHAIN_VAULT_ADDRESS");
        address hedgeVault = vm.envAddress("BASE_HEDGE_VAULT_ADDRESS");
        vm.startBroadcast(privateKey);
        QuantumShieldReactive reactive = QuantumShieldReactive(payable(reactiveAddress));
        reactive.setVault(vault);
        reactive.setHedgeVault(hedgeVault);
        vm.stopBroadcast();
        console2.log("Configured reactive", reactiveAddress);
        console2.log("Unichain vault", vault);
        console2.log("Base hedge vault", hedgeVault);
    }
}
