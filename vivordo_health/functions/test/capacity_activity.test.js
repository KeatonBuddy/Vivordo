"use strict";
/* eslint-disable max-len, require-jsdoc */
const test = require("node:test");
const assert = require("node:assert/strict");
const {sendCapacityActivityUpdates, startCapacityActivities, capacityDay} = require("../capacity_activity");

const now = new Date("2026-11-21T22:00:30Z");
const at = (iso) => ({toDate: () => new Date(iso)});
function fake(fields) {
  const log = {deleted: false, update: null};
  return {log, doc: {
    get: (key) => fields[key],
    ref: {delete: async () => (log.deleted = true), update: async (u) => (log.update = u)},
  }};
}
const dbOf = (...docs) => ({collectionGroup: (name) => ({where: (field, op, value) => {
  assert.deepEqual([name, field, op, value], ["live_activities", "nextAt", "<=", now]);
  return {get: async () => ({docs})};
}})});

test("sends the newest due step and keeps the later ones", async () => {
  const later = {at: at("2026-11-21T23:00:00Z"), left: 30};
  const {doc, log} = fake({
    token: "abc123", fcmToken: "fcm", state: JSON.stringify({left: 50, morning: 50, byTonight: 5, blocks: [{title: "Review", start: 801435600, end: 801439200, level: "heavy"}]}),
    steps: [{at: at("2026-11-21T21:00:00Z"), left: 45}, {at: at("2026-11-21T22:00:00Z"), left: 41}, later],
  });
  const messages = [];
  const sent = await sendCapacityActivityUpdates(dbOf(doc), {send: async (m) => messages.push(m)}, now);
  assert.equal(sent, 1);
  assert.equal(messages.length, 1, "the 9 PM step is already out of date");
  const [message] = messages;
  assert.equal(message.token, "fcm");
  assert.equal(message.apns.liveActivityToken, "abc123");
  assert.equal(message.notification, undefined, "silent: no banner");
  const aps = message.apns.payload.aps;
  assert.equal(aps.event, "update");
  assert.equal(aps.timestamp, Math.floor(now.getTime() / 1000));
  // The state as the phone encoded it, with only what's left changed.
  assert.deepEqual(aps["content-state"], {left: 41, morning: 50, byTonight: 5, blocks: [{title: "Review", start: 801435600, end: 801439200, level: "heavy"}]});
  assert.deepEqual(log.update, {steps: [later], nextAt: later.at});
  assert.equal(log.deleted, false);
});

test("removes the schedule once the last step has gone", async () => {
  const {doc, log} = fake({token: "t", fcmToken: "f", state: "{\"left\":9}", steps: [{at: at("2026-11-21T22:00:00Z"), left: 4}]});
  await sendCapacityActivityUpdates(dbOf(doc), {send: async () => {}}, now);
  assert.equal(log.deleted, true);
  assert.equal(log.update, null);
});

test("forgets an activity that has ended, or one it can't read", async () => {
  const ended = fake({token: "t", fcmToken: "f", state: "{}", steps: [{at: at("2026-11-21T22:00:00Z"), left: 4}]});
  const broken = fake({token: "t", fcmToken: "f", state: "not json", steps: [{at: at("2026-11-21T22:00:00Z"), left: 4}]});
  const messaging = {send: async () => {
    throw Object.assign(new Error("gone"), {code: "messaging/registration-token-not-registered"});
  }};
  const sent = await sendCapacityActivityUpdates(dbOf(ended.doc, broken.doc), messaging, now);
  assert.equal(sent, 0);
  assert.equal(ended.log.deleted, true);
  assert.equal(broken.log.deleted, true);
});

test("a failed send still moves on to the next step", async () => {
  const later = {at: at("2026-11-21T23:00:00Z"), left: 30};
  const {doc, log} = fake({token: "t", fcmToken: "f", state: "{}", steps: [{at: at("2026-11-21T22:00:00Z"), left: 4}, later]});
  const messaging = {send: async () => {
    throw Object.assign(new Error("busy"), {code: "messaging/server-unavailable"});
  }};
  assert.equal(await sendCapacityActivityUpdates(dbOf(doc), messaging, now), 0);
  assert.deepEqual(log.update, {steps: [later], nextAt: later.at});
  assert.equal(log.deleted, false);
});

test("a schedule without a token waits for the app, but not for ever", async () => {
  const step = {at: at("2026-11-21T22:00:00Z"), left: 4};
  const fresh = fake({fcmToken: "f", state: "{}", steps: [step], updatedAt: at("2026-11-21T21:30:00Z")});
  const stale = fake({fcmToken: "f", state: "{}", steps: [step], updatedAt: at("2026-11-21T15:00:00Z")});
  const sent = await sendCapacityActivityUpdates(dbOf(fresh.doc, stale.doc), {send: async () => assert.fail("no token")}, now);
  assert.equal(sent, 0);
  assert.deepEqual([fresh.log.deleted, fresh.log.update], [false, null]);
  assert.equal(stale.log.deleted, true);
});

