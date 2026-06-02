/* eslint-disable no-console */
"use strict";

const { onDocumentCreated, onDocumentWritten } = require("firebase-functions/v2/firestore");
const { initializeApp } = require("firebase-admin/app");
const { getFirestore, FieldValue } = require("firebase-admin/firestore");
const { getDatabase } = require("firebase-admin/database");

initializeApp();
const db = getFirestore();
const rtdb = getDatabase();

/* -----------------------------------------------------------------------
 * Small RTDB lock
 * Path: /locks/bus/{busId}
 * Shape: { owner: string, expiresAt: number (ms since epoch) }
 * --------------------------------------------------------------------- */

async function acquireLock(busId, owner, ttlMs = 5000) {
  const ref = rtdb.ref(`/locks/bus/${busId}`);
  const now = Date.now();

  const res = await ref.transaction((current) => {
    const expired =
      current && typeof current.expiresAt === "number" && current.expiresAt < now;

    if (!current || expired) {
      return { owner, expiresAt: now + ttlMs };
    }
    return undefined;
  });

  return res.committed;
}

async function releaseLock(busId, owner) {
  const ref = rtdb.ref(`/locks/bus/${busId}`);
  await ref.transaction((current) => {
    if (current && current.owner === owner) {
      return null;
    }
    return current;
  });
}

async function waitUntilUnlocked(busId, timeoutMs = 2000, intervalMs = 100) {
  const ref = rtdb.ref(`/locks/bus/${busId}`);
  const start = Date.now();
  while (Date.now() - start < timeoutMs) {
    const snap = await ref.get();
    const val = snap.val();
    const now = Date.now();
    const locked = val && typeof val.expiresAt === "number" && val.expiresAt > now;

    if (!locked) return true;
    // eslint-disable-next-line no-await-in-loop
    await new Promise((r) => setTimeout(r, intervalMs));
  }
  return false;
}

/* ---------------------- helpers (Firestore Stops) ---------------------- */

async function getStopSnap(id) {
  if (!id || id === "No") return null;
  const snap = await db.collection("Stops").doc(id).get();
  return snap.exists ? snap : null;
}

async function walkUntilNo(startId, linkField) {
  const MAX_HOPS = 100;
  let currentId = startId;

  for (let i = 0; i < MAX_HOPS; i++) {
    // eslint-disable-next-line no-await-in-loop
    const snap = await getStopSnap(currentId);
    if (!snap) return null;

    const data = snap.data() || {};
    const link = data[linkField];

    if (link === "No") {
      return data.Name || null;
    }
    currentId = link;
  }

  console.error(
    "walkUntilNo aborted: too many hops from",
    startId,
    "via",
    linkField,
  );
  return null;
}

const minutesToMs = (m) => (typeof m === "number" ? m * 60000 : 0);

function getTimestampMs(ts) {
  if (ts === null || ts === undefined) return Date.now();
  if (typeof ts === "number") return ts;
  if (typeof ts.toMillis === "function") return ts.toMillis();
  if (ts.seconds !== undefined) return ts.seconds * 1000 + Math.floor((ts.nanoseconds || 0) / 1000000);
  if (ts instanceof Date) return ts.getTime();
  return Date.now();
}

/* ---------------- coordination: UAD handled flag per pushId ------------ */

async function markUADHandled(pushId) {
  await rtdb.ref(`/busArrivalHandled/${pushId}/uad`).set(true);
}

async function waitForUADHandled(pushId, waitMs = 1500, intervalMs = 120) {
  const ref = rtdb.ref(`/busArrivalHandled/${pushId}/uad`);
  const start = Date.now();
  while (Date.now() - start < waitMs) {
    // eslint-disable-next-line no-await-in-loop
    const snap = await ref.get();
    if (snap.exists()) return true;
    // eslint-disable-next-line no-await-in-loop
    await new Promise((r) => setTimeout(r, intervalMs));
  }
  return false;
}

