import { Contract, Interface, JsonRpcProvider, isAddress } from "ethers";
import { severityFor } from "./alert-classification.mjs";

const env = process.env;

function integerEnv(name, fallback, minimum = 1, maximum = Number.MAX_SAFE_INTEGER) {
  const parsed = Number(env[name] ?? fallback);
  if (!Number.isSafeInteger(parsed)) return fallback;
  return Math.min(maximum, Math.max(minimum, parsed));
}

const required = ["REACTIVE_RPC", "REACTIVE_ADDRESS"];
for (const key of required) {
  if (!env[key]) {
    console.error(JSON.stringify({ type: "monitor_config_error", missing: key }));
    process.exit(1);
  }
}

const POLL_MS = integerEnv("POLL_MS", 500, 100, 60_000);
const BACKFILL_BLOCKS = integerEnv("BACKFILL_BLOCKS", 20, 0);
const STALE_BLOCKS = integerEnv("STALE_BLOCKS", 5, 1);
const MAX_BLOCK_RANGE = integerEnv("MAX_BLOCK_RANGE", 1000, 1, 100_000);
const WEBHOOK_CONCURRENCY = integerEnv("WEBHOOK_CONCURRENCY", 4, 1, 32);
const MAX_WEBHOOK_QUEUE = integerEnv("MAX_WEBHOOK_QUEUE", 5000, 100);
const ERROR_REPEAT_MS = integerEnv("ERROR_REPEAT_MS", 15000, 1000);
const WEBHOOK = env.ALERT_WEBHOOK_URL;

const reactiveProvider = new JsonRpcProvider(env.REACTIVE_RPC);
const unichainProvider = env.UNICHAIN_RPC ? new JsonRpcProvider(env.UNICHAIN_RPC) : null;
const baseProvider = env.BASE_RPC ? new JsonRpcProvider(env.BASE_RPC) : null;

const reactiveAbi = [
  "event ObservationRecorded(uint256 indexed nonce,uint256 indexed sourceChain,uint256 originBlock,uint256 priceX18,uint256 twapX18,uint256 velocityBpsPerBlock,int24 tick)",
  "event ShieldTriggered(uint256 indexed nonce,uint256 indexed sourceChain,uint8 indexed reason,uint256 spotX18,uint256 twapX18,int24 tick)",
  "event HedgeCallbackRequested(uint256 indexed nonce,address indexed hedgeVault,int256 targetDeltaX18,uint256 deadline)",
  "event CooldownSuppressed(uint256 indexed sourceChain,uint256 originBlock,uint256 lastTriggerBlock,uint256 nextAllowedBlock,uint256 deviationBps,uint256 velocityBpsPerBlock)",
  "event HysteresisSuppressed(uint256 indexed sourceChain,uint256 originBlock,uint256 deviationBps,uint256 exitThresholdBps)",
  "event HysteresisRearmed(uint256 indexed sourceChain,uint256 originBlock)",
  "event OriginBlockOutOfOrder(uint256 indexed sourceChain,uint256 originBlock,uint256 previousOriginBlock)",
  "event CircuitBreakerSet(bool locked)",
  "event CircuitBreakerSuppressed(uint256 indexed sourceChain,uint256 originBlock)",
  "event CallbackNotConfigured(uint256 indexed sourceChain,uint256 indexed nonce,uint8 reason)",
  "function sources(uint8) view returns (uint256 lastPriceX18,uint256 lastOriginBlock,uint256 rollingWeightedPrice,uint256 rollingDurationBlocks,uint256 lastTriggerBlock,uint256 lastVelocityBpsPerBlock,uint8 observationCount,uint8 observationHead,bool initialized,bool armed)"
];
const vaultAbi = [
  "event NFTDeposited(uint256 indexed tokenId,address indexed from,uint128 liquidity)",
  "event LiquidityWithdrawn(uint256 indexed tokenId,uint128 liquidity,uint256 amount0,uint256 amount1,bool toxic)",
  "event PositionReminted(uint256 indexed oldTokenId,uint256 indexed newTokenId,int24 tickLower,int24 tickUpper,uint128 liquidity)",
  "event RebalanceSwap(bool indexed zeroForOne,uint256 amountIn,uint256 amountOut,uint256 amountOutMinimum)",
  "event ExposureReported(uint256 signalNonce,int256 deltaX18,uint256 priceX18,uint256 deadline)",
  "event ExposureReportFailed(uint256 indexed signalNonce,bytes reason)",
  "event VaultLocked(uint256 indexed nonce,uint256 indexed tokenId)",
  "event CallbackIgnoredLocked(uint256 indexed nonce,uint8 reason)",
  "event VaultUnlocked()",
  "event EmergencyExit(uint256 indexed tokenId,uint128 liquidity,uint256 amount0,uint256 amount1)",
  "event NFTWithdrawn(uint256 indexed tokenId,address indexed recipient)"
];
const hedgeAbi = [
  "event HedgeSignalAccepted(uint256 indexed nonce,int256 targetDeltaX18,uint256 referencePriceX18,uint256 deadline)",
  "event HedgeExecuted(uint256 indexed nonce,int256 targetHedgeX18,int256 executedHedgeX18)",
  "event HedgeFailed(uint256 indexed nonce,bytes reason)",
  "event HedgeExpired(uint256 indexed nonce)"
];
const adapterAbi = [
  "event HedgeSwap(bool indexed baseToQuote,uint256 amountIn,uint256 amountOut,uint256 amountOutMinimum,uint256 referencePriceX18)",
  "event HedgePositionSet(int256 oldPositionX18,int256 newPositionX18)"
];

