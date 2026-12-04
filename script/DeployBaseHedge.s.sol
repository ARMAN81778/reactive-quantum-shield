// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Script, console2} from "forge-std/Script.sol";
import {BaseDeltaHedgeVault, UniswapV3SpotHedgeAdapter} from "../src/advanced/BaseDeltaHedgeVault.sol";

interface IBaseFactoryLookup {
    function getPool(address tokenA, address tokenB, uint24 fee) external view returns (address);
}

interface IBasePoolCheck {
    function token0() external view returns (address);
    function token1() external view returns (address);
    function fee() external view returns (uint24);
    function liquidity() external view returns (uint128);
    function slot0() external view returns (uint160,int24,uint16,uint16,uint16,uint8,bool);
}

contract DeployBaseHedge is Script {
    address internal constant CALLBACK_PROXY = 0x476F44b11F5C942c58f4c8E3d0300E5710743585;
    address internal constant SWAP_ROUTER_02 = 0x94cC0AaC535CCDB3C01d6787D6413C739ae12bc4;
    address internal constant WETH9 = 0x4200000000000000000000000000000000000006;
    address internal constant USDC = 0x036CbD53842c5426634e7929541eC2318f3dCF7e;
    address internal constant FACTORY = 0x4752ba5DBc23f44D87826276BF6Fd6b1C372aD24;

    function run() external returns (address adapter, address hedgeVault) {
        require(block.chainid == 84532, "UNEXPECTED_CHAIN");
        uint256 privateKey = vm.envUint("PRIVATE_KEY");
        address reactive = vm.envAddress("REACTIVE_ADDRESS");
        address quoteToken = vm.envOr("BASE_USDC_ADDRESS", USDC);
        uint24 poolFee = uint24(vm.envOr("BASE_POOL_FEE", uint256(3000)));
        require(poolFee == 3000, "FEE_MUST_BE_3000");
        uint256 vaultFund = vm.envOr("BASE_HEDGE_VAULT_FUND_WEI", uint256(0));

        address pool = IBaseFactoryLookup(FACTORY).getPool(WETH9, quoteToken, poolFee);
        require(pool != address(0), "BASE_WETH_USDC_3000_POOL_NOT_CREATED");
        IBasePoolCheck p = IBasePoolCheck(pool);
        require(p.fee() == poolFee, "POOL_FEE_MISMATCH");
        require((p.token0() == WETH9 && p.token1() == quoteToken) || (p.token0() == quoteToken && p.token1() == WETH9), "POOL_TOKEN_MISMATCH");
        (uint160 sqrtPriceX96,,,,,,) = p.slot0();
        require(sqrtPriceX96 != 0, "POOL_NOT_INITIALIZED");
        require(p.liquidity() != 0, "POOL_NO_ACTIVE_LIQUIDITY");

        vm.startBroadcast(privateKey);
        UniswapV3SpotHedgeAdapter deployedAdapter = new UniswapV3SpotHedgeAdapter(SWAP_ROUTER_02, WETH9, quoteToken, poolFee);
        adapter = address(deployedAdapter);
        BaseDeltaHedgeVault deployedVault = new BaseDeltaHedgeVault{value: vaultFund}(CALLBACK_PROXY, reactive, adapter, 100);
        hedgeVault = address(deployedVault);
        deployedAdapter.setController(hedgeVault);
        vm.stopBroadcast();

        console2.log("Base adapter", adapter);
        console2.log("Base hedge vault", hedgeVault);
        console2.log("Base WETH/USDC pool", pool);
        console2.log("Fee tier", uint256(poolFee));
        console2.log("Hedge vault funding (wei)", vaultFund);
    }
}