/* =======================================================================
 * processBusArrival
 * Trigger: RTDB /busArrivals/{pushId}
 * Effect:
 *   - Upsert arrivals/{busId} with bus meta and current stop info
 *   - Remove this bus's PREDICTION at the CURRENT stop:
 *       livearrival/{stopId}.{busId} -> delete
 *   - (No status logic here)
 *   - Uses per-bus RTDB lock to nudge ordering before other functions
 * ======================================================================= */
exports.processBusArrival = onDocumentCreated(
  {
    region: "asia-southeast1",
    document: "busArrivals/{arrivalId}",
  },
  async (event) => {
    const snapshot = event.data;
    const data = snapshot.data();
    const { busId, stopId, timestamp } = data || {};
    const timestampMs = getTimestampMs(timestamp);

    if (
      typeof busId !== "string" ||
      typeof stopId !== "string"
    ) {
      console.error(
        "❌ Missing or invalid data in Firestore Document:",
        data,
      );
      return;
    }

    const owner = event.id || `process-${busId}-${timestampMs}`;

    try {
      const locked = await acquireLock(busId, owner, 4000);
      if (!locked) {
        console.log(
          `🔒 Could not acquire lock for processBusArrival(${busId}); ` +
            "continuing anyway.",
        );
      }

      const busDoc = await db.collection("Buses").doc(busId).get();
      if (!busDoc.exists) {
        console.error(`❌ Bus not found: ${busId}`);
        return;
      }

      const stopDoc = await db.collection("Stops").doc(stopId).get();
      if (!stopDoc.exists) {
        console.error(`❌ Stop not found: ${stopId}`);
        return;
      }

      const busData = busDoc.data() || {};
      const stopData = stopDoc.data() || {};

      const busNumber = busData.BusNumber || "Unknown";
      const routeName = busData.Route || "Unknown";
      const stopName = stopData.Name || "Unknown";

      const arrivalRef = db.collection("arrivals").doc(busId);
      const existingSnap = await arrivalRef.get();
      const existing = existingSnap.exists ? existingSnap.data() || {} : null;

      const shouldWrite =
        !existing ||
        existing.stopName !== stopName ||
        existing.timestamp !== timestampMs;

      if (!shouldWrite) {
        console.log(
          `ℹ Skipping write for bus ${busId} (same stop & same timestamp).`,
        );
      } else {
        await arrivalRef.set(
          { busNumber, routeName, stopName, stopId, timestamp: timestampMs },
          { merge: true },
        );
        console.log(`✅ Arrival upserted for bus ${busId} @ ${stopName}`);
      }

      // Clear prediction for THIS stop in livearrival
      try {
        await db.collection("livearrival").doc(stopId).set(
          { [busId]: FieldValue.delete() },
          { merge: true },
        );
        console.log(`🗑️ Cleared livearrival for bus ${busId} at stop ${stopId}`);
      } catch (e) {
        console.warn("livearrival clear skipped:", e.message);
      }
    } catch (err) {
      console.error("🔥 Error processing arrival:", err);
    } finally {
      await releaseLock(busId, owner).catch(() => {});
    }
  },
);

/* =======================================================================
 * updateArrivalDestination
 * Trigger: RTDB /busArrivals/{pushId}
 * Effect:
 *   - If at a terminal: set arrivals/{busId}.To to the opposite terminal name.
 *   - If in the middle (both nextstop & laststop are NOT "No"):
 *       ONLY update {timestamp, stopName}; do NOT change To.
 *   - Marks only non-terminal cases so propagateLiveArrivals runs at terminals.
 *   - (No status logic here)
 * ======================================================================= */
