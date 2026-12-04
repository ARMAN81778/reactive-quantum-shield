// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Script, console2} from "forge-std/Script.sol";
import {RealUnichainLiquidityVault} from "../src/advanced/RealUnichainLiquidityVault.sol";

interface IUnichainFactoryCheck {
    function getPool(address tokenA, address tokenB, uint24 fee) external view returns (address);
}

interface IUnichainPoolCheck {
    function token0() external view returns (address);
    function token1() external view returns (address);
    function fee() external view returns (uint24);
    function liquidity() external view returns (uint128);
    function slot0() external view returns (uint160,int24,uint16,uint16,uint16,uint8,bool);
}

contract DeployUnichainVault is Script {
    address internal constant CALLBACK_PROXY = 0x775c9B990ADe401060B78D0e98684eEf8d2466C1;
    address internal constant POSITION_MANAGER = 0xB7F724d6dDDFd008eFf5cc2834edDE5F9eF0d075;
    address internal constant SWAP_ROUTER_02 = 0xd1AAE39293221B77B0C71fBD6dCb7Ea29Bb5B166;
    address internal constant FACTORY = 0x1F98431c8aD98523631AE4a59f267346ea31F984;
    address internal constant WETH9 = 0x4200000000000000000000000000000000000006;
    address internal constant USDC = 0x31d0220469e10c4E71834a79b1f276d740d3768F;

    function run() external returns (address vault) {
        require(block.chainid == 1301, "UNEXPECTED_CHAIN");
        uint256 privateKey = vm.envUint("PRIVATE_KEY");
        address reactive = vm.envAddress("REACTIVE_ADDRESS");
        address pool = vm.envAddress("UNICHAIN_POOL_ADDRESS");
        uint24 fee = uint24(vm.envOr("UNICHAIN_POOL_FEE", uint256(3000)));
        uint24 halfWidth = uint24(vm.envOr("RANGE_HALF_WIDTH", uint256(600)));
        uint16 slippage = uint16(vm.envOr("REBALANCE_SLIPPAGE_BPS", uint256(100)));
        uint256 deadline = vm.envOr("CALLBACK_DEADLINE_SECONDS", uint256(300));
        uint256 deploymentFund = vm.envOr("UNICHAIN_VAULT_FUND_WEI", uint256(0));

        require(fee == 3000, "FEE_MUST_BE_3000");
        require(IUnichainFactoryCheck(FACTORY).getPool(WETH9, USDC, fee) == pool, "POOL_FACTORY_MISMATCH");
        IUnichainPoolCheck p = IUnichainPoolCheck(pool);
        require(p.fee() == fee, "POOL_FEE_MISMATCH");
        require((p.token0() == WETH9 && p.token1() == USDC) || (p.token0() == USDC && p.token1() == WETH9), "POOL_TOKEN_MISMATCH");
        (uint160 sqrtPriceX96,,,,,,) = p.slot0();
        require(sqrtPriceX96 != 0, "POOL_NOT_INITIALIZED");
        require(p.liquidity() != 0, "POOL_NO_ACTIVE_LIQUIDITY");

        vm.startBroadcast(privateKey);
        vault = address(new RealUnichainLiquidityVault{value: deploymentFund}(
            CALLBACK_PROXY,
            reactive,
            POSITION_MANAGER,
            SWAP_ROUTER_02,
            pool,
            WETH9,
            USDC,
            fee,
            halfWidth,
            slippage,
            deadline
        ));
        vm.stopBroadcast();

        console2.log("Real Unichain vault", vault);
        console2.log("Unichain pool", pool);
        console2.log("Position manager", POSITION_MANAGER);
        console2.log("SwapRouter02", SWAP_ROUTER_02);
        console2.log("Fee tier", uint256(fee));
        console2.log("Vault funding (wei)", deploymentFund);
    }
}
