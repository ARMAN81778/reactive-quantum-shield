// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {AbstractReactive} from "../lib/reactive-lib-omni/src/base/AbstractReactive.sol";
import {AbstractCallback} from "../lib/reactive-lib-omni/src/base/AbstractCallback.sol";
import {IPayable} from "../lib/reactive-lib-omni/src/interfaces/IPayable.sol";
import {IReactive} from "../lib/reactive-lib-omni/src/interfaces/IReactive.sol";
import {ISystemContract} from "../lib/reactive-lib-omni/src/interfaces/ISystemContract.sol";

library FullMath {
    function mulDiv(uint256 a, uint256 b, uint256 denominator) internal pure returns (uint256 result) {
        unchecked {
            uint256 prod0;
            uint256 prod1;
            assembly {
                let mm := mulmod(a, b, not(0))
                prod0 := mul(a, b)
                prod1 := sub(sub(mm, prod0), lt(mm, prod0))
            }
            if (prod1 == 0) return prod0 / denominator;
            require(denominator > prod1, "FullMath: overflow");
            uint256 remainder;
            assembly {
                remainder := mulmod(a, b, denominator)
                prod1 := sub(prod1, gt(remainder, prod0))
                prod0 := sub(prod0, remainder)
            }
            uint256 twos = denominator & (~denominator + 1);
            assembly {
                denominator := div(denominator, twos)
                prod0 := div(prod0, twos)
                twos := add(div(sub(0, twos), twos), 1)
            }
            prod0 |= prod1 * twos;
            uint256 inverse = (3 * denominator) ^ 2;
            inverse *= 2 - denominator * inverse;
            inverse *= 2 - denominator * inverse;
            inverse *= 2 - denominator * inverse;
            inverse *= 2 - denominator * inverse;
            inverse *= 2 - denominator * inverse;
            inverse *= 2 - denominator * inverse;
            result = prod0 * inverse;
        }
    }
}

library TickMathQ96 {
    uint256 internal constant Q192 = uint256(1) << 192;

    function sqrtPriceX96ToPriceX18(uint160 sqrtPriceX96) internal pure returns (uint256) {
        return FullMath.mulDiv(uint256(sqrtPriceX96), uint256(sqrtPriceX96) * 1e18, Q192);
    }

    function absDiff(uint256 a, uint256 b) internal pure returns (uint256) {
        return a >= b ? a - b : b - a;
    }
}

