// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Script, console2} from "forge-std/Script.sol";

interface IUniswapV3FactoryLookup {
    function getPool(address tokenA, address tokenB, uint24 fee) external view returns (address pool);
}

interface IUniswapV3PoolLookup {
    function token0() external view returns (address);
    function token1() external view returns (address);
    function fee() external view returns (uint24);
    function liquidity() external view returns (uint128);
    function tickSpacing() external view returns (int24);
    function slot0() external view returns (uint160,int24,uint16,uint16,uint16,uint8,bool);
}

contract ResolvePool is Script {
    address internal constant UNICHAIN_FACTORY = 0x1F98431c8aD98523631AE4a59f267346ea31F984;
    address internal constant BASE_FACTORY = 0x4752ba5DBc23f44D87826276BF6Fd6b1C372aD24;
    address internal constant WETH9 = 0x4200000000000000000000000000000000000006;
    address internal constant UNICHAIN_USDC = 0x31d0220469e10c4E71834a79b1f276d740d3768F;
    address internal constant BASE_USDC = 0x036CbD53842c5426634e7929541eC2318f3dCF7e;

    function run() external view returns (address pool) {
        require(block.chainid == 1301 || block.chainid == 84532, "UNSUPPORTED_CHAIN");
        address factory = block.chainid == 1301 ? UNICHAIN_FACTORY : BASE_FACTORY;
        address usdc = block.chainid == 1301 ? UNICHAIN_USDC : BASE_USDC;
        pool = IUniswapV3FactoryLookup(factory).getPool(WETH9, usdc, 3000);
        require(pool != address(0), "WETH_USDC_3000_POOL_NOT_CREATED");
        IUniswapV3PoolLookup p = IUniswapV3PoolLookup(pool);
        require(p.fee() == 3000, "POOL_FEE_MISMATCH");
        (uint160 sqrtPriceX96, int24 tick,,,,,) = p.slot0();
        require(sqrtPriceX96 != 0, "POOL_NOT_INITIALIZED");
        require(p.liquidity() != 0, "POOL_NO_ACTIVE_LIQUIDITY");

        console2.log("Chain ID", block.chainid);
        console2.log("WETH/USDC 3000 pool", pool);
        console2.log("token0", p.token0());
        console2.log("token1", p.token1());
        console2.log("tickSpacing", p.tickSpacing());
        console2.log("currentTick", int256(tick));
    }
}
