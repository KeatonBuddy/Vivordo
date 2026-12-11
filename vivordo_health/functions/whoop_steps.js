"use strict";

const {whoopDateKey} = require("./whoop_reconciliation");

// WHOOP steps (the `step_count` on each cycle, from 2026-09-23). A cycle
// runs from falling asleep to the next time WHOOP sees you fall asleep, so
// it is filed under the day you were awake in it (cycleDay), unless it has
// midnight marks: its count when each local midnight passed, saved by
// snapshotWhoopSteps, which split it into calendar days. A day's steps
// are the larger of WHOOP's and Apple Health's: the strap counts while the
// phone is put down, the phone while the strap is charging, and WHOOP's
// live total leads Apple Health's once-a-day batch.

const WHOOP_STEPS_SCOPE = "read:cycles";

/**
 * Whether a WHOOP grant includes cycles, which carry the step count.
 * @param {?string} scope Space-separated granted scopes.
 * @return {boolean}
 */
function whoopStepsAuthorized(scope) {
  return (scope || "").split(/\s+/).includes(WHOOP_STEPS_SCOPE);
}

const HOUR = 3600000;

/**
 * The local day a cycle's steps count for: 12 hours after it starts (bed
 * at 11 PM or 1 AM, or a start on waking, all land on the day you were
 * awake), unless it ran on into a later day because WHOOP saw no sleep:
 * then the day 18 hours before it ends, which is today for a cycle still
 * running (taken to end 12 hours from now). WHOOP shows such a cycle as
 * today too; its count can't be split across the days it covers.
 * @param {object} cycle WHOOP cycle record.
 * @param {number} now Current time in milliseconds.
 * @return {?string} Day key.
 */
function cycleDay(cycle, now) {
  const start = Date.parse(cycle?.start);
  if (!Number.isFinite(start)) return null;
  const end = Date.parse(cycle?.end);
  const late = (Number.isFinite(end) ? end : now + 12 * HOUR) - 18 * HOUR;
  return whoopDateKey(new Date(Math.max(start + 12 * HOUR, late))
      .toISOString(), cycle.timezone_offset);
}

/**
 * The day after a day key.
 * @param {string} day Day key.
 * @return {string}
 */
function nextDay(day) {
  return new Date(Date.parse(`${day}T00:00:00Z`) + 24 * HOUR)
      .toISOString().slice(0, 10);
}

/**
 * The local day a cycle's start counts for (12 hours after it starts).
 * @param {object} cycle WHOOP cycle record.
 * @return {?string} Day key.
 */
function startDay(cycle) {
  const start = Date.parse(cycle?.start);
  return Number.isFinite(start) ? whoopDateKey(
      new Date(start + 12 * HOUR).toISOString(), cycle.timezone_offset) :
    null;
}

/**
 * Steps per local day from WHOOP cycles. A cycle with midnight marks is
 * split at them: each marked day gets the steps up to its midnight, the
 * day after the last mark the rest. Cycles without a count (strap not
 * worn, or before WHOOP counted steps) are left out, never 0. Days before
 * the first cycle's are left out too: an earlier cycle, not fetched, may
 * have steps there as well.
 * @param {object[]} cycles WHOOP cycle records.
 * @param {number} now Current time in milliseconds.
 * @param {Object<string, Object<string, number>>} marks Count at each
 *     midnight, by cycle id, then by the day that midnight ended.
 * @return {Object<string, number>} Steps by day key.
 */
function whoopCycleSteps(cycles, now = Date.now(), marks = {}) {
  const steps = {};
  const add = (day, count) => {
    steps[day] = (steps[day] || 0) + Math.max(0, Math.round(count));
  };
  for (const cycle of cycles || []) {
    const count = cycle?.step_count;
    if (typeof count !== "number" || !Number.isFinite(count) || count < 0) {
      continue;
    }
    const split = Object.entries(marks?.[String(cycle?.id)] || {})
        .filter(([, at]) => typeof at === "number").sort();
    if (split.length) {
      let before = 0;
      for (const [day, at] of split) {
        add(day, at - before);
        before = Math.max(before, at);
      }
      add(nextDay(split[split.length - 1][0]), count - before);
      continue;
    }
    // ponytail: fixed hour shifts; a sleep starting before noon after a
    // night shift files that cycle a day early.
    const day = cycleDay(cycle, now);
    if (day) add(day, count);
  }
  const first = (cycles || []).map(startDay).filter(Boolean).sort()[0];
  for (const day of Object.keys(steps)) {
    if (day < first) delete steps[day];
  }
  return steps;
}

/**
 * The next local midnight after now, at a WHOOP UTC offset ("-06:00").
 * ponytail: the offset is today's; a daylight-saving change in between
 * moves that one midnight's mark an hour.
 * @param {number} now Current time in milliseconds.
 * @param {?string} timezoneOffset WHOOP timezone_offset.
 * @return {number} Milliseconds.
 */
function nextMidnight(now, timezoneOffset) {
  const match = /^([+-])(\d{2}):(\d{2})$/.exec(timezoneOffset || "");
  const offset = match ? (match[1] === "-" ? -1 : 1) *
    (Number(match[2]) * 60 + Number(match[3])) * 60000 : 0;
  const local = new Date(now + offset);
  return Date.UTC(local.getUTCFullYear(), local.getUTCMonth(),
      local.getUTCDate() + 1) - offset;
}

/**
 * A cycle's count as a midnight passed, for the day that midnight ended:
 * only a cycle running across it, with a count.
 * @param {object} cycle WHOOP cycle record.
 * @param {number} midnight The midnight, in milliseconds.
 * @return {?{id: string, day: string, count: number}}
 */
function midnightMark(cycle, midnight) {
  const start = Date.parse(cycle?.start);
  const end = Date.parse(cycle?.end);
  const count = cycle?.step_count;
  if (cycle?.id === undefined || cycle?.id === null || !(start < midnight) ||
    end <= midnight || typeof count !== "number" ||
    !Number.isFinite(count) || count < 0) {
    return null;
  }
  return {
    id: String(cycle.id),
    day: whoopDateKey(new Date(midnight - 1).toISOString(),
        cycle.timezone_offset),
    count: Math.round(count),
  };
}

/**
 * Days from the first fetched cycle's to the last with WHOOP steps that
 * now have none: a cycle filed there before (by start, or before it ran on
 * past its first day) has moved, so its count must not stay behind.
 * @param {object[]} cycles WHOOP cycle records, as fetched.
 * @param {Object<string, number>} byDay whoopCycleSteps of those cycles.
 * @return {string[]} Day keys.
 */
function whoopStepsGaps(cycles, byDay) {
  const firsts = (cycles || []).map(startDay).filter(Boolean).sort();
  const last = Object.keys(byDay).sort().pop();
  const gaps = [];
  if (!firsts.length || !last) return gaps;
  for (let day = firsts[0]; day < last; day = nextDay(day)) {
    if (!(day in byDay)) gaps.push(day);
  }
  return gaps;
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
  midnightMark,
  nextMidnight,
  stepsWithoutWhoop,
  whoopCycleSteps,
  whoopStepsAuthorized,
  whoopStepsGaps,
};
