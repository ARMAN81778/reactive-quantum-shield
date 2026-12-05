# Reactive Quantum Shield

Reactive Quantum Shield is a production-oriented, event-driven liquidity protection and cross-chain hedging system built for Reactive Omni. It continuously observes concentrated-liquidity market activity across Unichain Sepolia and Base Sepolia, evaluates risk in the Reactive execution layer, and coordinates autonomous protection on multiple destination chains.

The system combines origin-block-based TWAP analysis, toxic-move detection, hysteresis, adaptive cooldowns, real Uniswap V3-compatible execution, NFT position lifecycle management, cross-chain callback authentication, and a live operational monitoring layer.

## Executive Overview

```text
Unichain V3 Pool ───────┐
                        ├──> Reactive Omni / Lasna
Base V3 Pool ───────────┘          │
                                   ├── Dual-chain subscriptions
                                   ├── Origin-block TWAP
                                   ├── Jump and velocity analysis
                                   ├── Hysteresis and cooldown control
                                   ├── Toxic-move circuit breaker
                                   └── Authenticated callback dispatch
                                      │                    │
                                      v                    v
                         RealUnichainLiquidityVault   BaseDeltaHedgeVault
                                      │                    │
                         NFT position protection        Hedge lifecycle
                         liquidity withdrawal           slippage control
                         token rebalancing              deadline control
                         range reminting                │
                         exposure reporting             v
                                                   UniswapV3SpotHedgeAdapter
                                                            │
                                                            v
                                                   SwapRouter02 execution

Destination RPCs ───> Live Monitor ───> JSONL logs + optional webhook alerts
```

## Core Strengths

### Reactive, Event-Driven Risk Response

The system reacts directly to concentrated-liquidity `Swap` events instead of relying on delayed periodic jobs. The same Reactive contract monitors both the Unichain and Base pools, enabling preemptive protection when risk is detected on either source.

### Origin-Block-Based Market Measurements

TWAP weighting and velocity calculations use the source event's origin block. This keeps measurements stable when Reactive notifications arrive in batches or with uneven processing delays and avoids contaminating market analysis with execution-layer timing variance.

### O(1) Rolling TWAP Engine

Each source uses an independent ring-buffer accumulator. New observations update the weighted price and duration in constant time, while the oldest segment is removed directly through a circular index. The implementation avoids a full historical scan on every event and supports configurable windows up to 32 observations.

### Multi-Layer Trigger Protection

The decision engine combines several independent controls:

- Normal deviation threshold for meaningful divergence from the rolling reference.
- Toxic jump threshold for immediate response to abrupt price movement.
- Origin-block velocity threshold for detecting unusually fast moves.
- Hysteresis exit band to prevent trigger oscillation.
- Origin-block cooldown to prevent repetitive non-toxic callbacks.
- Circuit breaker for stopping source processing after a toxic event.

Toxic jumps and excessive velocity bypass ordinary rate limiting so the most dangerous conditions receive immediate priority.

### Full-Precision Arithmetic

Price conversion, notional calculations, slippage boundaries, liquidity math, and decimal normalization use overflow-safe `FullMath.mulDiv` operations. The system supports assets with different decimal configurations, including common WETH/USDC combinations.

## Smart Contract Architecture

### `QuantumShieldReactive`

The Reactive controller is the central risk engine.

Capabilities:

- Subscribes to Unichain and Base concentrated-liquidity pools.
- Validates the canonical Uniswap V3 `Swap` event layout.
- Maintains isolated state for each monitored source.
- Converts `sqrtPriceX96` into normalized `priceX18` values.
- Computes rolling TWAP in constant time.
- Computes jump and origin-block velocity.
- Applies hysteresis and cooldown independently per source.
- Detects toxic jumps and high-velocity events.
- Dispatches authenticated Unichain protection callbacks.
- Dispatches authenticated Base hedge callbacks.
- Processes exposure reports from the real Unichain vault.
- Supports a hard circuit breaker with complete state reset.
- Replaces vault subscriptions cleanly with `SYSTEM.unsubscribe` and `SYSTEM.subscribe`.
- Emits detailed operational events for every important state transition.
- Prevents stale or out-of-order origin observations from mutating state.
- Avoids dispatching callbacks before a destination vault is configured.

### `RealUnichainLiquidityVault`

The real Unichain destination manages an actual Uniswap V3 NFT position.

Capabilities:

