"use strict";

const test = require("node:test");
const assert = require("node:assert");
const {briefText, dayFacts, writeBrief, localNow, dayBounds,
  sendMorningBriefs, linkCalendar, CALENDAR_SCOPE} =
  require("../morning_brief");

const tz = "Asia/Bangkok"; // UTC+7, no daylight saving
const at = (hhmm) => new Date(`2026-12-05T${hhmm}:00+07:00`);
const block = (title, from, to) => ({title, start: at(from), end: at(to)});

test("names what's first, the first clash and Capacity", () => {
  const text = briefText({
    blocks: [block("Lunch with Marco", "12:00", "13:00"),
      block("Product sync", "10:00", "10:30"),
      block("Design review", "12:30", "13:30")],
    allDay: [], events: 3, priorities: ["Q4 doc", "Book dentist"],
    capacity: 72, timeZone: tz,
  });
  assert.equal(text.title, "Today: 3 events, 2 priorities");
  assert.equal(text.body, "First up: Product sync at 10 AM. " +
    "Design review overlaps Lunch with Marco. Capacity 72.");
});

test("calls out three hours booked back to back", () => {
  const text = briefText({
    blocks: [block("A", "13:00", "14:00"), block("B", "14:10", "15:00"),
      block("C", "15:00", "16:30")],
    allDay: ["Mum's birthday"], events: 3, priorities: [], capacity: null,
    timeZone: tz,
  });
  assert.equal(text.title, "Today: 3 events");
  assert.equal(text.body, "First up: A at 1 PM. Booked solid 1 PM–4:30 PM. " +
    "Also today: Mum's birthday.");
});

test("an empty day leads with the top priority, or says it is clear", () => {
  const some = briefText({blocks: [], allDay: [], events: 0,
    priorities: ["Q4 doc"], capacity: null, timeZone: tz});
  assert.equal(some.title, "Today: 1 priority");
  assert.equal(some.body, "Nothing booked. Top priority: Q4 doc.");
  const none = briefText({blocks: [], allDay: [], events: 0, priorities: [],
    capacity: 64, timeZone: tz});
  assert.equal(none.title, "A clear day");
  assert.equal(none.body, "Nothing booked and no priorities yet. Capacity 64.");
});

test("local days and their bounds, across a daylight-saving change", () => {
  assert.deepEqual(localNow(new Date("2026-12-05T00:30:00Z"), tz),
      {day: "2026-12-05", minutes: 7 * 60 + 30});
  const bangkok = dayBounds("2026-12-05", tz);
  assert.equal(bangkok.start.toISOString(), "2026-12-04T17:00:00.000Z");
  assert.equal(bangkok.end.toISOString(), "2026-12-05T17:00:00.000Z");
  // New York springs forward on 2026-03-08: that day is 23 hours long.
  const spring = dayBounds("2026-03-08", "America/New_York");
  assert.equal(spring.start.toISOString(), "2026-03-08T05:00:00.000Z");
  assert.equal(spring.end.toISOString(), "2026-03-09T04:00:00.000Z");
});

/**
 * A user for sendMorningBriefs: [scores] maps day -> capacity; updates,
 * pushes and Vivordo AI messages are recorded in [log].
 * @param {string} id User id.
 * @param {object} brief preferences.morningBrief.
 * @param {object} options {sentDay, scores, aiConsent, log}.
 * @return {object} A fake user snapshot.
 */
function fakeUser(id, brief, {sentDay, scores = {}, aiConsent, log}) {
  const doc = (day, data) => ({id: day, get: (f) => data[f]});
  const empty = {get: async () => ({docs: []}),
    where: () => ({get: async () => ({docs: []})})};
  return {
    id,
    get: (path) => ({"morningBriefSentDay": sentDay, "aiConsent": aiConsent,
      "preferences.morningBrief": brief})[path],
    ref: {
      update: async (v) => log.updates.push([id, v]),
      get: async () => ({data: () => ({})}),
      collection: (name) => {
        if (name === "scores_daily") {
          const docs = Object.entries(scores)
              .map(([day, capacity]) => doc(day, {capacity}));
          const query = {where: () => query, get: async () => ({docs})};
          return query;
        }
        if (name === "notification_tokens") {
          return {get: async () => ({docs: [{get: () => `token-${id}`}]})};
        }
        if (name === "messages") {
          return {add: async (m) => log.messages.push([id, m])};
        }
        return {get: async () => ({docs: []}),
          doc: () => ({get: async () => ({get: () => undefined}),
            collection: () => empty})};
      },
    },
  };
}