// 8 AM in Edmonton (MST, UTC-7) on Nov 24.
const morning = new Date("2026-11-24T15:00:10Z");
const plan = {
  day: "2026-11-24", demand: 27.4,
  blocks: [{title: "Design review", startAt: at("2026-11-24T21:00:00Z"), endAt: at("2026-11-24T22:00:00Z"), level: "heavy"}],
  drops: [{at: at("2026-11-24T22:00:00Z"), booked: 7.5}, {at: at("2026-11-24T17:00:00Z"), booked: 4}],
};

test("capacityDay prices the plan against the morning's Capacity", () => {
  const {state, steps} = capacityDay(72, plan, morning);
  assert.deepEqual(state, {left: 72, morning: 72, byTonight: 45, blocks: [
    // Swift's dates: seconds since 2001.
    {title: "Design review", level: "heavy", start: 817246800, end: 817250400},
  ]});
  // 10 AM drop, the review's start, then its end with the 3 PM drop.
  assert.deepEqual(steps.map((s) => [s.at.toISOString().slice(11, 16), s.left]), [["17:00", 68], ["21:00", 68], ["22:00", 65]]);
});

function starting(fields, capacity) {
  const log = {update: null, schedule: null, deleted: false, read: null};
  const user = {collection: (name) => ({doc: (day) => ({get: async () => {
    log.read = `${name}/${day}`;
    return {get: () => capacity};
  }})})};
  const doc = {
    get: (key) => fields[key],
    ref: {
      update: async (u) => (log.update = u),
      delete: async () => (log.deleted = true),
      parent: {parent: user, doc: (id) => ({set: async (v) => (log.schedule = {id, ...v})})},
    },
  };
  const db = {collectionGroup: (name) => ({where: (field, op, value) => {
    assert.deepEqual([name, field, op, value], ["live_activities", "startUtcHours", "array-contains", 15]);
    return {get: async () => ({docs: [doc]})};
  }})};
  return {db, log};
}
const startDoc = {plan, startToken: "start", fcmToken: "fcm", utcOffsetMinutes: -420};

test("starts the morning's activity once Capacity is in, and leaves its schedule", async () => {
  const {db, log} = starting(startDoc, {score: 72.2, provisional: false});
  const messages = [];
  const started = await startCapacityActivities(db, {send: async (m) => messages.push(m)}, morning);
  assert.equal(started, 1);
  assert.equal(log.read, "scores_daily/2026-11-24");
  const [message] = messages;
  assert.equal(message.token, "fcm");
  assert.equal(message.apns.liveActivityToken, "start");
  const aps = message.apns.payload.aps;
  assert.equal(aps.event, "start");
  assert.equal(aps["attributes-type"], "CapacityActivityAttributes");
  assert.deepEqual(aps.attributes, {day: "2026-11-24"});
  assert.deepEqual(aps.alert, {title: "Today's Capacity: 72", body: "1 thing on your plan today."});
  assert.equal(aps["content-state"].left, 72);
  assert.deepEqual(log.update, {startedDay: "2026-11-24"});
  assert.equal(log.schedule.id, "capacity");
  assert.equal(log.schedule.token, undefined, "the app adds it");
  assert.deepEqual(JSON.parse(log.schedule.state), aps["content-state"]);
  assert.equal(log.schedule.steps.length, 3);
  assert.deepEqual(log.schedule.nextAt, new Date("2026-11-24T17:00:00Z"));
});

test("doesn't start without today's plan, twice, or before sleep is in", async () => {
  const send = {send: async () => assert.fail("not sent")};
  for (const [fields, capacity] of [
    [{...startDoc, plan: {...plan, day: "2026-11-23"}}, {score: 72}],
    [{...startDoc, startedDay: "2026-11-24"}, {score: 72}],
    [{...startDoc, startToken: undefined}, {score: 72}],
    [startDoc, {score: 72, provisional: true}],
    [startDoc, undefined],
  ]) {
    const {db, log} = starting(fields, capacity);
    assert.equal(await startCapacityActivities(db, send, morning), 0);
    assert.deepEqual([log.update, log.schedule], [null, null]);
  }
});

test("a failed start is tried again next hour; a dead token is forgotten", async () => {
  const fail = (code) => ({send: async () => {
    throw Object.assign(new Error(code), {code});
  }});
  const busy = starting(startDoc, {score: 72});
  assert.equal(await startCapacityActivities(busy.db, fail("messaging/server-unavailable"), morning), 0);
  assert.deepEqual([busy.log.update, busy.log.deleted], [null, false]);
  const gone = starting(startDoc, {score: 72});
  await startCapacityActivities(gone.db, fail("messaging/registration-token-not-registered"), morning);
  assert.equal(gone.log.deleted, true);
});