- Accepts and validates NFT positions through `IERC721Receiver`.
- Supports both direct owner deposits and internal Position Manager mint callbacks.
- Validates token pair, fee tier, tick range, and nonzero liquidity.
- Reads live position state from `NonfungiblePositionManager`.
- Calculates liquidity-backed token amounts from current pool price.
- Withdraws liquidity and collects fees in a controlled callback flow.
- Rebalances token inventories through SwapRouter02.
- Burns the old position and mints a new range around the current market tick.
- Applies configurable slippage protection to liquidity removal and reminting.
- Locks the vault on toxic signals and preserves an emergency recovery path.
- Supports manual emergency exit without losing the NFT.
- Allows safe NFT withdrawal after liquidity and owed amounts reach zero.
- Reports quote-denominated base exposure to the Reactive controller.
- Uses independent exposure-report failure handling so reporting failures do not erase successful position operations.
- Supports owner-controlled unlock and token recovery boundaries.
- Provides detailed events for deposits, withdrawals, swaps, remints, exposure, locks, exits, and recovery.

### `BaseDeltaHedgeVault`

The Base destination provides an independently observable hedge lifecycle.

Capabilities:

- Authenticates the official callback proxy and Reactive sender.
- Enforces monotonic nonce-based replay protection.
- Records every received hedge signal.
- Handles `EXECUTED`, `FAILED`, and `EXPIRED` lifecycle states.
- Preserves failure reasons for operational diagnosis.
- Treats expired callbacks as explicit lifecycle outcomes instead of silent failures.
- Tracks the latest executed hedge position.
- Supports owner-controlled expiry resolution and ownership transfer.
- Isolates destination execution failures from the Reactive source state.

### `UniswapV3SpotHedgeAdapter`

The adapter connects the hedge vault to a real SwapRouter02-compatible venue.

Capabilities:

- Executes `exactInputSingle` through router `multicall` with an explicit deadline.
- Enforces the configured fee tier of 3000.
- Supports WETH/USDC-style decimal asymmetry.
- Converts signed quote-denominated notional into base-token raw units.
- Maintains signed real base-token inventory exposure.
- Revalues existing exposure against each new reference price.
- Calculates minimum output using full-precision arithmetic.
- Enforces maximum slippage boundaries.
- Validates input balances before execution.
- Measures balance deltas before and after the swap.
- Verifies actual input spent and actual output received.
- Resets router approvals after successful execution.
- Supports controlled token rescue when no active hedge position exists.
- Emits transparent swap and position events.

### `MockHedgeAdapter`

A deterministic adapter is included for fast unit testing of hedge lifecycle logic without moving real tokens or calling a router.

## Risk-Control Flow

For every valid source event, the Reactive engine performs the following sequence:

1. Validates source chain, monitored pool, topic, and event data length.
2. Rejects origin blocks that are older than or equal to the latest accepted block.
3. Converts the source price into normalized fixed-point form.
4. Updates the source-specific rolling accumulator.
5. Computes jump, velocity, TWAP deviation, and observation metadata.
6. Applies toxic jump and high-velocity rules.
7. Applies normal threshold, cooldown, and hysteresis rules.
8. Emits a detailed observation or suppression event.
9. Dispatches authenticated callbacks when a valid trigger is produced.
10. Updates source arming and trigger state atomically.

This structure makes normal suppression, toxic escalation, rearming, stale data, and out-of-order data independently observable.

## Operational Events

### Reactive Controller

```text
ObservationRecorded
ShieldTriggered
HedgeCallbackRequested
CooldownSuppressed
HysteresisSuppressed
HysteresisRearmed
OriginBlockOutOfOrder
CircuitBreakerSet
CircuitBreakerSuppressed
CallbackNotConfigured
```

### Real Unichain Vault

```text
NFTDeposited
LiquidityWithdrawn
PositionReminted
RebalanceSwap
ExposureReported
ExposureReportFailed
VaultLocked
CallbackIgnoredLocked
EmergencyExit
VaultUnlocked
NFTWithdrawn
```

### Base Hedge System

```text
HedgeSignalAccepted
HedgeExecuted
HedgeFailed
HedgeExpired
HedgeSwap
HedgePositionSet
```

## Security Model

The system applies layered authentication and state protection:

- Reactive callbacks require the official service provider.
- Destination contracts require the exact configured Reactive sender.
- Callback nonces are monotonic and replay protected.
- Hedge operations enforce deadlines and slippage limits.
- NFT deposits validate the sender, Position Manager, tokens, fee, range, and liquidity.
- Router allowances are limited to the current operation and reset after execution.
- Toxic signals lock the real Unichain vault instead of attempting an ordinary rebalance.
- Circuit-breaker reset is restricted to the owner or configured vault.
- Exposure reporting is separated from position execution through a failure-isolated path.
- NFT withdrawal requires a locked vault and zero liquidity and owed amounts.
- Arbitrary token recovery is protected by owner access and active-position checks.
- Out-of-order origin observations cannot mutate TWAP, velocity, or trigger state.
- Callback destinations cannot be used before they are configured.

## Live Monitoring

`monitor/live-monitor.mjs` provides a low-latency operational view across Reactive, Unichain, and Base RPC endpoints.

Capabilities:

- Polls multiple chains concurrently.
- Uses topic-filtered JSON-RPC log queries.
- Supports bounded log ranges for RPC compatibility.
- Performs configurable startup backfill.
- Maintains independent cursors per stream.
- Deduplicates logs using stream, transaction hash, and log index.
- Decodes Reactive, vault, hedge, and adapter events.
- Reads source state through `sources(0)` and `sources(1)`.
- Detects source freshness lag by origin block.
- Produces structured JSONL output.
- Assigns `INFO`, `WARN`, and `ERROR` severities.
- Sends important alerts to an optional webhook.
- Uses a concurrent webhook queue so slow alert endpoints do not block log ingestion.
- Rate-limits repeated RPC failures.
- Supports configurable queue capacity and webhook concurrency.
- Handles graceful shutdown signals.

Example:

```bash
cd monitor
npm install

REACTIVE_RPC=https://... REACTIVE_ADDRESS=0x... UNICHAIN_RPC=https://... UNICHAIN_VAULT_ADDRESS=0x... BASE_RPC=https://... BASE_HEDGE_VAULT_ADDRESS=0x... BASE_HEDGE_ADAPTER_ADDRESS=0x... POLL_MS=500 BACKFILL_BLOCKS=20 STALE_BLOCKS=5 ALERT_WEBHOOK_URL=https://... node live-monitor.mjs
```

## Deployment Workflow

The repository includes a complete multi-chain deployment workflow:

```text
ResolvePool
    ↓
DeployReactive
    ↓
DeployUnichainVault
    ↓
DeployBaseHedge
    ↓
ConfigureReactive
    ↓
DepositPosition
    ↓
SyncExposure
    ↓
Fund adapter inventory
    ↓
Start live monitor
```

Available scripts:

```text
script/ResolvePool.s.sol
script/DeployReactive.s.sol
script/DeployUnichainVault.s.sol
script/DeployBaseHedge.s.sol
script/ConfigureReactive.s.sol
script/DepositPosition.s.sol
script/SyncExposure.s.sol
script/DeployFullSystem.s.sol
```

`ResolvePool.s.sol` validates the fee-3000 pool, token pair, initialized state, and active liquidity before deployment proceeds.

## Network Configuration

```text
Reactive SYSTEM:             0x8888888888888888888888888888888888888888
Unichain Sepolia chain ID:   1301
Base Sepolia chain ID:       84532
Unichain callback proxy:     0x775c9B990ADe401060B78D0e98684eEf8d2466C1
Base callback proxy:         0x476F44b11F5C942c58f4c8E3d0300E5710743585
Fee tier:                    3000
```

## Validation

The current implementation has been validated with:

```bash
forge build
forge test -vvv

cd monitor
npm test
node --check live-monitor.mjs
node --check alert-classification.mjs
```

Validation status:

```text
Foundry build:       successful
Foundry tests:       17 passed (6.85ms)
Node monitor tests:  4 passed
Node syntax checks:  successful
```

The test suite covers:

- Dual-source event processing.
- Origin-block ordering protection.
- Rolling-window eviction and wraparound.
- Circuit-breaker activation and reset.
- Callback authentication and replay protection.
- Missing destination configuration.
- Toxic lock behavior.
- Hedge execution and expiration.
- Decimal normalization for WETH/USDC-style assets.
- Reference-price revaluation.
- Router execution and failure handling.
- Real vault acceptance of Position Manager mint callbacks.
- Monitor severity and suppression classification.

## Live Simulation & Latency Benchmarks (Every Second Counts)

To mirror real-world Layer-2 block production rates on Unichain and Base, end-to-end execution was benchmarked using `anvil --block-time 1` and `node monitor/local-demo.mjs` across 5 market shock scenarios:

### Measured End-to-End Latency (`--block-time 1`)