contract QuantumShieldReactive is AbstractReactive {
    bytes32 public constant SWAP_TOPIC = keccak256("Swap(address,address,int256,int256,uint160,uint128,int24)");
    bytes32 public constant EXPOSURE_TOPIC = keccak256("ExposureReported(uint256,int256,uint256,uint256)");
    uint256 public constant ORIGIN_CHAIN = 1301;
    uint256 public constant BASE_CHAIN = 84532;
    uint256 public constant DESTINATION_CHAIN = 1301;
    uint256 public constant HEDGE_CHAIN = 84532;
    uint64 public constant SHIELD_CALLBACK_GAS = 1_800_000;
    uint64 public constant HEDGE_CALLBACK_GAS = 600_000;
    bytes4 internal constant SHIELD_CALLBACK_SELECTOR = bytes4(keccak256("onShieldSignal(address,uint256,uint256,uint256,uint8,int24)"));
    bytes4 internal constant HEDGE_CALLBACK_SELECTOR = bytes4(keccak256("onHedgeSignal(address,uint256,int256,uint256,uint256)"));
    uint256 public constant BPS = 10_000;

    struct Observation {
        uint256 priceX18;
        uint64 segmentTime;
        uint256 segmentContribution;
    }

    struct SourceState {
        uint256 lastPriceX18;
        uint256 lastOriginBlock;
        uint256 rollingWeightedPrice;
        uint256 rollingDurationBlocks;
        uint256 lastTriggerBlock;
        uint256 lastVelocityBpsPerBlock;
        uint8 observationCount;
        uint8 observationHead;
        bool initialized;
        bool armed;
    }

    address public immutable pool;
    address public immutable basePool;
    address public vault;
    address public hedgeVault;
    address public immutable owner;
    uint256 public immutable deviationThresholdBps;
    uint256 public immutable toxicJumpThresholdBps;
    uint256 public immutable velocityThresholdBpsPerBlock;
    uint256 public immutable cooldownBlocks;
    uint256 public immutable hysteresisExitBps;
    uint8 public immutable windowSize;

    mapping(uint8 => SourceState) public sources;
    mapping(uint8 => Observation[32]) internal observations;
    uint256 public nonce;
    bool public circuitBreaker;

    event ObservationRecorded(uint256 indexed nonce, uint256 indexed sourceChain, uint256 originBlock, uint256 priceX18, uint256 twapX18, uint256 velocityBpsPerBlock, int24 tick);
    event ShieldTriggered(uint256 indexed nonce, uint256 indexed sourceChain, uint8 indexed reason, uint256 spotX18, uint256 twapX18, int24 tick);
    event CircuitBreakerSet(bool locked);
    event CircuitBreakerSuppressed(uint256 indexed sourceChain, uint256 originBlock);
    event HedgeCallbackRequested(uint256 indexed nonce, address indexed hedgeVault, int256 targetDeltaX18, uint256 deadline);
    event HysteresisRearmed(uint256 indexed sourceChain, uint256 originBlock);
    event CooldownSuppressed(uint256 indexed sourceChain, uint256 originBlock, uint256 lastTriggerBlock, uint256 nextAllowedBlock, uint256 deviationBps, uint256 velocityBpsPerBlock);
    event HysteresisSuppressed(uint256 indexed sourceChain, uint256 originBlock, uint256 deviationBps, uint256 exitThresholdBps);
    event OriginBlockOutOfOrder(uint256 indexed sourceChain, uint256 originBlock, uint256 previousOriginBlock);
    event CallbackNotConfigured(uint256 indexed sourceChain, uint256 indexed nonce, uint8 reason);

    error InvalidConfiguration();
    error InvalidLog();
    error UnauthorizedCircuitBreakerControl();

    constructor(
        address pool_,
        address basePool_,
        address vault_,
        uint256 deviationThresholdBps_,
        uint256 toxicJumpThresholdBps_,
        uint256 velocityThresholdBpsPerBlock_,
        uint8 windowSize_,
        uint256 cooldownBlocks_,
        uint256 hysteresisExitBps_
    ) payable AbstractReactive() {
        if (pool_ == address(0) || basePool_ == address(0) || windowSize_ < 2 || windowSize_ > 32 || hysteresisExitBps_ >= deviationThresholdBps_) {
            revert InvalidConfiguration();
        }
        pool = pool_;
        basePool = basePool_;
        vault = vault_;
        owner = msg.sender;
        deviationThresholdBps = deviationThresholdBps_;
        toxicJumpThresholdBps = toxicJumpThresholdBps_;
        velocityThresholdBpsPerBlock = velocityThresholdBpsPerBlock_;
        cooldownBlocks = cooldownBlocks_;
        hysteresisExitBps = hysteresisExitBps_;
        windowSize = windowSize_;
        SYSTEM.subscribe(ORIGIN_CHAIN, pool_, uint256(SWAP_TOPIC), REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        SYSTEM.subscribe(BASE_CHAIN, basePool_, uint256(SWAP_TOPIC), REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        if (vault_ != address(0)) {
            SYSTEM.subscribe(ORIGIN_CHAIN, vault_, uint256(EXPOSURE_TOPIC), REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        }
    }

    function react(IReactive.LogRecord calldata log_) external override onlySystem {
        if (log_.topic0 == uint256(EXPOSURE_TOPIC)) {
            _handleExposure(log_);
            return;
        }
        uint8 source = _sourceFor(log_);
        if (log_.data.length != 160) revert InvalidLog();
        if (circuitBreaker) {
            emit CircuitBreakerSuppressed(log_.chainId, log_.blockNumber);
            return;
        }
        (, , uint160 sqrtPriceX96,, int24 tick) = abi.decode(log_.data, (int256, int256, uint160, uint128, int24));

        uint256 spot = TickMathQ96.sqrtPriceX96ToPriceX18(sqrtPriceX96);
        SourceState storage state = sources[source];
        if (state.initialized && log_.blockNumber <= state.lastOriginBlock) {
            emit OriginBlockOutOfOrder(log_.chainId, log_.blockNumber, state.lastOriginBlock);
            return;
        }
        uint256 twap = _rollingTwap(source, spot, log_.blockNumber);
        uint256 previous = state.initialized ? state.lastPriceX18 : spot;
        uint256 blockDelta = state.initialized && log_.blockNumber > state.lastOriginBlock
            ? log_.blockNumber - state.lastOriginBlock : 1;
        uint256 jump = previous == 0 ? 0 : FullMath.mulDiv(TickMathQ96.absDiff(spot, previous), BPS, previous);
        uint256 velocity = previous == 0 ? 0 : jump / blockDelta;
        uint256 deviation = twap == 0 ? 0 : FullMath.mulDiv(TickMathQ96.absDiff(spot, twap), BPS, twap);

        _record(source, spot, log_.blockNumber);
        uint256 currentNonce = ++nonce;
        state.lastVelocityBpsPerBlock = velocity;
        emit ObservationRecorded(currentNonce, log_.chainId, log_.blockNumber, spot, twap, velocity, tick);

        uint8 reason;
        if (jump >= toxicJumpThresholdBps || velocity >= velocityThresholdBpsPerBlock) {
            reason = 2;
            circuitBreaker = true;
            emit CircuitBreakerSet(true);
        } else if (state.armed && deviation >= deviationThresholdBps && _canTrigger(state, log_.blockNumber)) {
            reason = 1;
        } else {
            if (!state.armed && twap != 0 && deviation <= hysteresisExitBps) {
                state.armed = true;
                emit HysteresisRearmed(log_.chainId, log_.blockNumber);
            } else if (state.armed && deviation >= deviationThresholdBps) {
                uint256 nextAllowedBlock = state.lastTriggerBlock > type(uint256).max - cooldownBlocks
                    ? type(uint256).max
                    : state.lastTriggerBlock + cooldownBlocks;
                emit CooldownSuppressed(
                    log_.chainId,
                    log_.blockNumber,
                    state.lastTriggerBlock,
                    nextAllowedBlock,
                    deviation,
                    velocity
                );
            } else if (!state.armed && deviation > hysteresisExitBps) {
                emit HysteresisSuppressed(log_.chainId, log_.blockNumber, deviation, hysteresisExitBps);
            }
            return;
        }

        if (vault == address(0)) {
            emit CallbackNotConfigured(log_.chainId, currentNonce, reason);
            return;
        }
        state.armed = false;
        state.lastTriggerBlock = log_.blockNumber;
        bytes memory payload = abi.encodeWithSelector(
            SHIELD_CALLBACK_SELECTOR,
            address(0), currentNonce, spot, twap, reason, tick
        );
        SYSTEM.requestCallbackV_1_0(ISystemContract.CallbackConfiguration_V_1_0({
            chainId: DESTINATION_CHAIN,
            recipient: vault,
            gasLimit: SHIELD_CALLBACK_GAS,
            payload: payload
        }));
        emit ShieldTriggered(currentNonce, log_.chainId, reason, spot, twap, tick);

    }

    function _handleExposure(IReactive.LogRecord calldata log_) internal {
        if (log_.chainId != ORIGIN_CHAIN || log_.contractAddress != vault || log_.data.length != 128) revert InvalidLog();
        if (hedgeVault == address(0)) return;
        (, int256 deltaX18, uint256 priceX18, uint256 deadline) = abi.decode(log_.data, (uint256, int256, uint256, uint256));
        if (priceX18 == 0 || deadline <= block.timestamp || deltaX18 == type(int256).min) revert InvalidLog();
        uint256 signalNonce = ++nonce;
        bytes memory payload = abi.encodeWithSelector(HEDGE_CALLBACK_SELECTOR, address(0), signalNonce, deltaX18, priceX18, deadline);
        SYSTEM.requestCallbackV_1_0(ISystemContract.CallbackConfiguration_V_1_0({chainId:HEDGE_CHAIN,recipient:hedgeVault,gasLimit:HEDGE_CALLBACK_GAS,payload:payload}));
        emit HedgeCallbackRequested(signalNonce, hedgeVault, deltaX18, deadline);
    }

    function _sourceFor(IReactive.LogRecord calldata log_) internal view returns (uint8) {
        if (log_.topic0 != uint256(SWAP_TOPIC)) revert InvalidLog();
        if (log_.chainId == ORIGIN_CHAIN && log_.contractAddress == pool) return 0;
        if (log_.chainId == BASE_CHAIN && log_.contractAddress == basePool) return 1;
        revert InvalidLog();
    }

    function _rollingTwap(uint8 source, uint256 currentPrice, uint256 originBlock) internal view returns (uint256) {
        SourceState storage state = sources[source];
        if (!state.initialized) return currentPrice;
        uint256 previousIndex = state.observationHead == 0
            ? uint256(windowSize) - 1
            : uint256(state.observationHead) - 1;
        Observation storage previous = observations[source][previousIndex];
        uint256 elapsed = originBlock - state.lastOriginBlock;
        uint256 weighted = state.rollingWeightedPrice;
        uint256 duration = state.rollingDurationBlocks;
        if (state.observationCount == windowSize) {
            Observation storage evicted = observations[source][state.observationHead];
            weighted -= evicted.segmentContribution;
            duration -= evicted.segmentTime;
        }
        weighted += previous.priceX18 * elapsed;
        duration += elapsed;
        return duration == 0 ? currentPrice : weighted / duration;
    }

    function _record(uint8 source, uint256 priceX18, uint256 originBlock) internal {
        if (originBlock > type(uint64).max) revert InvalidLog();
        SourceState storage state = sources[source];
        uint256 segmentContribution;
        uint64 segmentTime;
        if (state.initialized) {
            uint256 previousIndex = state.observationHead == 0
                ? uint256(windowSize) - 1
                : uint256(state.observationHead) - 1;
            Observation storage previous = observations[source][previousIndex];
            uint256 elapsed = originBlock - state.lastOriginBlock;
            if (elapsed > type(uint64).max) revert InvalidLog();
            segmentTime = uint64(elapsed);
            segmentContribution = previous.priceX18 * elapsed;
        }
        if (state.observationCount == windowSize) {
            Observation storage evicted = observations[source][state.observationHead];
            state.rollingWeightedPrice -= evicted.segmentContribution;
            state.rollingDurationBlocks -= evicted.segmentTime;
        }
        state.rollingWeightedPrice += segmentContribution;
        state.rollingDurationBlocks += segmentTime;
        observations[source][state.observationHead] = Observation(priceX18, segmentTime, segmentContribution);
        state.observationHead = state.observationHead + 1 == windowSize ? 0 : state.observationHead + 1;
        if (state.observationCount < windowSize) state.observationCount++;
        state.lastPriceX18 = priceX18;
        state.lastOriginBlock = originBlock;
        if (!state.initialized) {
            state.initialized = true;
            state.armed = true;
        }
    }

    function _canTrigger(SourceState storage state, uint256 originBlock) internal view returns (bool) {
        return cooldownBlocks == 0 || (originBlock >= state.lastTriggerBlock && originBlock - state.lastTriggerBlock >= cooldownBlocks);
    }

    function setCircuitBreaker(bool locked) external {
        if (msg.sender != owner && msg.sender != vault) revert UnauthorizedCircuitBreakerControl();
        if (circuitBreaker && !locked) {
            for (uint8 source; source < 2; source++) {
                SourceState storage state = sources[source];
                state.lastPriceX18 = 0;
                state.lastOriginBlock = 0;
                state.rollingWeightedPrice = 0;
                state.rollingDurationBlocks = 0;
                state.lastTriggerBlock = 0;
                state.lastVelocityBpsPerBlock = 0;
                state.observationCount = 0;
                state.observationHead = 0;
                state.initialized = false;
                state.armed = false;
            }
        }
        circuitBreaker = locked;
        emit CircuitBreakerSet(locked);
    }

    function setVault(address vault_) external {
        require(msg.sender == owner, "only owner");
        require(vault_ != address(0), "zero vault");
        if (vault != address(0) && vault != vault_) {
            SYSTEM.unsubscribe(ORIGIN_CHAIN, vault, uint256(EXPOSURE_TOPIC), REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        }
        vault = vault_;
        SYSTEM.subscribe(ORIGIN_CHAIN, vault_, uint256(EXPOSURE_TOPIC), REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
    }

    function setHedgeVault(address hedgeVault_) external {
        require(msg.sender == owner, "only owner");
        hedgeVault = hedgeVault_;
    }
}

interface IShieldCallback {
    function onShieldSignal(address reactiveSender, uint256 nonce, uint256 spotX18, uint256 twapX18, uint8 reason, int24 tick) external;
}

contract UnichainLiquidityVault is AbstractCallback, IShieldCallback {
    address public immutable callbackProxy;
    address public immutable reactiveSender;
    address public owner;
    int24 public tickLower;
    int24 public tickUpper;
    bool public active = true;
    bool public locked;
    uint256 public lastNonce;
    uint256 public rebalanceCount;

    event ShieldCallbackAccepted(uint256 indexed nonce, uint8 indexed reason, uint256 spotX18, uint256 twapX18, int24 tick);
    event RangeRebalanced(uint256 indexed nonce, int24 oldLower, int24 oldUpper, int24 newLower, int24 newUpper);
    event VaultLocked(uint256 indexed nonce, uint8 reason);
    event VaultUnlocked();

    error NotOwner();
    error NotCallbackProxy();
    error NotReactiveSender();
    error Replay();
    error InvalidRange();
    error InvalidReason();

    constructor(address callbackProxy_, address reactiveSender_, int24 lower_, int24 upper_)
        payable
        AbstractCallback(IPayable(payable(callbackProxy_)), reactiveSender_)
    {
        if (callbackProxy_ == address(0) || reactiveSender_ == address(0) || lower_ >= upper_) revert InvalidRange();
        callbackProxy = callbackProxy_;
        reactiveSender = reactiveSender_;
        owner = msg.sender;
        tickLower = lower_;
        tickUpper = upper_;
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    function onShieldSignal(address reactiveSender_, uint256 nonce_, uint256 spotX18, uint256 twapX18, uint8 reason_, int24 tick_)
        external
        override
        onlyServiceProvider
        onlyCallbackSender(reactiveSender_)
    {
        if (nonce_ <= lastNonce) revert Replay();
        if (reason_ != 1 && reason_ != 2) revert InvalidReason();
        lastNonce = nonce_;
        emit ShieldCallbackAccepted(nonce_, reason_, spotX18, twapX18, tick_);

        if (reason_ == 2) {
            locked = true;
            active = false;
            emit VaultLocked(nonce_, reason_);
            return;
        }
        if (locked) return;
        int24 oldLower = tickLower;
        int24 oldUpper = tickUpper;
        int256 width = int256(oldUpper) - int256(oldLower);
        int256 shift = tick_ > oldUpper ? width / 4 : tick_ < oldLower ? -(width / 4) : int256(0);
        int256 newLower = int256(oldLower) + shift;
        int256 newUpper = int256(oldUpper) + shift;
        if (newLower < type(int24).min || newUpper > type(int24).max) revert InvalidRange();
        tickLower = int24(newLower);
        tickUpper = int24(newUpper);
        rebalanceCount++;
        emit RangeRebalanced(nonce_, oldLower, oldUpper, tickLower, tickUpper);
    }

    function unlock() external onlyOwner {
        locked = false;
        active = true;
        emit VaultUnlocked();
    }

    function setOwner(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert InvalidRange();
        owner = newOwner;
    }
}

contract ConcentratedPoolMock {
    bytes32 public constant SWAP_TOPIC = keccak256("Swap(address,address,int256,int256,uint160,uint128,int24)");
    bytes32 public constant EXPOSURE_TOPIC = keccak256("ExposureReported(uint256,int256,uint256,uint256)");
    uint160 public sqrtPriceX96;
    uint128 public liquidity;
    int24 public tick;

    event Swap(address indexed sender, address indexed recipient, int256 amount0, int256 amount1, uint160 sqrtPriceX96, uint128 liquidity, int24 tick);

    constructor(uint160 sqrtPriceX96_, uint128 liquidity_, int24 tick_) {
        sqrtPriceX96 = sqrtPriceX96_;
        liquidity = liquidity_;
        tick = tick_;
    }

    function swap(int256 amount0, int256 amount1, uint160 newSqrtPriceX96, int24 newTick) external {
        sqrtPriceX96 = newSqrtPriceX96;
        tick = newTick;
        emit Swap(msg.sender, msg.sender, amount0, amount1, newSqrtPriceX96, liquidity, newTick);
    }
}
