// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {AbstractCallback} from "../../lib/reactive-lib-omni/src/base/AbstractCallback.sol";
import {IPayable} from "../../lib/reactive-lib-omni/src/interfaces/IPayable.sol";
import {FullMath} from "../QuantumShield.sol";

interface IERC20Minimal {
    function balanceOf(address) external view returns (uint256);
    function allowance(address,address) external view returns (uint256);
    function approve(address,uint256) external returns (bool);
}

interface IUniswapV3PoolMinimal {
    function token0() external view returns (address);
    function token1() external view returns (address);
    function fee() external view returns (uint24);
    function tickSpacing() external view returns (int24);
    function liquidity() external view returns (uint128);
    function slot0() external view returns (uint160,int24,uint16,uint16,uint16,uint8,bool);
}

interface INonfungiblePositionManagerMinimal {
    struct DecreaseLiquidityParams { uint256 tokenId; uint128 liquidity; uint256 amount0Min; uint256 amount1Min; uint256 deadline; }
    struct CollectParams { uint256 tokenId; address recipient; uint128 amount0Max; uint128 amount1Max; }
    struct MintParams { address token0; address token1; uint24 fee; int24 tickLower; int24 tickUpper; uint256 amount0Desired; uint256 amount1Desired; uint256 amount0Min; uint256 amount1Min; address recipient; uint256 deadline; }
    function positions(uint256) external view returns (uint96,address,address,address,uint24,int24,int24,uint128,uint256,uint256,uint128,uint128);
    function decreaseLiquidity(DecreaseLiquidityParams calldata) external returns (uint256,uint256);
    function collect(CollectParams calldata) external returns (uint256,uint256);
    function burn(uint256) external;
    function mint(MintParams calldata) external returns (uint256,uint128,uint256,uint256);
    function safeTransferFrom(address from, address to, uint256 tokenId) external;
}

interface IERC721ReceiverMinimal {
    function onERC721Received(address,address,uint256,bytes calldata) external returns (bytes4);
}

interface ISwapRouter02Minimal {
    struct ExactInputSingleParams {
        address tokenIn;
        address tokenOut;
        uint24 fee;
        address recipient;
        uint256 amountIn;
        uint256 amountOutMinimum;
        uint160 sqrtPriceLimitX96;
    }
    function exactInputSingle(ExactInputSingleParams calldata params) external payable returns (uint256 amountOut);
    function multicall(uint256 deadline, bytes[] calldata data) external payable returns (bytes[] memory results);
}

library TickMathLocal {
    int24 internal constant MIN_TICK = -887272;
    int24 internal constant MAX_TICK = 887272;
    uint160 internal constant MIN_SQRT_RATIO = 4295128739;
    uint160 internal constant MAX_SQRT_RATIO = 1461446703485210103287273052203988822378723970342;

    function getSqrtRatioAtTick(int24 tick) internal pure returns (uint160 sqrtPriceX96) {
        uint256 absTick = tick < 0 ? uint256(uint24(-tick)) : uint256(uint24(tick));
        require(absTick <= uint256(uint24(MAX_TICK)), "TICK");
        uint256 ratio = absTick & 0x1 != 0 ? 0xfffcb933bd6fad37aa2d162d1a594001 : 0x100000000000000000000000000000000;
        if (absTick & 0x2 != 0) ratio = (ratio * 0xfff97272373d413259a46990580e213a) >> 128;
        if (absTick & 0x4 != 0) ratio = (ratio * 0xfff2e50f5f656932ef12357cf3c7fdcc) >> 128;
        if (absTick & 0x8 != 0) ratio = (ratio * 0xffe5caca7e10e4e61c3624eaa0941cd0) >> 128;
        if (absTick & 0x10 != 0) ratio = (ratio * 0xffcb9843d60f6159c9db58835c926644) >> 128;
        if (absTick & 0x20 != 0) ratio = (ratio * 0xff973b41fa98c081472e6896dfb254c0) >> 128;
        if (absTick & 0x40 != 0) ratio = (ratio * 0xff2ea16466c96a3843ec78b326b52861) >> 128;
        if (absTick & 0x80 != 0) ratio = (ratio * 0xfe5dee046a99a2a811c461f1969c3053) >> 128;
        if (absTick & 0x100 != 0) ratio = (ratio * 0xfcbe86c7900a88aedcffc83b479aa3a4) >> 128;
        if (absTick & 0x200 != 0) ratio = (ratio * 0xf987a7253ac413176f2b074cf7815e54) >> 128;
        if (absTick & 0x400 != 0) ratio = (ratio * 0xf3392b0822b70005940c7a398e4b70f3) >> 128;
        if (absTick & 0x800 != 0) ratio = (ratio * 0xe7159475a2c29b7443b29c7fa6e889d9) >> 128;
        if (absTick & 0x1000 != 0) ratio = (ratio * 0xd097f3bdfd2022b8845ad8f792aa5825) >> 128;
        if (absTick & 0x2000 != 0) ratio = (ratio * 0xa9f746462d870fdf8a65dc1f90e061e5) >> 128;
        if (absTick & 0x4000 != 0) ratio = (ratio * 0x70d869a156d2a1b890bb3df62baf32f7) >> 128;
        if (absTick & 0x8000 != 0) ratio = (ratio * 0x31be135f97d08fd981231505542fcfa6) >> 128;
        if (absTick & 0x10000 != 0) ratio = (ratio * 0x9aa508b5b7a84e1c677de54f3e99bc9) >> 128;
        if (absTick & 0x20000 != 0) ratio = (ratio * 0x5d6af8dedb81196699c329225ee604) >> 128;
        if (absTick & 0x40000 != 0) ratio = (ratio * 0x2216e584f5fa1ea926041bedfe98) >> 128;
        if (absTick & 0x80000 != 0) ratio = (ratio * 0x48a170391f7dc42444e8fa2) >> 128;
        if (tick > 0) ratio = type(uint256).max / ratio;
        sqrtPriceX96 = uint160((ratio >> 32) + (ratio % (1 << 32) == 0 ? 0 : 1));
    }
}