const reactiveInterface = new Interface(reactiveAbi);
const vaultInterface = new Interface(vaultAbi);
const hedgeInterface = new Interface(hedgeAbi);
const adapterInterface = new Interface(adapterAbi);
const sourcesReader = new Contract(env.REACTIVE_ADDRESS, reactiveAbi, reactiveProvider);

function asJson(value) {
  if (typeof value === "bigint") return value.toString();
  if (Array.isArray(value)) return value.map(asJson);
  if (value && typeof value === "object") {
    const output = {};
    for (const [key, item] of Object.entries(value)) {
      if (!/^\d+$/.test(key)) output[key] = asJson(item);
    }
    return output;
  }
  return value;
}

function eventTopics(iface) {
  return iface.fragments
    .filter((fragment) => fragment.type === "event")
    .map((fragment) => fragment.topicHash);
}

function validAddress(name, value) {
  if (!value) return false;
  if (!isAddress(value)) {
    console.error(JSON.stringify({ type: "monitor_config_error", field: name, value }));
    return false;
  }
  return true;
}

const addresses = {
  reactive: env.REACTIVE_ADDRESS,
  unichainVault: env.UNICHAIN_VAULT_ADDRESS,
  baseHedgeVault: env.BASE_HEDGE_VAULT_ADDRESS,
  baseHedgeAdapter: env.BASE_HEDGE_ADAPTER_ADDRESS
};
for (const [name, value] of Object.entries(addresses)) {
  if (value && !validAddress(name, value)) process.exit(1);
}

const streams = [
  {
    name: "reactive",
    provider: reactiveProvider,
    address: addresses.reactive,
    iface: reactiveInterface,
    topics: eventTopics(reactiveInterface),
    lastBlock: null
  }
];
if (unichainProvider && addresses.unichainVault) {
  streams.push({
    name: "unichain-vault",
    provider: unichainProvider,
    address: addresses.unichainVault,
    iface: vaultInterface,
    topics: eventTopics(vaultInterface),
    lastBlock: null
  });
}
if (baseProvider && addresses.baseHedgeVault) {
  streams.push({
    name: "base-hedge-vault",
    provider: baseProvider,
    address: addresses.baseHedgeVault,
    iface: hedgeInterface,
    topics: eventTopics(hedgeInterface),
    lastBlock: null
  });
}
if (baseProvider && addresses.baseHedgeAdapter) {
  streams.push({
    name: "base-hedge-adapter",
    provider: baseProvider,
    address: addresses.baseHedgeAdapter,
    iface: adapterInterface,
    topics: eventTopics(adapterInterface),
    lastBlock: null
  });
}

const seen = new Set();
const webhookQueue = [];
const rateLimits = new Map();
const freshnessState = new Map();
let activeWebhookWorkers = 0;
let running = true;

function rateLimited(key, intervalMs) {
  const now = Date.now();
  const previous = rateLimits.get(key) ?? 0;
  if (now - previous < intervalMs) return true;
  rateLimits.set(key, now);
  return false;
}

function pumpWebhookQueue() {
  while (activeWebhookWorkers < WEBHOOK_CONCURRENCY && webhookQueue.length > 0) {
    const item = webhookQueue.shift();
    activeWebhookWorkers++;
    fetch(WEBHOOK, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: item.line,
      signal: AbortSignal.timeout(5000)
    }).then((response) => {
      if (!response.ok) {
        console.error(JSON.stringify({ type: "webhook_error", status: response.status }));
      }
    }).catch((error) => {
      console.error(JSON.stringify({ type: "webhook_error", message: String(error) }));
    }).finally(() => {
      activeWebhookWorkers--;
      pumpWebhookQueue();
    });
  }
}

function queueWebhook(line, severity) {
  if (!WEBHOOK || severity === "INFO") return;
  if (webhookQueue.length >= MAX_WEBHOOK_QUEUE) {
    const warnIndex = webhookQueue.findIndex((entry) => entry.severity === "WARN");
    if (warnIndex >= 0) webhookQueue.splice(warnIndex, 1);
    else if (severity !== "ERROR") return;
    else webhookQueue.shift();
  }
  webhookQueue.push({ line, severity });
  pumpWebhookQueue();
}

