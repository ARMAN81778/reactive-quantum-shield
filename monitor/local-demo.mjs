import { readFileSync } from "node:fs";
import { performance } from "node:perf_hooks";
import { ContractFactory, Contract, JsonRpcProvider, JsonRpcSigner, ZeroAddress, formatUnits, parseUnits } from "ethers";

const RPC = process.env.LOCAL_RPC || "http://127.0.0.1:8545";
const SYSTEM = "0x8888888888888888888888888888888888888888";
const CALLBACK_PROXY = "0x775c9B990ADe401060B78D0e98684eEf8d2466C1";
const Q96 = 2n ** 96n;

const provider = new JsonRpcProvider(RPC, undefined, { staticNetwork: true });

function artifact(file, name) {
  const url = new URL(`../out/${file}/${name}.json`, import.meta.url);
  let json;
  try { json = JSON.parse(readFileSync(url, "utf8")); }
  catch { throw new Error(`Missing ${url.pathname}. Run "forge build" in the project root first.`); }
  return { abi: json.abi, bytecode: json.bytecode.object };
}

async function deploy(signer, file, name, ...args) {
  const { abi, bytecode } = artifact(file, name);
  const c = await new ContractFactory(abi, bytecode, signer).deploy(...args);
  await c.waitForDeployment();
  return c;
}

const sqrtFor = (p) => (BigInt(Math.round(Math.sqrt(p) * 1e12)) * Q96) / 10n ** 12n;
const tickFor = (p) => Math.floor(Math.log(p) / Math.log(1.0001));
const ms = (v) => `${v.toFixed(0)} ms`;

async function impersonate(address) {
  await provider.send("anvil_impersonateAccount", [address]);
  await provider.send("anvil_setBalance", [address, "0x56BC75E2D63100000"]);
  return new JsonRpcSigner(provider, address);
}

async function main() {
  try { await provider.getBlockNumber(); }
  catch { throw new Error(`Cannot reach ${RPC}. Start "anvil" in another terminal.`); }

  const deployer = await provider.getSigner(0);
  const me = await deployer.getAddress();

  console.log("== Setup ==");
  await provider.send("anvil_setCode", [SYSTEM, "0x60206000f3"]);
  const usdt = await deploy(deployer, "MockUSDT.sol", "MockUSDT");
  await (await usdt.mint(me, parseUnits("10000", 6))).wait();
  const pool = await deploy(deployer, "QuantumShield.sol", "ConcentratedPoolMock", Q96, 1_000_000n, 0);
  const reactive = await deploy(deployer, "QuantumShield.sol", "QuantumShieldReactive",
    pool.target, pool.target, ZeroAddress, 500, 1500, 1000, 8, 3, 100);
  const vault = await deploy(deployer, "QuantumShield.sol", "UnichainLiquidityVault",
    CALLBACK_PROXY, reactive.target, -600, 600);
  await (await reactive.setVault(vault.target)).wait();

  console.log(`USDT (mock)  ${usdt.target}   balance of deployer: ${formatUnits(await usdt.balanceOf(me), 6)} USDT`);
  console.log(`Pool (mock)  ${pool.target}`);
  console.log(`Reactive     ${reactive.target}`);
  console.log(`Vault        ${vault.target}   range [${await vault.tickLower()}, ${await vault.tickUpper()}]`);

  const systemSigner = await impersonate(SYSTEM);
  const proxySigner = await impersonate(CALLBACK_PROXY);

  const rows = [];
  let price = 1.0;

  async function step(label, newPrice) {
    price = newPrice;
    const t0 = performance.now();
    const swapRc = await (await pool.swap(-1_000_000n, 1_000_000n, sqrtFor(price), tickFor(price))).wait();
    const t1 = performance.now();

    const l = swapRc.logs[0];
    const record = {
      chainId: 1301, contractAddress: pool.target,
      topic0: BigInt(l.topics[0]), topic1: BigInt(l.topics[1]), topic2: BigInt(l.topics[2]), topic3: 0n,
      data: l.data, blockNumber: swapRc.blockNumber, opCode: 0xa3,
      blockHash: BigInt(swapRc.blockHash), txHash: BigInt(swapRc.hash), logIndex: l.index,
    };
    const reactRc = await (await reactive.connect(systemSigner).react(record)).wait();
    const t2 = performance.now();

    let shield = null;
    for (const log of reactRc.logs) {
      let parsed; try { parsed = reactive.interface.parseLog(log); } catch { continue; }
      if (!parsed) continue;
      if (parsed.name === "ShieldTriggered") shield = parsed.args;
    }

    let cbRc = null, t3 = t2;
    if (shield) {
      cbRc = await (await vault.connect(proxySigner).onShieldSignal(
        reactive.target, shield.nonce, shield.spotX18, shield.twapX18, shield.reason, shield.tick)).wait();
      t3 = performance.now();
    }

    rows.push({
      step: label,
      price: price.toFixed(4),
      result: shield ? (shield.reason === 2n ? "TOXIC -> vault locked" : "DEVIATION -> range shifted") : "observed, no action",
      "swap tx": ms(t1 - t0),
      "react tx": ms(t2 - t1),
      "callback tx": shield ? ms(t3 - t2) : "-",
      "total": shield ? ms(t3 - t0) : "-",
      blocks: `${swapRc.blockNumber} -> ${reactRc.blockNumber}${cbRc ? " -> " + cbRc.blockNumber : ""}`,
      "gas react": reactRc.gasUsed.toString(),
      "gas callback": cbRc ? cbRc.gasUsed.toString() : "-",
      _total: shield ? t3 - t0 : null, _react: t2 - t1, _cb: shield ? t3 - t2 : null,
    });
    return shield;
  }

  console.log("\n== Replaying swaps ==");
  await step("warm-up 1", 1.0);
  await step("warm-up 2", 1.001);
  price = 1.001;
  for (let i = 1; i <= 8; i++) {
    const hit = await step(`drift ${i} (+4%)`, price * 1.04);
    if (hit) break;
  }
  await step("flash jump (+20%)", price * 1.2);

  console.log("");
  console.table(rows.map(({ _total, _react, _cb, ...r }) => r));

  const hits = rows.filter((r) => r._total !== null);
  if (hits.length) {
    const avg = (a) => a.reduce((x, y) => x + y, 0) / a.length;
    console.log(`Reaction (swap sent -> vault updated), ${hits.length} triggers: ` +
      `avg ${ms(avg(hits.map((r) => r._total)))}, min ${ms(Math.min(...hits.map((r) => r._total)))}, ` +
      `max ${ms(Math.max(...hits.map((r) => r._total)))}`);
  }
  console.log(`Vault now: locked=${await vault.locked()}  rebalances=${await vault.rebalanceCount()}  ` +
    `range [${await vault.tickLower()}, ${await vault.tickUpper()}]  circuitBreaker=${await reactive.circuitBreaker()}`);
  console.log("\nNote: these timings are for a local chain. Anvil mines instantly unless you start it with");
  console.log("--block-time N; real latency on Reactive/Unichain depends on their block times and relay delay.");
}

main().catch((e) => { console.error("\nError:", e.message); process.exit(1); });
