// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {AbstractCallback} from "../../lib/reactive-lib-omni/src/base/AbstractCallback.sol";
import {IPayable} from "../../lib/reactive-lib-omni/src/interfaces/IPayable.sol";
import {IERC20} from "../../lib/openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "../../lib/openzeppelin-contracts/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "../../lib/openzeppelin-contracts/contracts/token/ERC20/utils/SafeERC20.sol";
import {FullMath} from "../QuantumShield.sol";

interface IHedgeAdapter {
    function adjustHedge(
        int256 targetPositionX18,
        uint256 referencePriceX18,
        uint256 maxSlippageBps,
        uint256 deadline
    ) external returns (int256 executedPositionX18);
}

interface ISwapRouter02 {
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

contract MockHedgeAdapter is IHedgeAdapter {
    address public owner;
    address public controller;
    int256 public positionX18;
    uint256 public lastReferencePriceX18;

    event ControllerSet(address indexed controller);
    event HedgeAdjusted(int256 oldPositionX18, int256 newPositionX18, uint256 referencePriceX18);

    error NotOwner();
    error NotController();
    error ZeroAddress();

    constructor() {
        owner = msg.sender;
    }

    function setController(address controller_) external {
        if (msg.sender != owner) revert NotOwner();
        if (controller_ == address(0)) revert ZeroAddress();
        controller = controller_;
        emit ControllerSet(controller_);
    }

    function adjustHedge(int256 targetPositionX18, uint256 referencePriceX18, uint256, uint256)
        external
        override
        returns (int256 executedPositionX18)
    {
        if (msg.sender != controller) revert NotController();
        int256 oldPosition = positionX18;
        positionX18 = targetPositionX18;
        lastReferencePriceX18 = referencePriceX18;
        emit HedgeAdjusted(oldPosition, targetPositionX18, referencePriceX18);
        return targetPositionX18;
    }
}

contract UniswapV3SpotHedgeAdapter is IHedgeAdapter {
    using SafeERC20 for IERC20;

    uint256 public constant BPS = 10_000;
    uint256 public constant MAX_SLIPPAGE_BPS = 1_000;

    ISwapRouter02 public immutable router;
    IERC20 public immutable token0;
    IERC20 public immutable token1;
    uint24 public immutable poolFee;
    uint8 public immutable token0Decimals;
    uint8 public immutable token1Decimals;
    uint256 public immutable token0Scale;
    uint256 public immutable token1Scale;

    address public owner;
    address public controller;
    int256 public positionX18;
    int256 public positionBaseRaw;

    event ControllerSet(address indexed controller);
    event HedgeSwap(
        bool indexed baseToQuote,
        uint256 amountIn,
        uint256 amountOut,
        uint256 amountOutMinimum,
        uint256 referencePriceX18
    );
    event HedgePositionSet(int256 oldPositionX18, int256 newPositionX18);
    event TokenRescued(address indexed token, address indexed recipient, uint256 amount);

    error NotOwner();
    error NotController();
    error InvalidConfiguration();
    error InvalidSlippage();
    error Expired();
    error InsufficientOutput();
    error UnsupportedDecimals();
    error ZeroAddress();

    constructor(address router_, address token0_, address token1_, uint24 poolFee_) {
        if (router_ == address(0) || token0_ == address(0) || token1_ == address(0) || token0_ == token1_ || poolFee_ != 3000) {
            revert InvalidConfiguration();
        }
        uint8 decimals0 = IERC20Metadata(token0_).decimals();
        uint8 decimals1 = IERC20Metadata(token1_).decimals();
        if (decimals0 > 18 || decimals1 > 18) revert UnsupportedDecimals();
        router = ISwapRouter02(router_);
        token0 = IERC20(token0_);
        token1 = IERC20(token1_);
        poolFee = poolFee_;
        token0Decimals = decimals0;
        token1Decimals = decimals1;
        token0Scale = 10 ** decimals0;
        token1Scale = 10 ** decimals1;
        owner = msg.sender;
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    modifier onlyController() {
        if (msg.sender != controller) revert NotController();
        _;
    }

    function setController(address controller_) external onlyOwner {
        if (controller_ == address(0)) revert ZeroAddress();
        controller = controller_;
        emit ControllerSet(controller_);
    }

    function adjustHedge(
        int256 targetPositionX18,
        uint256 referencePriceX18,
        uint256 maxSlippageBps,
        uint256 deadline
    ) external override onlyController returns (int256 executedPositionX18) {
        if (referencePriceX18 == 0) revert InvalidConfiguration();
        if (maxSlippageBps > MAX_SLIPPAGE_BPS) revert InvalidSlippage();
        if (deadline < block.timestamp) revert Expired();

        int256 targetBaseRaw = _notionalToBaseRaw(targetPositionX18, referencePriceX18);
        int256 deltaBaseRaw = targetBaseRaw - positionBaseRaw;
        int256 oldPosition = _baseToNotional(positionBaseRaw, referencePriceX18);
        if (deltaBaseRaw == 0) {
            positionX18 = oldPosition;
            return oldPosition;
        }

        uint256 amountIn;
        uint256 amountOutMinimum;
        bool zeroForOne = deltaBaseRaw < 0;
        if (zeroForOne) {
            amountIn = _abs(deltaBaseRaw);
            uint256 expectedQuoteX18 = FullMath.mulDiv(amountIn, referencePriceX18, token0Scale);
            uint256 expectedQuoteRaw = FullMath.mulDiv(expectedQuoteX18, token1Scale, 1e18);
            amountOutMinimum = FullMath.mulDiv(expectedQuoteRaw, BPS - maxSlippageBps, BPS);
            if (amountIn == 0 || amountOutMinimum == 0 || amountIn > token0.balanceOf(address(this)) || amountIn > uint256(type(int256).max)) revert InsufficientOutput();
            if (positionBaseRaw < type(int256).min + int256(amountIn)) revert InvalidConfiguration();

            uint256 inputBalanceBefore = token0.balanceOf(address(this));
            uint256 outputBalanceBefore = token1.balanceOf(address(this));
            token0.forceApprove(address(router), amountIn);
            bytes[] memory calls = new bytes[](1);
            calls[0] = abi.encodeCall(ISwapRouter02.exactInputSingle, (ISwapRouter02.ExactInputSingleParams({
                tokenIn: address(token0),
                tokenOut: address(token1),
                fee: poolFee,
                recipient: address(this),
                amountIn: amountIn,
                amountOutMinimum: amountOutMinimum,
                sqrtPriceLimitX96: 0
            })));
            bytes[] memory results = router.multicall(deadline, calls);
            token0.forceApprove(address(router), 0);
            uint256 amountOut = abi.decode(results[0], (uint256));
            uint256 inputBalanceAfter = token0.balanceOf(address(this));
            uint256 outputBalanceAfter = token1.balanceOf(address(this));
            if (amountOut < amountOutMinimum || inputBalanceAfter > inputBalanceBefore || outputBalanceAfter < outputBalanceBefore) revert InsufficientOutput();
            uint256 amountInSpent = inputBalanceBefore - inputBalanceAfter;
            uint256 quoteReceived = outputBalanceAfter - outputBalanceBefore;
            if (amountInSpent == 0 || amountInSpent > amountIn || amountInSpent > uint256(type(int256).max) || quoteReceived < amountOutMinimum) revert InsufficientOutput();
            positionBaseRaw -= int256(amountInSpent);
            emit HedgeSwap(true, amountInSpent, quoteReceived, amountOutMinimum, referencePriceX18);
        } else {
            amountIn = FullMath.mulDiv(uint256(deltaBaseRaw), referencePriceX18, token0Scale);
            amountIn = FullMath.mulDiv(amountIn, token1Scale, 1e18);
            amountOutMinimum = FullMath.mulDiv(uint256(deltaBaseRaw), BPS - maxSlippageBps, BPS);
            if (amountIn == 0 || amountOutMinimum == 0 || amountIn > token1.balanceOf(address(this))) revert InsufficientOutput();

            uint256 outputBalanceBefore = token0.balanceOf(address(this));
            token1.forceApprove(address(router), amountIn);
            bytes[] memory calls = new bytes[](1);
            calls[0] = abi.encodeCall(ISwapRouter02.exactInputSingle, (ISwapRouter02.ExactInputSingleParams({
                tokenIn: address(token1),
                tokenOut: address(token0),
                fee: poolFee,
                recipient: address(this),
                amountIn: amountIn,
                amountOutMinimum: amountOutMinimum,
                sqrtPriceLimitX96: 0
            })));
            bytes[] memory results = router.multicall(deadline, calls);
            token1.forceApprove(address(router), 0);
            uint256 amountOut = abi.decode(results[0], (uint256));
            uint256 outputBalanceAfter = token0.balanceOf(address(this));
            if (amountOut < amountOutMinimum || outputBalanceAfter < outputBalanceBefore) revert InsufficientOutput();
            uint256 baseReceived = outputBalanceAfter - outputBalanceBefore;
            if (baseReceived < amountOutMinimum || baseReceived > uint256(type(int256).max) || positionBaseRaw > type(int256).max - int256(baseReceived)) revert InsufficientOutput();
            positionBaseRaw += int256(baseReceived);
            emit HedgeSwap(false, amountIn, baseReceived, amountOutMinimum, referencePriceX18);
        }

        int256 newPosition = _baseToNotional(positionBaseRaw, referencePriceX18);
        positionX18 = newPosition;
        emit HedgePositionSet(oldPosition, newPosition);
        return newPosition;
    }

    function _notionalToBaseRaw(int256 notionalX18, uint256 priceX18) internal view returns (int256) {
        uint256 absolute = _abs(notionalX18);
        uint256 baseRaw = FullMath.mulDiv(absolute, token0Scale, priceX18);
        if (baseRaw > uint256(type(int256).max)) revert InvalidConfiguration();
        return notionalX18 < 0 ? -int256(baseRaw) : int256(baseRaw);
    }

    function _baseToNotional(int256 baseRaw, uint256 priceX18) internal view returns (int256) {
        uint256 absolute = _abs(baseRaw);
        uint256 value = FullMath.mulDiv(absolute, priceX18, token0Scale);
        if (value > uint256(type(int256).max)) revert InvalidConfiguration();
        return baseRaw < 0 ? -int256(value) : int256(value);
    }

    function _abs(int256 value) internal pure returns (uint256) {
        return value < 0 ? uint256(-(value + 1)) + 1 : uint256(value);
    }

    function rescueToken(address token_, address recipient_, uint256 amount_) external onlyOwner {
        if (recipient_ == address(0)) revert ZeroAddress();
        if ((token_ == address(token0) || token_ == address(token1)) && positionBaseRaw != 0) revert InvalidConfiguration();
        IERC20(token_).safeTransfer(recipient_, amount_);
        emit TokenRescued(token_, recipient_, amount_);
    }

}

contract BaseDeltaHedgeVault is AbstractCallback {
    enum HedgeStatus { NONE, EXECUTED, FAILED, EXPIRED }

    struct HedgeOrder {
        uint256 nonce;
        int256 targetDeltaX18;
        int256 executedHedgeX18;
        uint256 referencePriceX18;
        uint64 deadline;
        HedgeStatus status;
    }

    address public immutable callbackProxy;
    address public immutable reactiveSender;
    address public owner;
    IHedgeAdapter public immutable adapter;
    uint256 public immutable maxSlippageBps;
    uint256 public lastNonce;
    int256 public currentHedgeX18;

    mapping(uint256 => HedgeOrder) public orders;

    event HedgeSignalAccepted(uint256 indexed nonce, int256 targetDeltaX18, uint256 referencePriceX18, uint256 deadline);
    event HedgeExecuted(uint256 indexed nonce, int256 targetHedgeX18, int256 executedHedgeX18);
    event HedgeFailed(uint256 indexed nonce, bytes reason);
    event HedgeExpired(uint256 indexed nonce);
    event OwnerChanged(address indexed oldOwner, address indexed newOwner);

    error NotOwner();
    error Replay();
    error InvalidConfiguration();
    error DeadlinePassed();
    error CannotExpire();

    constructor(address callbackProxy_, address reactiveSender_, address adapter_, uint256 maxSlippageBps_)
        payable
        AbstractCallback(IPayable(payable(callbackProxy_)), reactiveSender_)
    {
        if (callbackProxy_ == address(0) || reactiveSender_ == address(0) || adapter_ == address(0) || maxSlippageBps_ > 1_000) {
            revert InvalidConfiguration();
        }
        callbackProxy = callbackProxy_;
        reactiveSender = reactiveSender_;
        adapter = IHedgeAdapter(adapter_);
        maxSlippageBps = maxSlippageBps_;
        owner = msg.sender;
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    function onHedgeSignal(
        address reactiveSender_,
        uint256 nonce_,
        int256 targetDeltaX18_,
        uint256 referencePriceX18_,
        uint256 deadline_
    ) external onlyServiceProvider onlyCallbackSender(reactiveSender_) {
        if (nonce_ <= lastNonce) revert Replay();
        if (referencePriceX18_ == 0 || deadline_ > type(uint64).max || targetDeltaX18_ == type(int256).min) revert InvalidConfiguration();
        lastNonce = nonce_;

        HedgeOrder storage order = orders[nonce_];
        order.nonce = nonce_;
        order.targetDeltaX18 = targetDeltaX18_;
        order.referencePriceX18 = referencePriceX18_;
        order.deadline = uint64(deadline_);
        emit HedgeSignalAccepted(nonce_, targetDeltaX18_, referencePriceX18_, deadline_);
        if (deadline_ < block.timestamp) {
            order.status = HedgeStatus.EXPIRED;
            emit HedgeExpired(nonce_);
            return;
        }

        int256 targetHedge = -targetDeltaX18_;
        try adapter.adjustHedge(targetHedge, referencePriceX18_, maxSlippageBps, deadline_) returns (int256 executedPosition) {
            order.executedHedgeX18 = executedPosition;
            order.status = HedgeStatus.EXECUTED;
            currentHedgeX18 = executedPosition;
            emit HedgeExecuted(nonce_, targetHedge, executedPosition);
        } catch (bytes memory reason) {
            order.status = HedgeStatus.FAILED;
            emit HedgeFailed(nonce_, reason);
        }
    }

    function expire(uint256 nonce_) external onlyOwner {
        HedgeOrder storage order = orders[nonce_];
        if (order.status != HedgeStatus.FAILED || block.timestamp <= order.deadline) revert CannotExpire();
        order.status = HedgeStatus.EXPIRED;
        emit HedgeExpired(nonce_);
    }

    function setOwner(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert InvalidConfiguration();
        emit OwnerChanged(owner, newOwner);
        owner = newOwner;
    }
}