contract RealUnichainLiquidityVault is AbstractCallback, IERC721ReceiverMinimal {
    uint256 private constant Q96 = 1 << 96;
    uint256 private constant Q192 = 1 << 192;
    uint256 private constant BPS = 10_000;
    bytes32 public constant EXPOSURE_TOPIC = keccak256("ExposureReported(uint256,int256,uint256,uint256)");

    INonfungiblePositionManagerMinimal public immutable positionManager;
    ISwapRouter02Minimal public immutable swapRouter;
    IUniswapV3PoolMinimal public immutable pool;
    address public immutable token0;
    address public immutable token1;
    address public immutable baseToken;
    address public immutable quoteToken;
    address public immutable reactiveSender;
    address public owner;
    uint24 public immutable fee;
    uint8 public immutable baseDecimals;
    uint8 public immutable quoteDecimals;
    uint256 public immutable baseScale;
    uint256 public immutable quoteScale;
    uint24 public immutable rangeHalfWidth;
    uint16 public immutable rebalanceSlippageBps;
    uint256 public immutable callbackDeadlineSeconds;

    uint256 public tokenId;
    uint256 public lastNonce;
    bool public locked;

    event NFTDeposited(uint256 indexed tokenId, address indexed from, uint128 liquidity);
    event LiquidityWithdrawn(uint256 indexed tokenId, uint128 liquidity, uint256 amount0, uint256 amount1, bool toxic);
    event PositionReminted(uint256 indexed oldTokenId, uint256 indexed newTokenId, int24 tickLower, int24 tickUpper, uint128 liquidity);
    event RebalanceSwap(bool indexed zeroForOne, uint256 amountIn, uint256 amountOut, uint256 amountOutMinimum);
    event ExposureReported(uint256 signalNonce, int256 deltaX18, uint256 priceX18, uint256 deadline);
    event ExposureReportFailed(uint256 indexed signalNonce, bytes reason);
    event VaultLocked(uint256 indexed nonce, uint256 indexed tokenId);
    event CallbackIgnoredLocked(uint256 indexed nonce, uint8 reason);
    event EmergencyExit(uint256 indexed tokenId, uint128 liquidity, uint256 amount0, uint256 amount1);
    event NFTWithdrawn(uint256 indexed tokenId, address indexed recipient);
    event VaultUnlocked();

    error Unauthorized();
    error InvalidConfiguration();
    error InvalidNFT();
    error Replay();
    error Locked();
    error Slippage();
    error TokenTransferFailed();
    error InvalidTickRange();

    constructor(address callbackProxy_, address reactiveSender_, address positionManager_, address swapRouter_, address pool_, address baseToken_, address quoteToken_, uint24 fee_, uint24 rangeHalfWidth_, uint16 slippageBps_, uint256 deadlineSeconds_)
        payable AbstractCallback(IPayable(payable(callbackProxy_)), reactiveSender_)
    {
        if (callbackProxy_ == address(0) || reactiveSender_ == address(0) || positionManager_ == address(0) || swapRouter_ == address(0) || pool_ == address(0) || baseToken_ == address(0) || quoteToken_ == address(0) || baseToken_ == quoteToken_ || fee_ != 3000 || rangeHalfWidth_ == 0 || rangeHalfWidth_ > 10_000 || slippageBps_ > 1_000 || deadlineSeconds_ < 30 || deadlineSeconds_ > 1800) revert InvalidConfiguration();
        positionManager = INonfungiblePositionManagerMinimal(positionManager_);
        swapRouter = ISwapRouter02Minimal(swapRouter_);
        pool = IUniswapV3PoolMinimal(pool_);
        token0 = IUniswapV3PoolMinimal(pool_).token0();
        token1 = IUniswapV3PoolMinimal(pool_).token1();
        if (!((baseToken_ == token0 && quoteToken_ == token1) || (baseToken_ == token1 && quoteToken_ == token0))) revert InvalidConfiguration();
        baseToken = baseToken_;
        quoteToken = quoteToken_;
        fee = fee_;
        rangeHalfWidth = rangeHalfWidth_;
        rebalanceSlippageBps = slippageBps_;
        callbackDeadlineSeconds = deadlineSeconds_;
        reactiveSender = reactiveSender_;
        owner = msg.sender;
        uint8 bd = _decimals(baseToken_);
        uint8 qd = _decimals(quoteToken_);
        if (bd > 18 || qd > 18 || IUniswapV3PoolMinimal(pool_).fee() != fee_ || IUniswapV3PoolMinimal(pool_).tickSpacing() <= 0 || IUniswapV3PoolMinimal(pool_).liquidity() == 0) revert InvalidConfiguration();
        baseDecimals = bd;
        quoteDecimals = qd;
        baseScale = 10 ** bd;
        quoteScale = 10 ** qd;
    }

    modifier onlyOwner() { if (msg.sender != owner) revert Unauthorized(); _; }

    function onERC721Received(address, address from, uint256 id, bytes calldata) external override returns (bytes4) {
        if (msg.sender != address(positionManager) || (from != owner && from != address(0)) || tokenId != 0 || locked) revert InvalidNFT();
        (,, address nftToken0, address nftToken1, uint24 nftFee, int24 lower, int24 upper, uint128 liquidity,,,,) = positionManager.positions(id);
        if (lower >= upper || liquidity == 0 || nftToken0 != token0 || nftToken1 != token1 || nftFee != fee) revert InvalidNFT();
        tokenId = id;
        emit NFTDeposited(id, from, liquidity);
        return IERC721ReceiverMinimal.onERC721Received.selector;
    }

    function onShieldSignal(address reactiveSender_, uint256 nonce_, uint256, uint256, uint8 reason_, int24)
        external onlyServiceProvider onlyCallbackSender(reactiveSender_)
    {
        if (nonce_ <= lastNonce) revert Replay();
        if (reason_ != 1 && reason_ != 2) revert InvalidConfiguration();
        lastNonce = nonce_;
        if (locked) {
            emit CallbackIgnoredLocked(nonce_, reason_);
            return;
        }
        if (tokenId == 0) revert InvalidNFT();
        (,,,,,, , uint128 liquidity,,,,) = positionManager.positions(tokenId);
        if (liquidity != 0) {
            (uint160 currentSqrt,,,,,,) = pool.slot0();
            (,,,,, int24 currentLower, int24 currentUpper,,,,,) = positionManager.positions(tokenId);
            uint256 currentExpected0;
            uint256 currentExpected1;
            uint160 currentSqrtA = TickMathLocal.getSqrtRatioAtTick(currentLower);
            uint160 currentSqrtB = TickMathLocal.getSqrtRatioAtTick(currentUpper);
            if (currentSqrt <= currentSqrtA) currentExpected0 = _amount0(liquidity, currentSqrtA, currentSqrtB);
            else if (currentSqrt < currentSqrtB) {
                currentExpected0 = _amount0(liquidity, currentSqrt, currentSqrtB);
                currentExpected1 = _amount1(liquidity, currentSqrtA, currentSqrt);
            } else currentExpected1 = _amount1(liquidity, currentSqrtA, currentSqrtB);
            uint256 currentMin0 = reason_ == 2 ? 0 : FullMath.mulDiv(currentExpected0, BPS - rebalanceSlippageBps, BPS);
            uint256 currentMin1 = reason_ == 2 ? 0 : FullMath.mulDiv(currentExpected1, BPS - rebalanceSlippageBps, BPS);
            positionManager.decreaseLiquidity(INonfungiblePositionManagerMinimal.DecreaseLiquidityParams({tokenId:tokenId,liquidity:liquidity,amount0Min:currentMin0,amount1Min:currentMin1,deadline:block.timestamp + callbackDeadlineSeconds}));
            (uint256 amount0, uint256 amount1) = positionManager.collect(INonfungiblePositionManagerMinimal.CollectParams({tokenId:tokenId,recipient:address(this),amount0Max:type(uint128).max,amount1Max:type(uint128).max}));
            emit LiquidityWithdrawn(tokenId, liquidity, amount0, amount1, reason_ == 2);
        } else {
            positionManager.collect(INonfungiblePositionManagerMinimal.CollectParams({tokenId:tokenId,recipient:address(this),amount0Max:type(uint128).max,amount1Max:type(uint128).max}));
        }
        if (reason_ == 2) {
            locked = true;
            emit VaultLocked(nonce_, tokenId);
            _tryReportExposure(nonce_);
            return;
        }
        uint256 oldId = tokenId;
        positionManager.burn(oldId);
        tokenId = 0;
        (uint160 sqrtPriceX96, int24 currentTick,,,,,) = pool.slot0();
        int24 spacing = pool.tickSpacing();
        int24 center = _floorToSpacing(currentTick, spacing);
        int24 half = int24(int256(uint256(rangeHalfWidth)));
        int24 lower = _floorToSpacing(center - half, spacing);
        int24 upper = _ceilToSpacing(center + half, spacing);
        if (lower < TickMathLocal.MIN_TICK || upper > TickMathLocal.MAX_TICK || lower >= upper) revert InvalidTickRange();
        uint160 sqrtA = TickMathLocal.getSqrtRatioAtTick(lower);
        uint160 sqrtB = TickMathLocal.getSqrtRatioAtTick(upper);
        uint256 balance0 = IERC20Minimal(token0).balanceOf(address(this));
        uint256 balance1 = IERC20Minimal(token1).balanceOf(address(this));
        _rebalanceTokenBalances(balance0, balance1, sqrtPriceX96, sqrtA, sqrtB);
        (sqrtPriceX96, currentTick,,,,,) = pool.slot0();
        if (sqrtPriceX96 <= sqrtA || sqrtPriceX96 >= sqrtB) revert InvalidTickRange();
        balance0 = IERC20Minimal(token0).balanceOf(address(this));
        balance1 = IERC20Minimal(token1).balanceOf(address(this));
        _approve(token0, address(positionManager), balance0);
        _approve(token1, address(positionManager), balance1);
        uint128 liquidityForBalances = _liquidityForAmounts(sqrtPriceX96, sqrtA, sqrtB, balance0, balance1);
        if (liquidityForBalances == 0) revert InvalidConfiguration();
        uint256 expected0;
        uint256 expected1;
        if (sqrtPriceX96 <= sqrtA) expected0 = _amount0(liquidityForBalances, sqrtA, sqrtB);
        else if (sqrtPriceX96 >= sqrtB) expected1 = _amount1(liquidityForBalances, sqrtA, sqrtB);
        else {
            expected0 = _amount0(liquidityForBalances, sqrtPriceX96, sqrtB);
            expected1 = _amount1(liquidityForBalances, sqrtA, sqrtPriceX96);
        }
        uint256 min0 = FullMath.mulDiv(expected0, BPS - rebalanceSlippageBps, BPS);
        uint256 min1 = FullMath.mulDiv(expected1, BPS - rebalanceSlippageBps, BPS);
        (uint256 newId, uint128 newLiquidity,,) = positionManager.mint(INonfungiblePositionManagerMinimal.MintParams({token0:token0,token1:token1,fee:fee,tickLower:lower,tickUpper:upper,amount0Desired:balance0,amount1Desired:balance1,amount0Min:min0,amount1Min:min1,recipient:address(this),deadline:block.timestamp + callbackDeadlineSeconds}));
        if (newLiquidity == 0) revert InvalidConfiguration();
        tokenId = newId;
        _approve(token0, address(positionManager), 0);
        _approve(token1, address(positionManager), 0);
        emit PositionReminted(oldId, newId, lower, upper, newLiquidity);
        _tryReportExposure(nonce_);
    }

    function syncExposure() external onlyOwner {
        if (tokenId != 0) {
            positionManager.collect(INonfungiblePositionManagerMinimal.CollectParams({
                tokenId: tokenId,
                recipient: address(this),
                amount0Max: type(uint128).max,
                amount1Max: type(uint128).max
            }));
        }
        _tryReportExposure(lastNonce);
    }

    function emergencyExit() external onlyOwner {
        if (locked || tokenId == 0) revert InvalidConfiguration();
        (,,,,,,, uint128 liquidity,,,,) = positionManager.positions(tokenId);
        uint256 amount0;
        uint256 amount1;
        if (liquidity != 0) {
            positionManager.decreaseLiquidity(INonfungiblePositionManagerMinimal.DecreaseLiquidityParams({
                tokenId: tokenId,
                liquidity: liquidity,
                amount0Min: 0,
                amount1Min: 0,
                deadline: block.timestamp + callbackDeadlineSeconds
            }));
        }
        (amount0, amount1) = positionManager.collect(INonfungiblePositionManagerMinimal.CollectParams({
            tokenId: tokenId,
            recipient: address(this),
            amount0Max: type(uint128).max,
            amount1Max: type(uint128).max
        }));
        locked = true;
        emit VaultLocked(lastNonce, tokenId);
        emit EmergencyExit(tokenId, liquidity, amount0, amount1);
        _tryReportExposure(lastNonce);
    }

    function withdrawPositionNFT(address recipient) external onlyOwner {
        if (!locked || recipient == address(0) || tokenId == 0) revert InvalidConfiguration();
        (,,,,,,,,,, uint128 owed0, uint128 owed1) = positionManager.positions(tokenId);
        (,,,,,,, uint128 liquidity,,,,) = positionManager.positions(tokenId);
        if (liquidity != 0 || owed0 != 0 || owed1 != 0) revert InvalidNFT();
        uint256 id = tokenId;
        tokenId = 0;
        positionManager.safeTransferFrom(address(this), recipient, id);
        emit NFTWithdrawn(id, recipient);
    }

    function unlock() external onlyOwner { locked = false; emit VaultUnlocked(); }

    function recoverToken(address token, address recipient, uint256 amount) external onlyOwner {
        if (recipient == address(0)) revert InvalidConfiguration();
        if ((token == token0 || token == token1) && tokenId != 0) revert Locked();
        (bool ok, bytes memory data) = token.call(abi.encodeWithSignature("transfer(address,uint256)", recipient, amount));
        if (!ok || (data.length != 0 && !abi.decode(data, (bool)))) revert TokenTransferFailed();
    }

    function reportExposureSelf(uint256 nonce_) external {
        if (msg.sender != address(this)) revert Unauthorized();
        _reportExposure(nonce_);
    }

    function _tryReportExposure(uint256 nonce_) internal {
        try this.reportExposureSelf(nonce_) {} catch (bytes memory reason) {
            emit ExposureReportFailed(nonce_, reason);
        }
    }

    function _reportExposure(uint256 nonce_) internal {
        (uint160 sqrtPriceX96,,,,,,) = pool.slot0();
        if (sqrtPriceX96 == 0) revert InvalidConfiguration();
        uint256 rawPriceX18 = FullMath.mulDiv(uint256(sqrtPriceX96), uint256(sqrtPriceX96) * 1e18, Q192);
        uint256 priceX18;
        if (baseToken == token0) {
            priceX18 = FullMath.mulDiv(rawPriceX18, baseScale, quoteScale);
        } else {
            uint256 denominator = rawPriceX18 * quoteScale;
            if (denominator == 0) revert InvalidConfiguration();
            priceX18 = FullMath.mulDiv(baseScale, 1e36, denominator);
        }
        if (priceX18 == 0) revert InvalidConfiguration();

        uint256 baseAmount = IERC20Minimal(baseToken).balanceOf(address(this));
        if (tokenId != 0) {
            (,,,,, int24 lower, int24 upper, uint128 liquidity,,, uint128 owed0, uint128 owed1) = positionManager.positions(tokenId);
            if (baseToken == token0) baseAmount += owed0;
            else baseAmount += owed1;
            if (liquidity != 0) {
                uint160 sqrtA = TickMathLocal.getSqrtRatioAtTick(lower);
                uint160 sqrtB = TickMathLocal.getSqrtRatioAtTick(upper);
                uint256 p = uint256(sqrtPriceX96);
                if (baseToken == token0) {
                    if (p <= sqrtA) baseAmount += _amount0(liquidity, sqrtA, sqrtB);
                    else if (p < sqrtB) baseAmount += _amount0(liquidity, p, sqrtB);
                } else {
                    if (p >= sqrtB) baseAmount += _amount1(liquidity, sqrtA, sqrtB);
                    else if (p > sqrtA) baseAmount += _amount1(liquidity, sqrtA, p);
                }
            }
        }
        uint256 deltaX18 = FullMath.mulDiv(baseAmount, priceX18, baseScale);
        if (deltaX18 > uint256(type(int256).max)) revert InvalidConfiguration();
        emit ExposureReported(nonce_, int256(deltaX18), priceX18, block.timestamp + callbackDeadlineSeconds);
    }


    function _rebalanceTokenBalances(uint256 balance0, uint256 balance1, uint160 sqrtP, uint160 sqrtA, uint160 sqrtB) internal {
        if (sqrtP <= sqrtA || sqrtP >= sqrtB || (balance0 == 0 && balance1 == 0)) revert InvalidTickRange();
        uint256 coefficient0X18 = FullMath.mulDiv(
            FullMath.mulDiv(uint256(sqrtP), uint256(sqrtB), Q96),
            1e18,
            uint256(sqrtB) - sqrtP
        );
        uint256 coefficient1X18 = FullMath.mulDiv(Q96, 1e18, uint256(sqrtP) - sqrtA);
        if (coefficient0X18 == 0 || coefficient1X18 == 0) revert InvalidConfiguration();

        uint256 liquidity0 = FullMath.mulDiv(balance0, coefficient0X18, 1e18);
        uint256 liquidity1 = FullMath.mulDiv(balance1, coefficient1X18, 1e18);
        if (liquidity0 == liquidity1) return;

        uint256 rawPriceX18 = FullMath.mulDiv(uint256(sqrtP), uint256(sqrtP) * 1e18, Q192);
        uint256 netPriceX18 = FullMath.mulDiv(rawPriceX18, 1_000_000 - fee, 1_000_000);
        if (netPriceX18 == 0) revert InvalidConfiguration();

        bool zeroForOne = liquidity0 > liquidity1;
        uint256 amountIn;
        uint256 expectedOut;
        if (zeroForOne) {
            uint256 liquidityDifference = liquidity0 - liquidity1;
            uint256 denominator = coefficient0X18 + FullMath.mulDiv(netPriceX18, coefficient1X18, 1e18);
            if (denominator == 0) revert InvalidConfiguration();
            amountIn = FullMath.mulDiv(liquidityDifference, 1e18, denominator);
            if (amountIn > balance0) amountIn = balance0;
            expectedOut = FullMath.mulDiv(amountIn, netPriceX18, 1e18);
        } else {
            uint256 liquidityDifference = liquidity1 - liquidity0;
            uint256 inversePriceX18 = FullMath.mulDiv(1e36, 1, rawPriceX18);
            inversePriceX18 = FullMath.mulDiv(inversePriceX18, 1_000_000 - fee, 1_000_000);
            uint256 denominator = coefficient1X18 + FullMath.mulDiv(inversePriceX18, coefficient0X18, 1e18);
            if (denominator == 0) revert InvalidConfiguration();
            amountIn = FullMath.mulDiv(liquidityDifference, 1e18, denominator);
            if (amountIn > balance1) amountIn = balance1;
            expectedOut = FullMath.mulDiv(amountIn, inversePriceX18, 1e18);
        }
        uint256 amountOutMinimum = FullMath.mulDiv(expectedOut, BPS - rebalanceSlippageBps, BPS);
        if (amountIn == 0 || amountOutMinimum == 0) revert Slippage();

        address tokenIn = zeroForOne ? token0 : token1;
        address tokenOut = zeroForOne ? token1 : token0;
        uint256 inputBalanceBefore = IERC20Minimal(tokenIn).balanceOf(address(this));
        uint256 outputBalanceBefore = IERC20Minimal(tokenOut).balanceOf(address(this));
        _approve(tokenIn, address(swapRouter), amountIn);
        bytes[] memory calls = new bytes[](1);
        calls[0] = abi.encodeCall(
            ISwapRouter02Minimal.exactInputSingle,
            (ISwapRouter02Minimal.ExactInputSingleParams({
                tokenIn: tokenIn,
                tokenOut: tokenOut,
                fee: fee,
                recipient: address(this),
                amountIn: amountIn,
                amountOutMinimum: amountOutMinimum,
                sqrtPriceLimitX96: 0
            }))
        );
        bytes[] memory results = swapRouter.multicall(block.timestamp + callbackDeadlineSeconds, calls);
        _approve(tokenIn, address(swapRouter), 0);
        uint256 amountOut = abi.decode(results[0], (uint256));
        uint256 inputBalanceAfter = IERC20Minimal(tokenIn).balanceOf(address(this));
        uint256 outputBalanceAfter = IERC20Minimal(tokenOut).balanceOf(address(this));
        if (inputBalanceAfter > inputBalanceBefore || outputBalanceAfter < outputBalanceBefore) revert Slippage();
        uint256 amountInSpent = inputBalanceBefore - inputBalanceAfter;
        uint256 amountOutReceived = outputBalanceAfter - outputBalanceBefore;
        if (amountInSpent == 0 || amountInSpent > amountIn || amountOut < amountOutMinimum || amountOutReceived < amountOutMinimum) revert Slippage();
        emit RebalanceSwap(zeroForOne, amountInSpent, amountOutReceived, amountOutMinimum);
    }

    function _amount0(uint128 liquidity, uint256 sqrtA, uint256 sqrtB) internal pure returns (uint256) {
        return FullMath.mulDiv(FullMath.mulDiv(uint256(liquidity) << 96, sqrtB - sqrtA, sqrtB), 1, sqrtA);
    }

    function _amount1(uint128 liquidity, uint256 sqrtA, uint256 sqrtB) internal pure returns (uint256) {
        return FullMath.mulDiv(uint256(liquidity), sqrtB - sqrtA, Q96);
    }

    function _liquidityForAmounts(uint160 sqrtP, uint160 sqrtA, uint160 sqrtB, uint256 amount0, uint256 amount1) internal pure returns (uint128) {
        uint256 liquidity;
        if (sqrtP <= sqrtA) {
            uint256 intermediate = FullMath.mulDiv(uint256(sqrtA), uint256(sqrtB), Q96);
            liquidity = FullMath.mulDiv(amount0, intermediate, uint256(sqrtB) - sqrtA);
        } else if (sqrtP < sqrtB) {
            uint256 intermediate = FullMath.mulDiv(uint256(sqrtP), uint256(sqrtB), Q96);
            uint256 liquidity0 = FullMath.mulDiv(amount0, intermediate, uint256(sqrtB) - sqrtP);
            uint256 liquidity1 = FullMath.mulDiv(amount1, Q96, uint256(sqrtP) - sqrtA);
            liquidity = liquidity0 < liquidity1 ? liquidity0 : liquidity1;
        } else {
            liquidity = FullMath.mulDiv(amount1, Q96, uint256(sqrtB) - sqrtA);
        }
        if (liquidity > type(uint128).max) revert InvalidConfiguration();
        return uint128(liquidity);
    }

    function _approve(address token, address spender, uint256 amount) internal {
        (bool ok, bytes memory data) = token.call(abi.encodeWithSignature("approve(address,uint256)", spender, 0));
        if (!ok || (data.length != 0 && !abi.decode(data,(bool)))) revert TokenTransferFailed();
        (ok, data) = token.call(abi.encodeWithSignature("approve(address,uint256)", spender, amount));
        if (!ok || (data.length != 0 && !abi.decode(data,(bool)))) revert TokenTransferFailed();
    }

    function _decimals(address token) internal view returns (uint8 d) { (bool ok, bytes memory data) = token.staticcall(abi.encodeWithSignature("decimals()")); if (!ok || data.length < 32) revert InvalidConfiguration(); d = abi.decode(data,(uint8)); }
    function _floorToSpacing(int24 tick, int24 spacing) internal pure returns (int24) { int24 compressed = tick / spacing; if (tick < 0 && tick % spacing != 0) compressed--; return compressed * spacing; }
    function _ceilToSpacing(int24 tick, int24 spacing) internal pure returns (int24) { int24 f = _floorToSpacing(tick, spacing); return f == tick ? tick : f + spacing; }
}