exports.updateArrivalDestination = onDocumentCreated(
  {
    region: "asia-southeast1",
    document: "busArrivals/{arrivalId}",
  },
  async (event) => {
    const payload = event.data.data() || {};
    const busId = payload.busId;
    const stopId = payload.stopId;
    const timestamp = getTimestampMs(payload.timestamp);
    const arrivalId = event.params.arrivalId;

    if (
      typeof busId !== "string" ||
      typeof stopId !== "string"
    ) {
      console.error("updateArrivalDestination: invalid payload", payload);
      return;
    }

    try {
      await waitUntilUnlocked(busId, 2000, 120);

      const startSnap = await getStopSnap(stopId);
      if (!startSnap) {
        console.error("Stop not found:", stopId);
        return;
      }

      const start = startSnap.data() || {};
      const stopName = start.Name || "Unknown";

      const atForwardTerminal = start.nextstop === "No";
      const atBackwardTerminal = start.laststop === "No";
      const isMiddle = !atForwardTerminal && !atBackwardTerminal;

      const arrivalsRef = db.collection("arrivals").doc(busId);

      if (isMiddle) {
        await arrivalsRef.set({ stopName, timestamp }, { merge: true });
        await markUADHandled(arrivalId); // only mark middle
        console.log(
          `ℹ Middle stop for bus ${busId} at ${stopName}. ` +
            "Updated timestamp/stopName only; not changing 'To'.",
        );
        return;
      }

      let toName = null;

      if (atForwardTerminal && start.laststop && start.laststop !== "No") {
        toName = await walkUntilNo(start.laststop, "laststop");
      } else if (atBackwardTerminal && start.nextstop && start.nextstop !== "No") {
        toName = await walkUntilNo(start.nextstop, "nextstop");
      }

      if (!toName) {
        await arrivalsRef.set({ stopName, timestamp }, { merge: true });
        await markUADHandled(arrivalId); // mark if no terminal resolved
        console.log(
          `ℹ No terminal resolved for ${stopId}. ` +
            "Kept timestamp/stopName fresh; left 'To' unchanged.",
        );
        return;
      }

      await arrivalsRef.set({ To: toName, stopName, timestamp }, { merge: true });
      console.log(`✅ arrivals/${busId}.To -> ${toName}`);
      // do NOT mark here, so propagateLiveArrivals can run
    } catch (err) {
      console.error("updateArrivalDestination error:", err);
    }
  },
);

/* =======================================================================
 * propagateLiveArrivals
 * Trigger: RTDB /busArrivals/{pushId}
 * Effect:
 *   - Runs ONLY IF updateArrivalDestination did NOT run middle/no-terminal.
 *   - At terminals, propagates predictions across stops using estime chain.
 *   - Direction rule:
 *       forward: use DEPARTING stop's estime (fallback to destination if missing)
 *       backward: use DESTINATION stop's estime (fallback to departing)
 *   - Writes predictions under livearrival/{stopId}.{busId}.
 *   - (No status logic here)
 * ======================================================================= */
