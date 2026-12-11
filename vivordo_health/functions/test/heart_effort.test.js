"use strict";
/* eslint-disable max-len, require-jsdoc */
const test = require("node:test");
const assert = require("node:assert/strict");
const {heartReadings, heartFactor, heartFactors} = require("../heart_effort");
const {computeEffort} = require("../effort");

const MIN = 60000;
const DAY = 24 * 60 * MIN;
const dayStart = Date.UTC(2026, 11, 3, 7); // midnight in Edmonton (MST)
const at = (h, m = 0) => dayStart + h * 60 * MIN + m * MIN;
// Seven earlier days at 70 bpm (65–75) from 1 to 4 PM.
const history = [];
for (let d = 1; d <= 7; d++) {
  for (let m = 13 * 60; m < 16 * 60; m += 5) {
    history.push({t: dayStart - d * DAY + m * MIN, bpm: 65 + (m % 11), dayStart: dayStart - d * DAY});
  }
}
const minutes = (from, to, bpm) => {
  const out = [];
  for (let t = from; t < to; t += MIN) out.push({t, bpm: typeof bpm === "function" ? bpm(t) : bpm});
  return out;
};
const meeting = {start: at(14), end: at(15), dayStart, history};

test("well above usual the whole time: +50%", () => {
  const r = heartFactor({...meeting, today: minutes(at(14), at(15), 100)});
  assert.equal(r.reason, "up");
  assert.equal(r.factor, 1.5);
  assert.equal(r.above, 60);
});

test("just above for half of it: +12.5%", () => {
  const r = heartFactor({...meeting, today: minutes(at(14), at(15), (t) => t < at(14, 30) ? 80 : 70)});
  assert.equal(r.reason, "up");
  assert.ok(Math.abs(r.factor - 1.125) < 1e-9);
});

test("calmer than usual: −20%", () => {
  const r = heartFactor({...meeting, today: minutes(at(14), at(15), 60)});
  assert.equal(r.reason, "calm");
  assert.equal(r.factor, 0.8);
});

test("around your usual: as planned", () => {
  const r = heartFactor({...meeting, today: minutes(at(14), at(15), 70)});
  assert.equal(r.reason, "usual");
  assert.equal(r.factor, 1);
});

test("band off for most of it, or too few readings: counts as planned", () => {
  const partial = heartFactor({...meeting, today: minutes(at(14), at(14, 20), 100)});
  assert.equal(partial.reason, "thin");
  assert.equal(partial.factor, null);
  const watch = [0, 12, 24, 36, 48].map((m) => ({t: at(14, m), bpm: 100}));
  assert.equal(heartFactor({...meeting, today: watch}).reason, "up", "a watch's readings spread over it count");
  assert.equal(heartFactor({...meeting, today: watch.slice(0, 3)}).reason, "thin");
});

test("no usual to compare with: counts as planned", () => {
  const r = heartFactor({...meeting, history: history.slice(0, 10), today: minutes(at(14), at(15), 100)});
  assert.equal(r.reason, "no-usual");
  assert.equal(r.factor, null);
});

test("heartReadings: live wearable wins a minute over Apple Health", () => {
  const ts = (m) => new Date(at(14, m)).toISOString();
  const readings = heartReadings({heart_rate_sources: {
    apple_health: {entries: [{timestamp: ts(0), bpm: 60}, {timestamp: ts(1), bpm: 62}]},
    whoop_ble: {entries: [{timestamp: ts(0), bpm: 90}, {timestamp: ts(0), bpm: 94}]},
  }});
  assert.deepEqual(readings.map((r) => r.bpm), [92, 62]);
});

test("heartFactors: only finished events; exercise never judged; settled ones kept", async () => {
  let reads = 0;
  const readings = async () => {
    reads++;
    return {today: minutes(at(9), at(16), 100), history};
  };
  const events = [
    {start: at(14), end: at(15)},
    {start: at(15), end: at(15, 30), exercise: true},
    {start: at(15, 30), end: at(17)}, // not over yet
  ];
  const first = await heartFactors({events, dayStart, asOf: at(15, 40), readings});
  assert.equal(first.length, 2);
  assert.equal(first[0].factor, 1.5);
  assert.equal(first[0].settled, false);
  assert.equal(first[1].reason, "exercise");
  const later = await heartFactors({events, dayStart, asOf: at(18), readings, kept: [{...first[0], settled: true, factor: 1.2}]});
  assert.equal(later[0].factor, 1.2, "a settled factor is reused");
  assert.equal(reads, 2, "read again only for the event still needing one");
  const workout = await heartFactors({events: [events[0]], dayStart, asOf: at(18), readings,
    workouts: [{start: at(14, 10), end: at(14, 40)}]});
  assert.equal(workout[0].reason, "exercise");
});

test("computeEffort scales a finished event's rating by its factor", () => {
  const record = {dayStart, dayEnd: dayStart + DAY, wrapUpAt: at(17),
    events: [{start: at(14), end: at(15), rating: 50, confidence: 0.9}], priorities: []};
  const plain = computeEffort({record, asOf: at(18)});
  const hot = computeEffort({record, asOf: at(18),
    heartFactors: [{start: at(14), end: at(15), factor: 1.5, reason: "up"}]});
  assert.equal(plain.mental, 5);
  assert.equal(hot.mental, 7.5);
  assert.equal(hot.heartFactors[0].factor, 1.5);
  const unknown = computeEffort({asOf: at(18), record: {...record, events: [{start: at(14), end: at(15), rating: null}]},
    heartFactors: [{start: at(14), end: at(15), factor: 0.8, reason: "calm"}]});
  assert.equal(unknown.mental, 2.4, "an unknown event's 30 × 0.8");
});
