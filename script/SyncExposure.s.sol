// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Script, console2} from "forge-std/Script.sol";

interface IExposureSync {
    function syncExposure() external;
}

contract SyncExposure is Script {
    function run() external {
        require(block.chainid == 1301, "UNEXPECTED_CHAIN");
        uint256 privateKey = vm.envUint("PRIVATE_KEY");
        address vault = vm.envAddress("UNICHAIN_VAULT_ADDRESS");
        vm.startBroadcast(privateKey);
        IExposureSync(vault).syncExposure();
        vm.stopBroadcast();
        console2.log("Exposure sync requested for vault", vault);
    }
}
