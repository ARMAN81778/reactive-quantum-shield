// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Test} from "forge-std/Test.sol";
import {IReactive} from "../lib/reactive-lib-omni/src/interfaces/IReactive.sol";
import {ISystemContract} from "../lib/reactive-lib-omni/src/interfaces/ISystemContract.sol";
import {QuantumShieldReactive, UnichainLiquidityVault, ConcentratedPoolMock} from "../src/QuantumShield.sol";
import {RealUnichainLiquidityVault} from "../src/advanced/RealUnichainLiquidityVault.sol";
import {BaseDeltaHedgeVault, MockHedgeAdapter, UniswapV3SpotHedgeAdapter, ISwapRouter02} from "../src/advanced/BaseDeltaHedgeVault.sol";
import {IERC20} from "../lib/openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";

contract TestToken is IERC20 {
    string public name;
    string public symbol;
    uint8 public immutable decimals;
    uint256 public override totalSupply;
    mapping(address => uint256) public override balanceOf;
    mapping(address => mapping(address => uint256)) public override allowance;

    constructor(string memory name_, string memory symbol_, uint8 decimals_) { name = name_; symbol = symbol_; decimals = decimals_; }
    function transfer(address to, uint256 amount) external override returns (bool) { balanceOf[msg.sender] -= amount; balanceOf[to] += amount; emit Transfer(msg.sender, to, amount); return true; }
    function approve(address spender, uint256 amount) external override returns (bool) { allowance[msg.sender][spender] = amount; emit Approval(msg.sender, spender, amount); return true; }
    function transferFrom(address from, address to, uint256 amount) external override returns (bool) { allowance[from][msg.sender] -= amount; balanceOf[from] -= amount; balanceOf[to] += amount; emit Transfer(from, to, amount); return true; }
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; totalSupply += amount; emit Transfer(address(0), to, amount); }
}

contract MockSwapRouter is ISwapRouter02 {
    bool public payMinimum;

    function setPayMinimum(bool value) external { payMinimum = value; }

    function multicall(uint256 deadline, bytes[] calldata data) external payable override returns (bytes[] memory results) {
        require(block.timestamp <= deadline, "expired");
        results = new bytes[](data.length);
        for (uint256 i; i < data.length; i++) {
            (bool success, bytes memory result) = address(this).delegatecall(data[i]);
            require(success, "multicall failed");
            results[i] = result;
        }
    }

    function exactInputSingle(ExactInputSingleParams calldata params) external payable override returns (uint256 amountOut) {
        IERC20(params.tokenIn).transferFrom(msg.sender, address(this), params.amountIn);
        amountOut = payMinimum ? params.amountOutMinimum : params.amountIn;
        require(amountOut >= params.amountOutMinimum, "slippage");
        IERC20(params.tokenOut).transfer(params.recipient, amountOut);
    }
}

contract MockSystem {
    function subscribe(uint256, address, uint256, uint256, uint256, uint256) external {}
    function requestCallbackV_1_0(ISystemContract.CallbackConfiguration_V_1_0 calldata) external {}
    function debt(address) external pure returns (uint256) { return 0; }
}

contract MockPositionManager {
    address public token0;
    address public token1;

    constructor(address token0_, address token1_) {
        token0 = token0_;
        token1 = token1_;
    }

    function positions(uint256) external view returns (uint96,address,address,address,uint24,int24,int24,uint128,uint256,uint256,uint128,uint128) {
        return (0, address(this), token0, token1, 3000, -600, 600, 1e18, 0, 0, 0, 0);
    }
}

contract MockRealPool {
    address public token0;
    address public token1;

    constructor(address token0_, address token1_) {
        token0 = token0_;
        token1 = token1_;
    }

    function fee() external pure returns (uint24) { return 3000; }
    function tickSpacing() external pure returns (int24) { return 60; }
    function liquidity() external pure returns (uint128) { return 1e18; }
    function slot0() external pure returns (uint160,int24,uint16,uint16,uint16,uint8,bool) {
        return (79228162514264337593543950336, 0, 0, 0, 0, 0, true);
    }
}

