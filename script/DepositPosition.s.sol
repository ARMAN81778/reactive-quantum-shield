// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Script, console2} from "forge-std/Script.sol";

interface INFTPositionManagerTransfer {
    function safeTransferFrom(address from, address to, uint256 tokenId) external;
}

contract DepositPosition is Script {
    address internal constant POSITION_MANAGER = 0xB7F724d6dDDFd008eFf5cc2834edDE5F9eF0d075;

    function run() external {
        require(block.chainid == 1301, "UNEXPECTED_CHAIN");
        uint256 privateKey = vm.envUint("PRIVATE_KEY");
        address vault = vm.envAddress("UNICHAIN_VAULT_ADDRESS");
        uint256 tokenId = vm.envUint("POSITION_TOKEN_ID");
        address holder = vm.addr(privateKey);
        vm.startBroadcast(privateKey);
        INFTPositionManagerTransfer(POSITION_MANAGER).safeTransferFrom(holder, vault, tokenId);
        vm.stopBroadcast();
        console2.log("Deposited position NFT", tokenId);
        console2.log("Into vault", vault);
    }
}