function emitAlert(alert) {
  const severity = alert.severity ?? "INFO";
  const line = JSON.stringify(asJson({
    ts: new Date().toISOString(),
    ...alert,
    severity
  }));
  console.log(line);
  queueWebhook(line, severity);
}

function emitRateLimited(key, alert) {
  if (rateLimited(key, ERROR_REPEAT_MS)) return;
  emitAlert(alert);
}

function parseAndEmit(stream, log) {
  const key = `${stream.name}:${log.transactionHash}:${log.index}`;
  if (seen.has(key)) return;
  seen.add(key);
  if (seen.size > 20000) seen.delete(seen.values().next().value);

  let parsed;
  try {
    parsed = stream.iface.parseLog(log);
  } catch {
    return;
  }
  if (!parsed) return;

  const args = {};
  for (let index = 0; index < parsed.fragment.inputs.length; index++) {
    const input = parsed.fragment.inputs[index];
    args[input.name || String(index)] = parsed.args[index];
  }

  emitAlert({
    type: "contract_event",
    severity: severityFor(parsed.name),
    stream: stream.name,
    event: parsed.name,
    blockNumber: log.blockNumber,
    txHash: log.transactionHash,
    logIndex: log.index,
    args
  });
}

async function pollStream(stream) {
  const latest = await stream.provider.getBlockNumber();
  if (stream.lastBlock === null) {
    stream.lastBlock = Math.max(0, latest - BACKFILL_BLOCKS);
  }
  if (latest <= stream.lastBlock) return;

  let fromBlock = stream.lastBlock + 1;
  while (fromBlock <= latest) {
    const toBlock = Math.min(latest, fromBlock + MAX_BLOCK_RANGE - 1);
    const logs = await stream.provider.getLogs({
      address: stream.address,
      fromBlock,
      toBlock,
      topics: [stream.topics]
    });
    logs.sort((left, right) => left.blockNumber - right.blockNumber || left.index - right.index);
    for (const log of logs) parseAndEmit(stream, log);
    stream.lastBlock = toBlock;
    fromBlock = toBlock + 1;
  }
}

async function checkSourceFreshness(index, sourceChain, sourceName, provider, limit) {
  if (!provider) return;
  try {
    const [state, currentBlock] = await Promise.all([
      sourcesReader.sources(index),
      provider.getBlockNumber()
    ]);
    const initialized = Boolean(state.initialized);
    const lastOriginBlock = Number(state.lastOriginBlock);
    const lagBlocks = initialized ? currentBlock - lastOriginBlock : 0;
    const stale = initialized && lagBlocks > limit;
    const wasStale = freshnessState.get(index) ?? false;
    if (stale && !wasStale) {
      emitAlert({
        type: "source_stale",
        severity: "ERROR",
        sourceChain,
        sourceName,
        currentBlock,
        lastOriginBlock,
        lagBlocks,
        staleAfterBlocks: limit
      });
    }
    freshnessState.set(index, stale);
  } catch (error) {
    emitRateLimited(`freshness:${index}`, {
      type: "rpc_error",
      severity: "ERROR",
      sourceName,
      message: String(error)
    });
  }
}

async function checkFreshness() {
  await Promise.all([
    checkSourceFreshness(0, 1301, "unichain-sepolia", unichainProvider, integerEnv("UNICHAIN_STALE_BLOCKS", STALE_BLOCKS, 1)),
    checkSourceFreshness(1, 84532, "base-sepolia", baseProvider, integerEnv("BASE_STALE_BLOCKS", STALE_BLOCKS, 1))
  ]);
}

async function cycle() {
  await Promise.all(streams.map(async (stream) => {
    try {
      await pollStream(stream);
    } catch (error) {
      emitRateLimited(`poll:${stream.name}`, {
        type: "rpc_error",
        severity: "ERROR",
        stream: stream.name,
        message: String(error)
      });
    }
  }));
  await checkFreshness();
}

function stop() {
  running = false;
}
process.on("SIGINT", stop);
process.on("SIGTERM", stop);

emitAlert({
  type: "monitor_started",
  severity: "INFO",
  pollMs: POLL_MS,
  maxBlockRange: MAX_BLOCK_RANGE,
  streams: streams.map((stream) => stream.name)
});

let nextCycleAt = Date.now();
while (running) {
  await cycle();
  nextCycleAt += POLL_MS;
  const delay = Math.max(0, nextCycleAt - Date.now());
  if (delay > 0 && running) await new Promise((resolve) => setTimeout(resolve, delay));
  if (Date.now() - nextCycleAt > POLL_MS * 4) nextCycleAt = Date.now();
}