/**
 * A Firestore with just these users.
 * @param {object[]} users fakeUser()s.
 * @return {object} A fake db.
 */
function fakeDb(users) {
  return {collection: (name) => name === "users" ? {
    where: () => ({get: async () => ({docs: users})}),
    doc: (id) => users.find((u) => u.id === id).ref,
  } : {doc: () => ({get: async () => ({get: () => undefined})})}};
}

const fakeMessaging = (log) => ({sendEachForMulticast: async (m) => {
  log.pushes.push(m);
  return {responses: [{success: true}]};
}});

test("waits for today's Capacity, but not forever or for no one", async () => {
  const log = {updates: [], messages: [], pushes: []};
  const final = {score: 70, provisional: false};
  const early = {score: 64, provisional: true};
  const at = (h, m = 0) => ({enabled: true, minutes: h * 60 + m, timeZone: tz});
  const users = [
    fakeUser("ready", at(7), {scores: {"2026-12-05": final,
      "2026-12-06": {...final, sleepHours: 6.5}}, log}),
    fakeUser("waiting", at(7), {scores: {"2026-12-05": final,
      "2026-12-06": early}, log}),
    fakeUser("deadline", at(4, 15), {scores: {"2026-12-05": final}, log}),
    fakeUser("noSleepData", at(7), {scores: {"2026-12-05": early}, log}),
    fakeUser("early", at(9), {log}),
    fakeUser("sent", at(7), {sentDay: "2026-12-06", log}),
    fakeUser("tooLate", at(4), {log}),
    fakeUser("badZone", {...at(7), timeZone: "Mars/Base"}, {log}),
  ];
  // 7:30 AM in Bangkok.
  const sent = await sendMorningBriefs({db: fakeDb(users),
    messaging: fakeMessaging(log), client: null, secret: "secret",
    fetchImpl: async () => assert.fail("no calendar link")},
  new Date("2026-12-06T00:30:00Z"));
  assert.equal(sent, 3);
  assert.deepEqual(log.updates.map(([id]) => id).sort(),
      ["deadline", "noSleepData", "ready"]);
  // No Vivordo AI consent: the template, opening My Day, with Capacity
  // only when it's final.
  const ready = log.pushes.find((p) => p.tokens[0] === "token-ready");
  assert.equal(ready.notification.body,
      "Nothing booked and no priorities yet. Capacity 70.");
  assert.equal(ready.data.screen, "my_day");
  const deadline = log.pushes.find((p) => p.tokens[0] === "token-deadline");
  assert.equal(deadline.notification.body,
      "Nothing booked and no priorities yet.");
  assert.deepEqual(log.messages, []);
});

test("with consent, Claude writes it and the push opens the chat",
    async () => {
      const log = {updates: [], messages: [], pushes: []};
      const asked = [];
      const client = {messages: {create: async (request) => {
        asked.push(JSON.parse(request.messages[0].content));
        return {stop_reason: "end_turn", usage: {}, content: [{type: "text",
          text: JSON.stringify({title: "A clear Sunday",
            body: "Nothing booked. Capacity 70, about your usual.",
            message: "Nothing on the calendar today.\n\nCapacity is 70.",
            suggestions: ["Plan my morning", "Looks good", ""]})}]};
      }}};
      const users = [fakeUser("u", {enabled: true, minutes: 420,
        timeZone: tz}, {aiConsent: {granted: true, version: 2},
        scores: {"2026-12-05": {score: 70}, "2026-12-06": {score: 70}}, log})];
      await sendMorningBriefs({db: fakeDb(users),
        messaging: fakeMessaging(log), client, secret: "s",
        fetchImpl: async () => assert.fail("no calendar link")},
      new Date("2026-12-06T00:30:00Z"));
      assert.equal(asked[0].capacity.score, 70);
      assert.equal(asked[0].now, "7:30 AM");
      assert.equal(log.pushes[0].notification.title, "A clear Sunday");
      assert.equal(log.pushes[0].data.screen, "ai_chat");
      const [, message] = log.messages[0];
      assert.equal(message.role, "assistant");
      assert.deepEqual(message.suggestions, ["Plan my morning", "Looks good"]);
      assert.equal(message.conversationId, "brief-2026-12-06");
    });

