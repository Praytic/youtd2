// The supplied factory and sink are local mocks in this pilot.
// A delayed mock sink checks its signal before recording a result.
const POLICY_VERSION = 1;
const HEALTH_COUNTERS = ["slow_frames", "retry_count"];
const MAX_COUNTER = 1_000_000;

export function createDiagnosticsGate(loadMockSink) {
  let granted = false;
  let epoch = 0;
  let sink;
  let active;

  function updateGrant(choice) {
    const enabled = choice?.policyVersion === POLICY_VERSION && choice?.granted === true;
    if (granted === enabled) return;
    granted = enabled;
    if (!enabled) {
      epoch += 1;
      const revoked = active;
      active = undefined;
      sink = undefined;
      revoked?.controller.abort();
    }
  }

  async function sendHealth(counters) {
    if (!granted || active) return false;
    const payload = {};
    for (const key of HEALTH_COUNTERS) {
      const value = counters?.[key];
      if (Number.isSafeInteger(value) && value >= 0 && value <= MAX_COUNTER) {
        payload[key] = value;
      }
    }
    if (Object.keys(payload).length === 0) return false;

    const request = { epoch, controller: new AbortController() };
    active = request;
    try {
      const { signal } = request.controller;
      const readySink = sink ?? (await loadMockSink(signal));
      if (!granted || request.epoch !== epoch) return false;
      sink = readySink;
      await readySink(payload, signal);
      return granted && request.epoch === epoch;
    } catch {
      if (active === request) sink = undefined;
      return false;
    } finally {
      if (active === request) active = undefined;
    }
  }

  return { updateGrant, sendHealth };
}
