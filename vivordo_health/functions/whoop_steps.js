"use strict";

const {whoopDateKey} = require("./whoop_reconciliation");

// WHOOP steps (the `step_count` on each cycle, from 2026-09-23). A cycle
// runs from falling asleep to the next time you fall asleep, so it covers
// the day after a bedtime start: it is filed under the local day 12 hours
// after it starts (bed at 11 PM or 1 AM, or waking at 7 AM, all land on
// the day you were awake). A day's steps are the larger of WHOOP's and
// Apple Health's: the strap counts while the phone is put down, the phone
// while the strap is charging, and WHOOP's live total leads Apple Health's
// once-a-day batch.

const WHOOP_STEPS_SCOPE = "read:cycles";

/**
 * Whether a WHOOP grant includes cycles, which carry the step count.
 * @param {?string} scope Space-separated granted scopes.
 * @return {boolean}
 */
function whoopStepsAuthorized(scope) {
  return (scope || "").split(/\s+/).includes(WHOOP_STEPS_SCOPE);
}

/**
 * Steps per local day from WHOOP cycles. Cycles without a count (strap not
 * worn, or before WHOOP counted steps) are left out, never 0.
 * @param {object[]} cycles WHOOP cycle records.
 * @return {Object<string, number>} Steps by day key.
 */
function whoopCycleSteps(cycles) {
  const steps = {};
  for (const cycle of cycles || []) {
    const count = cycle?.step_count;
    if (typeof count !== "number" || !Number.isFinite(count) || count < 0) {
      continue;
    }
    // ponytail: a 12-hour shift; a daytime sleep (night shift, long nap)
    // that starts a cycle before noon files it a day early.
    const start = Date.parse(cycle?.start);
    const day = Number.isFinite(start) ? whoopDateKey(
        new Date(start + 12 * 3600000).toISOString(), cycle.timezone_offset) :
      null;
    if (!day) continue;
    steps[day] = (steps[day] || 0) + Math.round(count);
  }
  return steps;
}

/**
 * The steps fields to merge into a day with WHOOP's count: the larger of
 * WHOOP's and Apple Health's (healthSum, or a sum Apple Health wrote before
 * WHOOP steps existed).
 * @param {?object} existing The day's current `steps` map.
 * @param {number} whoopSum WHOOP's steps for the day.
 * @return {object}
 */
function mergeWhoopSteps(existing, whoopSum) {
  const steps = existing || {};
  const finite = (value) => typeof value === "number" &&
    Number.isFinite(value);
  const health = finite(steps.healthSum) ? steps.healthSum :
    steps.source === "apple_health" && finite(steps.sum) ? steps.sum : null;
  const sum = Math.max(health ?? 0, whoopSum);
  return {
    whoopSum,
    ...(health === null ? {} : {healthSum: health}),
    sum,
    avg: sum,
    unit: "steps",
    dimension: "activity",
    source: health === null || whoopSum > health ? "whoop" : "apple_health",
  };
}

/**
 * A day's `steps` without WHOOP's count, for deleting imported WHOOP data:
 * Apple Health's total again, or nothing when Apple Health had none.
 * @param {?object} steps The day's `steps` map.
 * @return {?object} The map to keep, or null to delete it.
 */
function stepsWithoutWhoop(steps) {
  if (!steps || steps.whoopSum === undefined) return steps || null;
  const kept = {...steps};
  delete kept.whoopSum;
  delete kept.whoopSyncedAt;
  if (typeof kept.healthSum !== "number") return null;
  kept.sum = kept.healthSum;
  kept.avg = kept.healthSum;
  kept.source = "apple_health";
  return kept;
}

module.exports = {
  WHOOP_STEPS_SCOPE,
  mergeWhoopSteps,
  stepsWithoutWhoop,
  whoopCycleSteps,
  whoopStepsAuthorized,
};
