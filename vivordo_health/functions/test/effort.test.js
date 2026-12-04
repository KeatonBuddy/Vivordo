"use strict";
/* eslint-disable max-len, require-jsdoc */
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const {hourlyLoads, computeEffort, effortInputsChanged, physicalLoad, loggedWorkouts, stepPoints, usualStepsByHour} = require("../effort");

const MIN = 60000;
const dayStart = Date.UTC(2026, 9, 1, 6); // midnight in Edmonton (MDT)
const at = (h, m = 0) => dayStart + h * 60 * MIN + m * MIN;
const record = (events, priorities = [], wrapUpHour = 17) => ({
  dayStart, dayEnd: dayStart + 24 * 60 * MIN, wrapUpAt: at(wrapUpHour),
  events: events.map(([s, e, rating]) => ({start: at(...s), end: at(...e), rating, confidence: 0.85})),
  priorities,
});

// The busy Thursday from the design discussion, with the final rules.
const thursday = record([
  [[9], [10], 40], // planning
  [[10], [12], 55], // focus block, back-to-back
  [[14], [15], 75], // presentation
  [[15], [15, 30], 40], // debrief, back-to-back
  [[18], [19], 20], // dinner, after hours
], [{effort: "moderate", done: true}, {effort: "light", done: false}]);

test("the busy Thursday: 28.8 scheduled + 4 untimed, plus a 45-min run", () => {
  const effort = computeEffort({
    record: thursday,
    workouts: [{name: "Run", category: "Cardio", minutes: 45}],
    asOf: at(23),
  });
  // (2400 + 7350 + 4500 + 1537.5 + 1200 × 1.25) / 600 = 28.8; + 4 untimed.
  assert.equal(effort.mental, 32.8);
  assert.equal(effort.physical, 15.8, "45 min × 0.35");
  assert.equal(effort.total, 48.6);
  assert.equal(effort.backToBack, 2);
  assert.equal(effort.afterHoursMinutes, 60);
  assert.equal(effort.prioritiesDone, 1);
  assert.equal(effort.unfinishedPriorities, 1);
  // Running totals: nothing before 9 AM, the planning hour, and the last
  // value is the day's total. The untimed priority (no doneAt) lands at the
  // end of the day, the run (no start time) too.
  assert.equal(effort.byHour.length, 24);
  assert.equal(effort.byHour[8], 0);
  assert.equal(effort.byHour[9], 4);
  assert.equal(effort.byHour[23], effort.total);
});

test("byHour places Health minutes at the hours they happened", () => {
  const hours = (pairs) => Array.from({length: 24}, (_, h) => pairs[h] ?? 0);
  const base = {record: record([]), asOf: at(23)};
  // 30 minutes at 7 AM, 20 at 6 PM: 50 × 0.2 = 10 points.
  const timed = computeEffort({...base, healthMinutes: 50,
    healthMinutesByHour: hours({7: 30, 18: 20})});
  assert.equal(timed.physical, 10);
  assert.equal(timed.byHour[6], 0);
  assert.equal(timed.byHour[7], 6);
  assert.equal(timed.byHour[17], 6);
  assert.equal(timed.byHour[23], 10);
  // A day synced before minutes had hours: the calorie curve instead.
  const curve = computeEffort({...base, healthMinutes: 50,
    caloriesByHour: hours({7: 300, 18: 100})});
  assert.equal(curve.byHour[7], 7.5);
  assert.equal(curve.byHour[23], 10);
  // Neither: at the end of the day, as before.
  const untimed = computeEffort({...base, healthMinutes: 50});
  assert.equal(untimed.byHour[22], 0);
  assert.equal(untimed.byHour[23], 10);
});

test("byHour counts calories above the usual from the hour the day passes it", () => {
  const hours = (pairs) => Array.from({length: 24}, (_, h) => pairs[h] ?? 0);
  // Usual 500; 400 by 9 AM, then 600 on a walk at 10 AM: 1,000 in all,
  // 500 over = 10 points, all from 10 AM.
  const effort = computeEffort({record: record([]), asOf: at(23),
    activeCalories: 1000, usualCalories: 500,
    caloriesByHour: hours({8: 400, 10: 600})});
  assert.equal(effort.physicalSource, "calories");
  assert.equal(effort.byHour[9], 0);
  assert.equal(effort.byHour[10], 10);
  assert.equal(effort.byHour[23], 10);
});

// Same numbers as day_effort_test.dart's steps test (Dart parity).
test("steps above the usual by now count, and stay spent", () => {
  const hours = (pairs) => Array.from({length: 24}, (_, h) => pairs[h] ?? 0);
  const everyHour = hours(Object.fromEntries(
      Array.from({length: 12}, (_, i) => [8 + i, 500]))); // 6,000 a day
  assert.equal(usualStepsByHour(Array(6).fill(everyHour)), null);
  const usual = usualStepsByHour(Array(7).fill(everyHour));
  assert.equal(usual[8], 500);
  assert.equal(usual[23], 6000);
  // A 5,000-step walk at 10 AM, then a quiet afternoon: 10 points, kept
  // even though the day ends at the usual total.
  const today = hours({8: 500, 9: 500, 10: 5500});
  const steps = stepPoints(today, usual);
  assert.equal(steps.points, 10);
  assert.equal(steps.byHour[10], 10);
  const effort = computeEffort({record: record([]), asOf: at(23),
    stepsByHour: today, usualSteps: usual});
  assert.equal(effort.physicalSource, "steps");
  assert.equal(effort.physical, 10);
  assert.equal(effort.byHour[9], 0);
  assert.equal(effort.byHour[10], 10);
  assert.deepEqual(effort.usualStepsByHour, usual);
  // A run's own minutes count more than its steps: the bigger one, not both.
  const run = computeEffort({record: record([]), asOf: at(23),
    healthMinutes: 100, stepsByHour: today, usualSteps: usual});
  assert.equal(run.physicalSource, "exercise");
  assert.equal(run.physical, 20);
  // No usual yet: steps don't count.
  assert.equal(stepPoints(today, null).points, 0);
  assert.equal(effortInputsChanged({steps: {byHour: everyHour}},
      {steps: {byHour: today}}), true);
});

