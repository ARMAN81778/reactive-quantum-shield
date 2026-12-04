import test from "node:test";
import assert from "node:assert/strict";
import { classifySuppression, severityFor } from "./alert-classification.mjs";

test("critical destination and ordering events are ERROR", () => {
  assert.equal(severityFor("OriginBlockOutOfOrder"), "ERROR");
  assert.equal(severityFor("HedgeFailed"), "ERROR");
  assert.equal(severityFor("VaultLocked"), "ERROR");
  assert.equal(severityFor("EmergencyExit"), "ERROR");
  assert.equal(severityFor("ExposureReportFailed"), "ERROR");
});

test("suppression and breaker events are WARN", () => {
  assert.equal(severityFor("CooldownSuppressed"), "WARN");
  assert.equal(severityFor("HysteresisSuppressed"), "WARN");
  assert.equal(severityFor("CircuitBreakerSet"), "WARN");
  assert.equal(severityFor("CircuitBreakerSuppressed"), "WARN");
});

test("cooldown suppression reports retry block and threshold state", () => {
  const result = classifySuppression({
    event: "CooldownSuppressed",
    deviationBps: 620,
    thresholdBps: 500,
    lastTriggerBlock: 100,
    nextAllowedBlock: 103,
    originBlock: 101
  });
  assert.deepEqual(result, {
    kind: "cooldown",
    severity: "WARN",
    active: true,
    aboveTriggerThreshold: true,
    retryAtBlock: 103,
    lastTriggerBlock: 100
  });
});

test("hysteresis is active only while deviation remains above exit band", () => {
  const result = classifySuppression({
    event: "HysteresisSuppressed",
    deviationBps: 150,
    exitThresholdBps: 100
  });
  assert.equal(result.kind, "hysteresis");
  assert.equal(result.active, true);
  assert.equal(result.aboveExitBand, true);
});