test("Claude's answer is dropped when it breaks the limits", async () => {
  const reply = (brief) => ({messages: {create: async () => ({
    stop_reason: "end_turn", usage: {},
    content: [{type: "text", text: JSON.stringify(brief)}]})}});
  const ok = {title: "Big afternoon", body: "Short.", message: "Hi.",
    suggestions: []};
  assert.deepEqual(await writeBrief(reply(ok), {}), ok);
  assert.equal(await writeBrief(reply({...ok, title: "x".repeat(61)}), {}),
      null);
  assert.equal(await writeBrief(reply({...ok, body: ""}), {}), null);
  assert.equal(await writeBrief({messages: {create: async () => {
    throw new Error("overloaded");
  }}}, {}), null);
});

test("day facts: past events dropped, clashes, runs and free time", () => {
  const event = (summary, from, to) => ({summary,
    start: {dateTime: at(from).toISOString()},
    end: {dateTime: at(to).toISOString()}});
  const ts = (hhmm) => ({toDate: () => at(hhmm)});
  const {facts, template} = dayFacts({
    events: [event("Gym", "06:00", "07:00"),
      event("Stand-up", "09:00", "09:15"),
      event("Design review", "13:00", "14:00"),
      event("Planning", "14:00", "15:30"),
      event("Retro", "15:00", "16:00"),
      {summary: "Mum's birthday", start: {date: "2026-12-05"}}],
    open: [{title: "Q4 doc", stored: "2026-12-02",
      planning: {effort: "demanding", minutes: 120}},
    {title: "Call bank", stored: "2026-12-05", sourceStart: ts("17:00")}],
    capacity: {score: 58, usual: 70}, day: "2026-12-05", timeZone: tz,
    now: at("07:30"),
  });
  assert.deepEqual(facts.events.map((e) => e.title),
      ["Stand-up", "Design review", "Planning", "Retro"]);
  assert.deepEqual(facts.clashes, ["Retro overlaps Planning"]);
  assert.deepEqual(facts.backToBack, ["1 PM–4 PM"]);
  assert.deepEqual(facts.freeTime, ["8 AM–9 AM", "9:15 AM–1 PM", "4 PM–5 PM"]);
  assert.deepEqual(facts.allDay, ["Mum's birthday"]);
  assert.deepEqual(facts.priorities, [
    {title: "Call bank", scheduled: "5 PM"},
    {title: "Q4 doc", effort: "demanding", minutes: 120,
      carriedOverDays: 3}]);
  assert.equal(facts.today, "Saturday, December 5");
  assert.equal(template.events, 4);
});

test("linking stores the token and marks the user linked", async () => {
  const writes = [];
  const db = {collection: (name) => ({doc: (id) => ({set: async (data) => {
    writes.push({name, id, data});
  }})})};
  const fetchImpl = (scope) => async () => ({ok: true, json: async () => ({
    "refresh_token": "r", scope})});
  await linkCalendar(db, "u", "code", "secret",
      fetchImpl(`openid ${CALENDAR_SCOPE}`));
  assert.deepEqual(writes.map((w) => w.name),
      ["google_calendar_credentials", "users"]);
  assert.equal(writes[1].data.calendarServerLinked, true);

  writes.length = 0;
  await assert.rejects(linkCalendar(db, "u", "code", "secret",
      fetchImpl("openid")));
  assert.equal(writes.length, 0);
});
