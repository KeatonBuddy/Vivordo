"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");
const {
  mergeWhoopSteps,
  midnightMark,
  nextMidnight,
  stepsWithoutWhoop,
  whoopCycleSteps,
  whoopStepsAuthorized,
  whoopStepsGaps,
} = require("../whoop_steps");
const {whoopDeletionPlan} = require("../whoop_deletion");

test("a cycle that starts on waking stays on that day", () => {
  assert.deepEqual(whoopCycleSteps([
    // Woke 7:10 AM Nov 26 in Edmonton (UTC-7); ends the next morning.
    {start: "2026-11-26T14:10:00.000Z", end: "2026-11-27T14:30:00.000Z",
      timezone_offset: "-07:00", step_count: 9120},
    // Today's cycle, still running: steps so far.
    {start: "2026-11-27T14:30:00.000Z", end: null,
      timezone_offset: "-07:00", step_count: 2310},
    // Strap not worn: no count, not 0.
    {start: "2026-11-25T14:00:00.000Z", timezone_offset: "-07:00",
      step_count: null},
  ], Date.parse("2026-11-28T02:00:00Z")), // 7 PM Nov 27
  {"2026-11-26": 9120, "2026-11-27": 2310});
});

test("a cycle that starts at bedtime counts for the day after", () => {
  // Chicago (UTC-6). Asleep 11:40 PM Dec 9: Dec 10's steps, not Dec 9's.
  // Asleep 12:30 AM Dec 11 (after midnight): still Dec 11.
  assert.deepEqual(whoopCycleSteps([
    {start: "2026-12-10T05:40:00.000Z", end: "2026-12-11T06:30:00.000Z",
      timezone_offset: "-06:00", step_count: 18794},
    {start: "2026-12-11T06:30:00.000Z", end: null,
      timezone_offset: "-06:00", step_count: 400},
  ]), {"2026-12-10": 18794, "2026-12-11": 400});
});

test("a cycle WHOOP saw no sleep end counts for the day it ends", () => {
  // Chicago. Asleep 6:16 AM Dec 9, no sleep seen since: at 10 PM Dec 10
  // WHOOP shows it as today, so does Vivordo. The one before ran on from
  // Dec 7 to that 6:16 AM, so it counts for Dec 8.
  const cycles = [
    {start: "2026-12-07T13:00:00.000Z", end: "2026-12-09T12:16:51.000Z",
      timezone_offset: "-06:00", step_count: 7000},
    {start: "2026-12-09T12:16:51.000Z", end: null,
      timezone_offset: "-06:00", step_count: 18954},
  ];
  const byDay = whoopCycleSteps(cycles, Date.parse("2026-12-11T04:00:00Z"));
  assert.deepEqual(byDay, {"2026-12-08": 7000, "2026-12-10": 18954});
  // Dec 7 and Dec 9 held these counts before; they are cleared.
  assert.deepEqual(whoopStepsGaps(cycles, byDay),
      ["2026-12-07", "2026-12-09"]);
  // Only the running cycle fetched: Dec 9 is still cleared.
  const today = whoopCycleSteps([cycles[1]],
      Date.parse("2026-12-11T04:00:00Z"));
  assert.deepEqual(whoopStepsGaps([cycles[1]], today), ["2026-12-09"]);
  // Up past midnight on the same cycle: still Dec 10.
  assert.deepEqual(whoopCycleSteps([cycles[1]],
      Date.parse("2026-12-11T07:30:00Z")), {"2026-12-10": 18954});
});

test("midnight marks split a cycle into calendar days", () => {
  // Chicago. Asleep 6:16 AM Dec 9, no sleep seen until 1 AM Dec 11: marked
  // at 6,000 as Dec 9 ended and 19,000 as Dec 10 ended, 19,300 in all.
  const cycles = [
    {id: 7, start: "2026-12-09T12:16:51.000Z", end: "2026-12-11T07:00:00Z",
      timezone_offset: "-06:00", step_count: 19300},
    {id: 8, start: "2026-12-11T07:00:00.000Z", end: null,
      timezone_offset: "-06:00", step_count: 150},
  ];
  const marks = {"7": {"2026-12-09": 6000, "2026-12-10": 19000}};
  assert.deepEqual(
      whoopCycleSteps(cycles, Date.parse("2026-12-11T15:00:00Z"), marks),
      {"2026-12-09": 6000, "2026-12-10": 13000, "2026-12-11": 450});
  // A count WHOOP later revised down never goes negative.
  assert.deepEqual(whoopCycleSteps([{...cycles[0], step_count: 18000}],
      0, marks), {"2026-12-09": 6000, "2026-12-10": 13000, "2026-12-11": 0});
});