test("Effort recalculates when Health's hours change", () => {
  const day = (byHour) => ({exercise_time: {healthSum: 30, healthByHour: byHour}});
  assert.equal(effortInputsChanged(day(null), day([30])), true);
  assert.equal(effortInputsChanged(day([30]), day([30])), false);
});

test("byHour places workouts and ticked-off priorities in their hour, within the cap", () => {
  const effort = computeEffort({
    record: record([], [{effort: "demanding", done: true, doneAt: at(10, 20)}]),
    workouts: [{name: "HIIT", minutes: 60, startedAt: at(7)}, {name: "HIIT", minutes: 60, startedAt: at(18)}],
    asOf: at(23),
  });
  assert.equal(effort.physical, 25, "42 points capped");
  assert.equal(effort.byHour[6], 0);
  assert.equal(effort.byHour[7], 12.5, "half the capped physical");
  assert.equal(effort.byHour[10], 18.5, "+6 for the priority ticked at 10:20");
  assert.equal(effort.byHour[23], effort.total);
});

test("only what has happened counts", () => {
  const morning = computeEffort({record: thursday, asOf: at(10, 30)});
  // Planning (2400) + 30 min of the focus block: 1650 + bump 300 + ramp 37.5.
  assert.equal(morning.mental, round1((2400 + 1650 + 300 + 37.5) / 600 + 4));
  assert.equal(morning.busyMinutes, 90);
});

test("a priority ticked off early counts in its slot; unknown events count as 30", () => {
  const effort = computeEffort({
    record: record([[[9], [10], null]], [
      {start: at(20), end: at(21), effort: "demanding", done: true},
    ]),
    asOf: at(12),
  });
  // Unknown hour 30 × 60 = 1800; the 8 PM priority 75 × 60 × 1.25 = 5625.
  assert.equal(effort.mental, round1((1800 + 5625) / 600));
  assert.equal(effort.unknownMinutes, 60);
});

test("physical: workouts and Health minutes, else calories above usual; capped at 25", () => {
  const empty = record([]);
  const base = {record: empty, asOf: at(23)};
  assert.equal(computeEffort({...base, healthMinutes: 30}).physical, 6);
  assert.equal(computeEffort({...base, activeCalories: 900, usualCalories: 500}).physical, 8);
  assert.equal(computeEffort({...base, activeCalories: 300, usualCalories: 500}).physical, 0);
  assert.equal(computeEffort({...base, workouts: [{name: "HIIT", minutes: 120}]}).physical, 25);
  assert.equal(computeEffort({record: null, asOf: at(23)}), null, "no record, no Effort");
});

test("only exercise and calorie changes recalculate", () => {
  const base = {steps: {sum: 1}, exercise_time: {healthSum: 10}, active_calories: {sum: 300}};
  assert.equal(effortInputsChanged(base, {...base, steps: {sum: 5}}), false);
  assert.equal(effortInputsChanged(base, {...base, exercise_time: {healthSum: 20}}), true);
});

test("hourly loads match the phone's calculator (shared fixture)", () => {
  const fixture = JSON.parse(fs.readFileSync(
      path.join(__dirname, "../../test/fixtures/calendar_load_cases.json"), "utf8"));
  for (const c of fixture.cases) {
    const items = c.events.map(([s, e, rating], i) => ({id: `e${i}`, start: s * MIN, end: e * MIN, rating}));
    const loads = hourlyLoads(items, 0, c.hours * 60 * MIN, c.asOf * MIN)
        .slice(0, c.expected.length).map((h) => round1(h.load));
    assert.deepEqual(loads, c.expected, c.name);
  }
});

function round1(value) {
  return Math.round(value * 10) / 10;
}

test("physical load is Effort's physical points without the cap", () => {
  assert.deepEqual(physicalLoad({workouts: [{name: "HIIT", minutes: 120}]}), {points: 42, source: "exercise"});
  assert.deepEqual(physicalLoad({healthMinutes: 30}), {points: 6, source: "exercise"});
  assert.deepEqual(physicalLoad({activeCalories: 900, usualCalories: 500}), {points: 8, source: "calories"});
  assert.deepEqual(physicalLoad({}), {points: 0, source: null});
});

test("logged activities count only the minutes Health didn't record", () => {
  // No watch: the whole 20 minutes count.
  assert.deepEqual(loggedWorkouts([{name: "CINDY", minutes: 20}], null), [{name: "CINDY", minutes: 20}]);
  assert.deepEqual(loggedWorkouts([{name: "CINDY", minutes: 20}], 0), [{name: "CINDY", minutes: 20}]);
  // The watch recorded 89 minutes: a logged 60-minute game adds nothing.
  assert.deepEqual(loggedWorkouts([{name: "Basketball", minutes: 60}], 89), []);
  // Health covered 30 of 50 logged minutes: the other 20 count.
  assert.deepEqual(loggedWorkouts([{name: "Run", minutes: 30}, {name: "Swim", minutes: 20}], 30), [{name: "Swim", minutes: 20}]);
  assert.deepEqual(loggedWorkouts([{name: "Run", minutes: 50}], 30), [{name: "Run", minutes: 20}]);
});

test("a logged activity re-runs Effort", () => {
  assert.equal(effortInputsChanged({exercise_time: {workoutMinutes: 0}}, {exercise_time: {workoutMinutes: 20}}), true);
});
