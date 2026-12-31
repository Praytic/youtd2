import assert from "node:assert/strict";
import test from "node:test";

import { createDiagnosticsGate } from "./web_diagnostics.mjs";

const allow = { policyVersion: 1, granted: true };

test("startup, stale choices, and malformed values never load the adapter", async () => {
  let loads = 0;
  const gate = createDiagnosticsGate(() => {
    loads += 1;
  });
  const health = { slow_frames: 1 };
  assert.equal(await gate.sendHealth(health), false);
  gate.updateGrant({ policyVersion: 0, granted: true });
  assert.equal(await gate.sendHealth(health), false);
  gate.updateGrant({ policyVersion: 1, granted: "true" });
  assert.equal(await gate.sendHealth(health), false);
  gate.updateGrant(allow);
  assert.equal(await gate.sendHealth({ chat: "private", retry_count: -1 }), false);
  assert.equal(loads, 0);
});

test("withdrawal invalidates a pending load even if re-enabled before it finishes", async () => {
  const ready = [];
  const delivered = [];
  const gate = createDiagnosticsGate(
    () => new Promise((resolve, reject) => ready.push({ resolve, reject })),
  );
  gate.updateGrant(allow);
  const stale = gate.sendHealth({ slow_frames: 1 });
  assert.equal(await gate.sendHealth({ slow_frames: 2 }), false);
  gate.updateGrant(null);
  assert.equal(await gate.sendHealth({ slow_frames: 3 }), false);
  gate.updateGrant(allow);
  const current = gate.sendHealth({ slow_frames: 4, retry_count: 7, chat: "private" });
  ready[1].resolve((payload) => delivered.push(payload));
  assert.equal(await current, true);
  ready[0].resolve((payload) => delivered.push(payload));
  assert.equal(await stale, false);
  assert.equal(await gate.sendHealth({ retry_count: 5 }), true);
  assert.deepEqual(delivered, [{ slow_frames: 4, retry_count: 7 }, { retry_count: 5 }]);
  assert.equal(ready.length, 2);
});

test("blocked loading has no fallback and multiple epochs remain independent", async () => {
  const ready = [];
  const delivered = [];
  const gate = createDiagnosticsGate(
    () => new Promise((resolve, reject) => ready.push({ resolve, reject })),
  );
  gate.updateGrant(allow);
  const blocked = gate.sendHealth({ slow_frames: 1 });
  ready[0].reject(new Error("mock blocked"));
  assert.equal(await blocked, false);
  const stale = gate.sendHealth({ slow_frames: 2 });
  gate.updateGrant({ policyVersion: 1, granted: false });
  gate.updateGrant(allow);
  const current = gate.sendHealth({ retry_count: 3 });
  assert.equal(await gate.sendHealth({ retry_count: 4 }), false);
  ready[2].resolve((payload) => delivered.push(payload));
  assert.equal(await current, true);
  ready[1].reject(new Error("old load blocked"));
  assert.equal(await stale, false);
  assert.equal(await gate.sendHealth({ retry_count: 5 }), true);
  assert.equal(ready.length, 3);
  assert.deepEqual(delivered, [{ retry_count: 3 }, { retry_count: 5 }]);
});

test("withdrawal aborts async sinks and stale sink results leave the new cache intact", async () => {
  for (const settlement of ["resolve", "reject"]) {
    let loads = 0;
    const delivered = [];
    let finishStale;
    const gate = createDiagnosticsGate(() => {
      loads += 1;
      if (loads !== 1) return async (payload) => delivered.push(payload);

      return (payload, signal) =>
        new Promise((resolve, reject) => {
          finishStale = () => {
            assert.equal(signal.aborted, true);
            if (!signal.aborted) delivered.push(payload);
            if (settlement === "reject") reject(new Error("mock async sink failed"));
            else resolve();
          };
        });
    });
    gate.updateGrant(allow);
    const stale = gate.sendHealth({ slow_frames: 1 });
    await Promise.resolve();
    assert.equal(typeof finishStale, "function");
    gate.updateGrant(null);
    gate.updateGrant(allow);
    assert.equal(await gate.sendHealth({ slow_frames: 2 }), true);
    finishStale();
    assert.equal(await stale, false);
    assert.equal(await gate.sendHealth({ slow_frames: 3 }), true);
    assert.equal(loads, 2);
    assert.deepEqual(delivered, [{ slow_frames: 2 }, { slow_frames: 3 }]);
  }
});