exports.propagateLiveArrivals = onDocumentCreated(
  {
    region: "asia-southeast1",
    document: "busArrivals/{arrivalId}",
  },
  async (event) => {
    const payload = event.data ? event.data.data() : null;
    const busId = payload && payload.busId;
    const stopId = payload && payload.stopId;
    const baseTs = payload ? getTimestampMs(payload.timestamp) : Date.now();
    const arrivalId = event.params.arrivalId;

    if (
      !payload ||
      typeof busId !== "string" ||
      typeof stopId !== "string"
    ) {
      console.error("propagateLiveArrivals: invalid payload", payload);
      return;
    }

    try {
      // If UAD marked this as middle/no-terminal, skip propagation
      const uadHandled = await waitForUADHandled(arrivalId, 1500, 120);
      if (uadHandled) {
        console.log(`propagateLiveArrivals: skipped; UAD handled ${arrivalId}`);
        return;
      }

      await waitUntilUnlocked(busId, 2000, 120);

      const busSnap = await db.collection("Buses").doc(busId).get();
      if (!busSnap.exists) {
        console.error("Bus not found:", busId);
        return;
      }
      const busData = busSnap.data() || {};
      const busNumber = busData.BusNumber || "Unknown";
      const routeName = busData.Route || "Unknown";

      const startSnap = await getStopSnap(stopId);
      if (!startSnap) {
        console.error("Stop not found:", stopId);
        return;
      }
      const start = startSnap.data() || {};
      const originStopName = start.Name || "Unknown";

      const startForward = start.laststop === "No"; // go via nextstop
      const startBackward = start.nextstop === "No"; // go via laststop

      if (!startForward && !startBackward) {
        console.log(
          `propagateLiveArrivals: middle stop ${stopId} -> skip prediction.`,
        );
        return;
      }

      const linkOut = startForward ? "nextstop" : "laststop";
      const direction = startForward ? "forward" : "backward";

      let prevData = start;
      let cumulativeMs = 0;

      const isNum = (x) => typeof x === "number" && !Number.isNaN(x);
      const MAX_HOPS = 200;

      for (let i = 0; i < MAX_HOPS; i++) {
        const nextId = prevData[linkOut];
        if (!nextId || nextId === "No") break;

        // eslint-disable-next-line no-await-in-loop
        const nextSnap = await getStopSnap(nextId);
        if (!nextSnap) {
          console.error("Broken chain; stop not found:", nextId);
          break;
        }
        const nextData = nextSnap.data() || {};

        // Direction-aware estime selection:
        // forward -> departing stop's estime (fallback to destination)
        // backward -> destination stop's estime (fallback to departing)
        let legMinutes;
        if (direction === "forward") {
          legMinutes = isNum(prevData.estime)
            ? prevData.estime
            : (isNum(nextData.estime) ? nextData.estime : 0);
        } else {
          legMinutes = isNum(nextData.estime)
            ? nextData.estime
            : (isNum(prevData.estime) ? prevData.estime : 0);
        }

        cumulativeMs += minutesToMs(legMinutes);
        const predictedArrivalTime = baseTs + cumulativeMs;

        const liveDocRef = db.collection("livearrival").doc(nextId);
        const payloadForStop = {
          busId,
          busNumber,
          routeName,
          originStopId: stopId,
          originStopName,
          originArrivalTime: baseTs,
          predictedArrivalTime,
          direction,
          legMinutes,
          generatedAt: Date.now(),
          source: "propagateLiveArrivals",
        };

        // eslint-disable-next-line no-await-in-loop
        await liveDocRef.set({ [busId]: payloadForStop }, { merge: true });

        prevData = nextData;
      }

      console.log(
        `propagateLiveArrivals: wrote predictions for bus ${busId} from ${stopId}`,
      );
    } catch (err) {
      console.error("propagateLiveArrivals error:", err);
    }
  },
);

/* =======================================================================
 * updateBusStatusOnToChange  (NEW)
 * Trigger: Firestore arrivals/{busId} write
 * Rule:
 *   - If 'To' changed (before vs after) -> Buses/{busId}.status = "disconnected"
 *   - Else (doc updated but 'To' did not change) -> status = "connected"
 * Notes:
 *   - This function **only** changes status; other functions do not.
 *   - Writing to Buses does not cause recursion here (different collection).
 * ======================================================================= */
exports.updateBusStatusOnToChange = onDocumentWritten(
  {
    region: "asia-southeast1",
    document: "arrivals/{busId}",
  },
  async (event) => {
    const { busId } = event.params;

    const before = event.data.before.exists ? event.data.before.data() : null;
    const after = event.data.after.exists ? event.data.after.data() : null;

    // If doc got deleted, do nothing.
    if (!after) {
      console.log(`arrivals/${busId} deleted -> no status change.`);
      return;
    }

    const beforeTo = before && Object.prototype.hasOwnProperty.call(before, "To")
      ? before.To
      : undefined;
    const afterTo = Object.prototype.hasOwnProperty.call(after, "To")
      ? after.To
      : undefined;

    // If 'To' value changed (including undefined -> some value, or value -> undefined)
    const toChanged = beforeTo !== afterTo;

    const newStatus = toChanged ? "disconnected" : "connected";

    await db.collection("Buses").doc(busId).set(
      { status: newStatus },
      { merge: true },
    );

    console.log(
      `Buses/${busId}.status -> ${newStatus} (To changed: ${toChanged ? "yes" : "no"})`,
    );
  },
);
