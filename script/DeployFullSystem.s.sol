// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Script} from "forge-std/Script.sol";
import {console2} from "forge-std/console2.sol";
import {QuantumShieldReactive, UnichainLiquidityVault, ConcentratedPoolMock} from "../src/QuantumShield.sol";
import {BaseDeltaHedgeVault, MockHedgeAdapter} from "../src/advanced/BaseDeltaHedgeVault.sol";

contract DeployFullSystem is Script {
    address internal constant UNICHAIN_SEPOLIA_CALLBACK_PROXY = 0x775c9B990ADe401060B78D0e98684eEf8d2466C1;
    address internal constant BASE_SEPOLIA_CALLBACK_PROXY = 0x476F44b11F5C942c58f4c8E3d0300E5710743585;

    function run() external returns (address pool, address reactive, address vault) {
        uint256 privateKey = vm.envUint("PRIVATE_KEY");
        address callbackProxy = vm.envOr("CALLBACK_PROXY", UNICHAIN_SEPOLIA_CALLBACK_PROXY);
        address baseCallbackProxy = vm.envOr("BASE_CALLBACK_PROXY", BASE_SEPOLIA_CALLBACK_PROXY);
        address configuredPool = vm.envOr("POOL_ADDRESS", address(0));
        address configuredBasePool = vm.envOr("BASE_POOL_ADDRESS", configuredPool);

        vm.startBroadcast(privateKey);
        if (configuredPool == address(0)) {
            ConcentratedPoolMock deployedPool = new ConcentratedPoolMock(79228162514264337593543950336, 1_000_000, 0);
            pool = address(deployedPool);
        } else {
            pool = configuredPool;
        }
        if (configuredBasePool == address(0)) configuredBasePool = pool;

        QuantumShieldReactive deployedReactive = new QuantumShieldReactive(pool, configuredBasePool, address(0), 500, 1_500, 1_000, 8, 3, 100);
        reactive = address(deployedReactive);
        UnichainLiquidityVault deployedVault = new UnichainLiquidityVault(callbackProxy, reactive, -600, 600);
        vault = address(deployedVault);
        deployedReactive.setVault(vault);
        MockHedgeAdapter adapter = new MockHedgeAdapter();
        BaseDeltaHedgeVault hedgeVault = new BaseDeltaHedgeVault(baseCallbackProxy, reactive, address(adapter), 100);
        adapter.setController(address(hedgeVault));
        deployedReactive.setHedgeVault(address(hedgeVault));
        vm.stopBroadcast();

        console2.log("Pool", pool);
        console2.log("Reactive", reactive);
        console2.log("Vault", vault);
        console2.log("HedgeAdapter", address(adapter));
        console2.log("HedgeVault", address(hedgeVault));
    }
}