test("a day before the first fetched cycle's is left alone", () => {
  // Bed 11 PM Dec 9, marked at 300 as Dec 9 ended: Dec 9 also has the
  // cycle before, which wasn't fetched, so it isn't written.
  assert.deepEqual(whoopCycleSteps([
    {id: 9, start: "2026-12-10T05:00:00.000Z", end: null,
      timezone_offset: "-06:00", step_count: 8000},
  ], Date.parse("2026-12-10T22:00:00Z"), {"9": {"2026-12-09": 300}}),
  {"2026-12-10": 7700});
});

test("the next local midnight and a mark taken across it", () => {
  // 10 PM Dec 10 in Chicago: midnight is 6 AM UTC Dec 11.
  const midnight = nextMidnight(Date.parse("2026-12-11T04:00:00Z"), "-06:00");
  assert.equal(new Date(midnight).toISOString(), "2026-12-11T06:00:00.000Z");
  // Already 1:30 AM Dec 11 in India: the next one ends Dec 11.
  assert.equal(new Date(nextMidnight(Date.parse("2026-12-10T20:00:00Z"),
      "+05:30")).toISOString(), "2026-12-11T18:30:00.000Z");
  const running = {id: 7, start: "2026-12-09T12:16:51.000Z", end: null,
    timezone_offset: "-06:00", step_count: 19000.4};
  assert.deepEqual(midnightMark(running, midnight),
      {id: "7", day: "2026-12-10", count: 19000});
  // Started after midnight, ended before it, or no count: no mark.
  assert.equal(midnightMark({...running, start: "2026-12-11T06:05:00Z"},
      midnight), null);
  assert.equal(midnightMark({...running, end: "2026-12-11T05:50:00Z"},
      midnight), null);
  assert.equal(midnightMark({...running, step_count: null}, midnight), null);
});

test("the day's steps are the larger of WHOOP and Apple Health", () => {
  // WHOOP ahead: Apple Health hasn't had WHOOP's batch yet.
  assert.deepEqual(
      mergeWhoopSteps({sum: 1800, source: "apple_health", byHour: [1]}, 2310),
      {whoopSum: 2310, healthSum: 1800, sum: 2310, avg: 2310,
        unit: "steps", dimension: "activity", source: "whoop"},
  );
  // Phone ahead: the strap was charging.
  assert.equal(
      mergeWhoopSteps({healthSum: 11000, whoopSum: 8000, sum: 11000}, 9000)
          .sum,
      11000,
  );
  // No Apple Health steps that day.
  assert.deepEqual(
      mergeWhoopSteps(undefined, 5000),
      {whoopSum: 5000, sum: 5000, avg: 5000, unit: "steps",
        dimension: "activity", source: "whoop"},
  );
});

test("deleting WHOOP data puts Apple Health's steps back", () => {
  const byHour = [0, 120];
  assert.deepEqual(
      stepsWithoutWhoop({whoopSum: 9000, healthSum: 7000, sum: 9000,
        source: "whoop", byHour}),
      {healthSum: 7000, sum: 7000, avg: 7000, source: "apple_health", byHour},
  );
  assert.equal(stepsWithoutWhoop({whoopSum: 9000, sum: 9000}), null);

  const plan = whoopDeletionPlan({
    steps: {whoopSum: 9000, healthSum: 7000, sum: 9000, source: "whoop"},
  });
  assert.equal(plan.changed, true);
  assert.deepEqual(plan.deletePaths, []);
  assert.equal(plan.setFields.steps.sum, 7000);
  assert.deepEqual(
      whoopDeletionPlan({steps: {whoopSum: 400, sum: 400, source: "whoop"}})
          .deletePaths,
      ["steps"],
  );
});

test("steps need the cycles scope", () => {
  assert.equal(whoopStepsAuthorized("offline read:sleep read:recovery"),
      false);
  assert.equal(whoopStepsAuthorized("offline read:cycles read:sleep"), true);
});
