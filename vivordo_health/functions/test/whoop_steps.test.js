"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");
const {
  mergeWhoopSteps,
  stepsWithoutWhoop,
  whoopCycleSteps,
  whoopStepsAuthorized,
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
  ]), {"2026-11-26": 9120, "2026-11-27": 2310});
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
