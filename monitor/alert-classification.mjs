export function severityFor(eventName) {
  if (["OriginBlockOutOfOrder", "HedgeFailed", "VaultLocked", "EmergencyExit", "ExposureReportFailed", "CallbackNotConfigured"].includes(eventName)) return "ERROR";
  if (["CooldownSuppressed", "HysteresisSuppressed", "HedgeExpired", "CircuitBreakerSet", "CircuitBreakerSuppressed", "CallbackIgnoredLocked"].includes(eventName)) return "WARN";
  return "INFO";
}

export function classifySuppression({ event, deviationBps = 0, thresholdBps = 0, exitThresholdBps = 0, lastTriggerBlock = 0, nextAllowedBlock = 0, originBlock = 0 }) {
  if (event === "CooldownSuppressed") {
    return {
      kind: "cooldown",
      severity: "WARN",
      active: originBlock < nextAllowedBlock,
      aboveTriggerThreshold: deviationBps >= thresholdBps,
      retryAtBlock: nextAllowedBlock,
      lastTriggerBlock
    };
  }
  if (event === "HysteresisSuppressed") {
    return {
      kind: "hysteresis",
      severity: "WARN",
      active: deviationBps > exitThresholdBps,
      aboveExitBand: deviationBps > exitThresholdBps,
      exitThresholdBps
    };
  }
  return { kind: "other", severity: severityFor(event) };
}