| Metric | Measured Performance | Traditional Polling Keeper |
| :--- | :--- | :--- |
| **Average Reaction Latency** | **`223 ms`** (`0.223s`) | `15,000 ms – 30,000 ms` |
| **Minimum Reaction Latency** | **`201 ms`** (`0.201s`) | `~12,000 ms` |
| **Maximum Reaction Latency** | **`246 ms`** (`0.246s`) | `> 30,000 ms` |
| **Foundry Suite Execution (17 Tests)** | **`6.85 ms`** | N/A |

### Scenario Execution Summary

1. **Baseline & Moderate Drift (`+4%`):** Observation recorded in `O(1)` TWAP buffer; suppressed cleanly without unnecessary gas expenditure.
2. **Threshold Deviation (`+8%`):** `ShieldTriggered` dispatched immediately (`246 ms` latency); vault automatically shifted liquidity ticks from `[-600, 600]` to `[-300, 900]` (`77,450 gas`).
3. **Cooldown Suppression (`+8.5%`):** Subsequent non-toxic event suppressed cleanly by origin-block cooldown.
4. **Toxic Flash Jump (`+20%`):** Bypassed cooldown, activated `CircuitBreakerSet(true)`, and locked the vault (`36,898 gas`) to protect LP capital against extreme volatility.

## Repository Layout

```text
src/QuantumShield.sol
src/advanced/BaseDeltaHedgeVault.sol
src/advanced/RealUnichainLiquidityVault.sol
script/
test/QuantumShield.t.sol
monitor/live-monitor.mjs
monitor/alert-classification.mjs
monitor/alert-classification.test.mjs
.env.example
foundry.toml
remappings.txt
```

## Design Summary

Reactive Quantum Shield unifies fast event processing, precise fixed-point arithmetic, robust source-state management, authenticated cross-chain callbacks, real NFT liquidity operations, real router-based hedging, and production-style monitoring in one coherent architecture.

Its strongest property is composability: every layer has a focused responsibility, every critical state transition is observable, and every destination action is independently authenticated, bounded, and testable.
Step | Network | Action | Contract | Transaction |
|---|---|---|---|---|
| ConfigureReactive | Reactive Lasna | .setVault(address) | `0x874a26f4166a54846305bcafddb6a266e05dc480` | [0xa840383a...](https://lasna.reactscan.net/tx/0xa840383ad421d6c9034687acf55466285562e73b4d4acb10b66ea38029eae81d) |
| ConfigureReactive | Reactive Lasna | .setHedgeVault(address) | `0x874a26f4166a54846305bcafddb6a266e05dc480` | [0x2cfe6b2f...](https://lasna.reactscan.net/tx/0x2cfe6b2f640008318638b370810f612097d67e3a95fc1abddc9b7bc463907db6) |
| DeployBaseHedge | Base Sepolia | Deploy UniswapV3SpotHedgeAdapter | `0x874a26f4166a54846305bcafddb6a266e05dc480` | [0x72fb26a5...](https://sepolia.basescan.org/tx/0x72fb26a52e58ffe32ca32f20c88fe55ad042cf5f1ccefcc13b8042614905e400) |
| DeployBaseHedge | Base Sepolia | Deploy BaseDeltaHedgeVault | `0xdf361e82a343ed29f5b89ea936a20a2770b1e8aa` | [0xf31ff5a0...](https://sepolia.basescan.org/tx/0xf31ff5a08236341995a19724ced37f326e94eda79cb5fc523ff30d3591c1eacd) |
| DeployBaseHedge | Base Sepolia | UniswapV3SpotHedgeAdapter.setController(address) | `0x874a26f4166a54846305bcafddb6a266e05dc480` | [0x50b2169e...](https://sepolia.basescan.org/tx/0x50b2169e28bbcac97f4545f6f022d3c169b4afb3b3ecfba183ed1e409922af70) |
| DeployReactive | Reactive Lasna | Deploy QuantumShieldReactive | `0x874a26f4166a54846305bcafddb6a266e05dc480` | [0x5a825c09...](https://lasna.reactscan.net/tx/0x5a825c095c57cf02055723ba4b475bbd1388f0d59b3adc01f1cbfaff9750e786) |
| DeployUnichainVault | Unichain Sepolia | Deploy RealUnichainLiquidityVault | `0x874a26f4166a54846305bcafddb6a266e05dc480` | [0x0451a778...](https://sepolia.uniscan.xyz/tx/0x0451a7784649ea0cc2906e756ffa8ac897385bfa56973d83d06435a7fa6a2e2f) |