contract QuantumShieldTest is Test {
    address internal constant SYSTEM = 0x8888888888888888888888888888888888888888;
    address internal constant CALLBACK_PROXY = 0x775c9B990ADe401060B78D0e98684eEf8d2466C1;
    address internal constant BASE_CALLBACK_PROXY = 0x476F44b11F5C942c58f4c8E3d0300E5710743585;
    uint160 internal constant Q96 = 79228162514264337593543950336;
    uint256 internal constant ORIGIN_CHAIN = 1301;

    ConcentratedPoolMock internal pool;
    ConcentratedPoolMock internal basePool;
    QuantumShieldReactive internal reactive;
    UnichainLiquidityVault internal vault;
    MockHedgeAdapter internal adapter;
    BaseDeltaHedgeVault internal hedgeVault;

    function setUp() public {
        MockSystem mockSystem = new MockSystem();
        vm.etch(SYSTEM, address(mockSystem).code);
        pool = new ConcentratedPoolMock(Q96, 1_000_000, 0);
        basePool = new ConcentratedPoolMock(Q96, 1_000_000, 0);
        reactive = new QuantumShieldReactive(address(pool), address(basePool), address(0), 500, 1_500, 1_000, 4, 3, 100);
        vault = new UnichainLiquidityVault(CALLBACK_PROXY, address(reactive), -600, 600);
        reactive.setVault(address(vault));
        adapter = new MockHedgeAdapter();
        hedgeVault = new BaseDeltaHedgeVault(BASE_CALLBACK_PROXY, address(reactive), address(adapter), 100);
        adapter.setController(address(hedgeVault));
        reactive.setHedgeVault(address(hedgeVault));
    }

    function _log(uint160 sqrtPrice, int24 tick) internal view returns (IReactive.LogRecord memory record) {
        record = IReactive.LogRecord({
            chainId: ORIGIN_CHAIN,
            contractAddress: address(pool),
            topic0: uint256(keccak256("Swap(address,address,int256,int256,uint160,uint128,int24)")),
            topic1: uint256(uint160(address(this))),
            topic2: uint256(uint160(address(this))),
            topic3: 0,
            data: abi.encode(int256(0), int256(0), sqrtPrice, uint128(1_000_000), tick),
            blockNumber: block.number,
            opCode: 0,
            blockHash: uint256(blockhash(block.number - 1)),
            txHash: 0,
            logIndex: 0
        });
    }

    function _baseLog(uint160 sqrtPrice, int24 tick) internal view returns (IReactive.LogRecord memory record) {
        record = IReactive.LogRecord({
            chainId: 84532,
            contractAddress: address(basePool),
            topic0: uint256(keccak256("Swap(address,address,int256,int256,uint160,uint128,int24)")),
            topic1: uint256(uint160(address(this))),
            topic2: uint256(uint160(address(this))),
            topic3: 0,
            data: abi.encode(int256(0), int256(0), sqrtPrice, uint128(1_000_000), tick),
            blockNumber: block.number,
            opCode: 0,
            blockHash: uint256(blockhash(block.number - 1)),
            txHash: 0,
            logIndex: 0
        });
    }

    function testFirstObservationDoesNotTrigger() public {
        vm.prank(SYSTEM);
        reactive.react(_log(Q96, 0));
        (,,,,,, uint8 count,, bool initialized,) = reactive.sources(0);
        assertEq(count, 1);
        assertTrue(initialized);
        assertEq(reactive.nonce(), 1);
        assertFalse(reactive.circuitBreaker());
    }

    function testOutOfOrderObservationDoesNotMutateSource() public {
        vm.prank(SYSTEM);
        reactive.react(_log(Q96, 0));
        (uint256 price, uint256 origin, uint256 weighted, uint256 duration,,,,,,) = reactive.sources(0);
        uint256 signalNonce = reactive.nonce();
        vm.prank(SYSTEM);
        reactive.react(_log(uint160((uint256(Q96) * 103) / 100), 300));
        (uint256 nextPrice, uint256 nextOrigin, uint256 nextWeighted, uint256 nextDuration,,,,,,) = reactive.sources(0);
        assertEq(reactive.nonce(), signalNonce);
        assertEq(nextPrice, price);
        assertEq(nextOrigin, origin);
        assertEq(nextWeighted, weighted);
        assertEq(nextDuration, duration);
    }

    function testTriggerWithoutVaultDoesNotDispatchOrDisarmSource() public {
        QuantumShieldReactive unconfigured = new QuantumShieldReactive(
            address(pool), address(basePool), address(0), 500, 1_500, 1_000, 4, 3, 100
        );
        vm.prank(SYSTEM);
        unconfigured.react(_log(Q96, 0));
        vm.roll(block.number + 1);
        vm.prank(SYSTEM);
        unconfigured.react(_log(uint160((uint256(Q96) * 103) / 100), 300));
        (,,,,,,,,, bool armed) = unconfigured.sources(0);
        assertTrue(armed);
        assertEq(unconfigured.nonce(), 2);
        assertFalse(unconfigured.circuitBreaker());
    }

    function testRealVaultAcceptsPositionManagerMintCallback() public {
        TestToken base = new TestToken("Base", "BASE", 18);
        TestToken quote = new TestToken("Quote", "QUOTE", 6);
        MockRealPool realPool = new MockRealPool(address(base), address(quote));
        MockPositionManager manager = new MockPositionManager(address(base), address(quote));
        RealUnichainLiquidityVault realVault = new RealUnichainLiquidityVault(
            CALLBACK_PROXY,
            address(reactive),
            address(manager),
            address(0x1234),
            address(realPool),
            address(base),
            address(quote),
            3000,
            600,
            100,
            300
        );
        vm.prank(address(manager));
        realVault.onERC721Received(address(0), address(0), 1, "");
        assertEq(realVault.tokenId(), 1);
    }


    function testRollingWindowEvictsOldObservationsAndWraps() public {
        QuantumShieldReactive ringReactive = new QuantumShieldReactive(
            address(pool), address(basePool), address(0), 1_000_000_000, 1_000_000_000, 1_000_000_000, 4, 3, 100
        );
        uint160 multiplier = 1;
        for (uint256 i = 0; i < 6; i++) {
            if (i > 0) vm.roll(block.number + 1);
            vm.prank(SYSTEM);
            ringReactive.react(_log(uint160(uint256(Q96) * multiplier), int24(int256(i))));
            multiplier++;
        }
        (,, uint256 weighted, uint256 duration,,,,,,) = ringReactive.sources(0);
        assertEq(duration, 4);
        assertEq(weighted, 54e18);
    }

    function testCircuitBreakerStopsEventsUntilOwnerResetsIt() public {
        vm.prank(SYSTEM);
        reactive.react(_log(Q96, 0));
        vm.roll(block.number + 1);
        vm.prank(SYSTEM);
        reactive.react(_log(uint160((uint256(Q96) * 11) / 10), 1_000));
        assertTrue(reactive.circuitBreaker());
        uint256 stoppedNonce = reactive.nonce();
        vm.roll(block.number + 1);
        vm.prank(SYSTEM);
        reactive.react(_log(uint160((uint256(Q96) * 12) / 10), 2_000));
        assertEq(reactive.nonce(), stoppedNonce);
        reactive.setCircuitBreaker(false);
        (,,,, uint256 lastTrigger,,,,,) = reactive.sources(0);
        assertEq(lastTrigger, 0);
        vm.roll(block.number + 1);
        vm.prank(SYSTEM);
        reactive.react(_log(Q96, 0));
        assertEq(reactive.nonce(), stoppedNonce + 1);
    }

    function testBaseSourceTriggersPreemptiveShield() public {
        vm.prank(SYSTEM);
        reactive.react(_baseLog(Q96, 0));
        vm.roll(block.number + 1);
        uint160 larger = uint160((uint256(Q96) * 11) / 10);
        vm.prank(SYSTEM);
        reactive.react(_baseLog(larger, 1_000));
        (uint256 lastPrice,,,,, uint256 velocity,, , bool initialized,) = reactive.sources(1);
        assertTrue(initialized);
        assertGt(lastPrice, 1e18);
        assertGt(velocity, 1_000);
    }

    function testLargeJumpLocksCircuitBreakerAndCallbackLocksVault() public {
        vm.prank(SYSTEM);
        reactive.react(_log(Q96, 0));
        vm.roll(block.number + 1);

        uint160 larger = uint160((uint256(Q96) * 11) / 10);
        vm.prank(SYSTEM);
        reactive.react(_log(larger, 1_000));
        assertTrue(reactive.circuitBreaker());
        assertEq(reactive.nonce(), 2);

        vm.prank(CALLBACK_PROXY);
        vault.onShieldSignal(address(reactive), 2, 1_210_000_000_000_000_000, 1_000_000_000_000_000_000, 2, 1_000);
        assertTrue(vault.locked());
        assertFalse(vault.active());
    }

    function testDeviationRebalancesRange() public {
        vm.prank(CALLBACK_PROXY);
        vault.onShieldSignal(address(reactive), 1, 1_100e18, 1_000e18, 1, 1_000);
        assertEq(vault.rebalanceCount(), 1);
        assertEq(vault.tickLower(), -300);
        assertEq(vault.tickUpper(), 900);
    }

    function testCallbackRejectsWrongSender() public {
        vm.prank(CALLBACK_PROXY);
        vm.expectRevert();
        vault.onShieldSignal(address(0xBAD), 1, 1, 1, 1, 1);
    }

    function testCallbackRejectsReplay() public {
        vm.startPrank(CALLBACK_PROXY);
        vault.onShieldSignal(address(reactive), 1, 1, 1, 1, 1);
        vm.expectRevert();
        vault.onShieldSignal(address(reactive), 1, 1, 1, 1, 1);
        vm.stopPrank();
    }

    function testHedgeCallbackExecutesInverseDelta() public {
        vm.prank(BASE_CALLBACK_PROXY);
        hedgeVault.onHedgeSignal(address(reactive), 7, 100e18, 1e18, block.timestamp + 300);

        (, int256 targetDelta, int256 executed, uint256 referencePrice, , BaseDeltaHedgeVault.HedgeStatus status) = hedgeVault.orders(7);
        assertEq(targetDelta, 100e18);
        assertEq(executed, -100e18);
        assertEq(referencePrice, 1e18);
        assertEq(uint8(status), 1);
        assertEq(hedgeVault.currentHedgeX18(), -100e18);
        assertEq(adapter.positionX18(), -100e18);
    }

    function testHedgeCallbackRecordsExpiredSignal() public {
        vm.prank(BASE_CALLBACK_PROXY);
        hedgeVault.onHedgeSignal(address(reactive), 8, 100e18, 1e18, block.timestamp - 1);
        (, , , , , BaseDeltaHedgeVault.HedgeStatus status) = hedgeVault.orders(8);
        assertEq(uint8(status), 3);
        assertEq(hedgeVault.lastNonce(), 8);
    }

    function testUniswapV3SpotAdapterExecutesBuyAndSell() public {
        TestToken weth = new TestToken("Wrapped Ether", "WETH", 18);
        TestToken usdc = new TestToken("USD Coin", "USDC", 18);
        MockSwapRouter router = new MockSwapRouter();
        UniswapV3SpotHedgeAdapter realAdapter = new UniswapV3SpotHedgeAdapter(address(router), address(weth), address(usdc), 3_000);
        realAdapter.setController(address(this));
        usdc.mint(address(realAdapter), 100e18);
        weth.mint(address(router), 100e18);

        int256 bought = realAdapter.adjustHedge(10e18, 1e18, 100, block.timestamp + 300);
        assertEq(bought, 10e18);
        assertEq(realAdapter.positionBaseRaw(), int256(10e18));
        assertEq(usdc.balanceOf(address(realAdapter)), 90e18);
        assertEq(weth.balanceOf(address(realAdapter)), 10e18);

        int256 reduced = realAdapter.adjustHedge(5e18, 1e18, 100, block.timestamp + 300);
        assertEq(reduced, 5e18);
        assertEq(realAdapter.positionBaseRaw(), int256(5e18));
        assertEq(usdc.balanceOf(address(realAdapter)), 95e18);
        assertEq(weth.balanceOf(address(realAdapter)), 5e18);
    }

    function testAdapterNormalizesWethAndUsdcDecimalsForBothDirections() public {
        TestToken weth = new TestToken("Wrapped Ether", "WETH", 18);
        TestToken usdc = new TestToken("USD Coin", "USDC", 6);
        MockSwapRouter router = new MockSwapRouter();
        router.setPayMinimum(true);
        UniswapV3SpotHedgeAdapter realAdapter = new UniswapV3SpotHedgeAdapter(address(router), address(weth), address(usdc), 3_000);
        realAdapter.setController(address(this));

        weth.mint(address(realAdapter), 1e18);
        usdc.mint(address(router), 1_000e6);
        int256 shortValue = realAdapter.adjustHedge(-100e18, 2_000e18, 100, block.timestamp + 300);
        assertLt(shortValue, 0);
        assertApproxEqAbs(uint256(-shortValue), 100e18, 1);
        assertApproxEqAbs(weth.balanceOf(address(realAdapter)), 0.95e18, 1);

        MockSwapRouter router2 = new MockSwapRouter();
        router2.setPayMinimum(true);
        UniswapV3SpotHedgeAdapter longAdapter = new UniswapV3SpotHedgeAdapter(address(router2), address(weth), address(usdc), 3_000);
        longAdapter.setController(address(this));
        usdc.mint(address(longAdapter), 100e6);
        weth.mint(address(router2), 1e18);
        int256 longValue = longAdapter.adjustHedge(100e18, 2_000e18, 100, block.timestamp + 300);
        assertGt(longValue, 0);
        assertApproxEqAbs(uint256(longValue), 99e18, 1);
        assertApproxEqAbs(usdc.balanceOf(address(longAdapter)), 0, 0);
    }

    function testAdapterRevaluesExistingWethHedgeWhenReferencePriceMoves() public {
        TestToken weth = new TestToken("Wrapped Ether", "WETH", 18);
        TestToken usdc = new TestToken("USD Coin", "USDC", 6);
        MockSwapRouter router = new MockSwapRouter();
        router.setPayMinimum(true);
        UniswapV3SpotHedgeAdapter realAdapter = new UniswapV3SpotHedgeAdapter(address(router), address(weth), address(usdc), 3_000);
        realAdapter.setController(address(this));
        weth.mint(address(realAdapter), 1e18);
        usdc.mint(address(router), 1_000e6);
        weth.mint(address(router), 1e18);

        int256 first = realAdapter.adjustHedge(-100e18, 2_000e18, 100, block.timestamp + 300);
        assertApproxEqAbs(uint256(-first), 100e18, 1);
        assertEq(realAdapter.positionBaseRaw(), -int256(0.05e18));

        int256 rebalanced = realAdapter.adjustHedge(-100e18, 2_500e18, 100, block.timestamp + 300);
        assertLt(rebalanced, 0);
        assertApproxEqAbs(uint256(-rebalanced), 100.25e18, 1e15);
        assertApproxEqAbs(uint256(-realAdapter.positionBaseRaw()), 0.0401e18, 1e12);
    }

    function testRealAdapterFailureIsRecordedAndCanExpire() public {
        TestToken token0 = new TestToken("Token0", "TK0", 18);
        TestToken token1 = new TestToken("Token1", "TK1", 18);
        MockSwapRouter router = new MockSwapRouter();
        UniswapV3SpotHedgeAdapter realAdapter = new UniswapV3SpotHedgeAdapter(address(router), address(token0), address(token1), 3_000);
        BaseDeltaHedgeVault realVault = new BaseDeltaHedgeVault(BASE_CALLBACK_PROXY, address(reactive), address(realAdapter), 100);
        realAdapter.setController(address(realVault));
        uint256 deadline = block.timestamp + 10;

        vm.prank(BASE_CALLBACK_PROXY);
        realVault.onHedgeSignal(address(reactive), 99, 10e18, 1e18, deadline);
        (, , , , , BaseDeltaHedgeVault.HedgeStatus status) = realVault.orders(99);
        assertEq(uint8(status), 2);

        vm.warp(deadline + 1);
        realVault.expire(99);
        (, , , , , status) = realVault.orders(99);
        assertEq(uint8(status), 3);
    }
}
