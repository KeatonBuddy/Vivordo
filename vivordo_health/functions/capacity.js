"use strict";

// Capacity: the energy someone has today, 0–100 (docs/scores.md §4).
// Each ingredient is a 0–100 sub-score, mostly against the person's own
// 90-day normal. Wellness estimate, not a medical score.

const crypto = require("node:crypto");
const {isDeepStrictEqual} = require("node:util");
const {validDay} = require("./metrics_summary");
const {RESTING_HR_KINDS, hrvReadings, restingHrReadings, pickHrv} =
  require("./hrv");
const {trainingLoadFor, shouldNotify, notifyStrained} =
  require("./training_load");

const VERSION = 2; // 2: a big day lowers Recovery for 3 days
const WEIGHTS = {sleep: 45, body: 35, recovery: 20, checkIn: 15};
// A big day (docs/scores.md §4): a day's load at least 2× the person's
// usual on active days and at least a minimum (about an hour of moderate
// exercise), once there are 14 active days to know the usual. Load is
// heart-rate TRIMP (activity_load.js) for people with 14 active days of it,
// else Effort's uncapped physical points; the two are never mixed.
const BIG_DAY_RATIO = 2;
const BIG_DAY_MIN = {heart: 40, minutes: 12};
const MIN_ACTIVE_DAYS = 14;
const BIG_DAY_FADE = [1, 0.5, 0.25]; // yesterday, 2 days ago, 3 days ago
// Body sub-score at about the person's normal: recovered, so a big day
// costs half.
const BODY_RECOVERED = 65;
const NEUTRAL_BODY = 70; // a normal night
const HISTORY_DAYS = 90;
const MIN_BASELINE = 7; // HRV / resting HR readings needed for a normal
// A resting HR this far from the person's normal is treated as a bad reading
// (a partial day, a daytime value) and left out, unless HRV is down with it
// (HRV_LOW): then the body really is off.
const RESTING_HR_LIMIT = 12;
const HRV_LOW = 0.8;
// Body under strain: HRV at most 70% of its normal and resting HR at least
// 8 bpm over its normal on the same night. Capacity is capped, so a good
// night's sleep can't hide it (2026-11-30: HRV 34 against 92 and resting HR
// 83 against 49 still scored 49).
const STRAIN = {hrv: 0.7, restingHr: 8, cap: 30};
const DAY_MS = 86400000;

const median = (values) => {
  const sorted = [...values].sort((a, b) => a - b);
  const mid = sorted.length >> 1;
  return sorted.length % 2 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2;
};
const clamp = (value) => Math.min(100, Math.max(0, value));
const finite = (value) => typeof value === "number" && Number.isFinite(value);

/**
 * Minutes between two clock times, the short way round midnight.
 * @param {number} a Minutes after midnight.
 * @param {number} b Minutes after midnight.
 * @return {number} 0–720.
 */
function clockGap(a, b) {
  const gap = Math.abs(a - b) % 1440;
  return Math.min(gap, 1440 - gap);
}

/**
 * Average clock time of bedtimes that straddle midnight (circular mean).
 * @param {number[]} minutes Minutes after midnight.
 * @return {number} Minutes after midnight.
 */
function usualClockTime(minutes) {
  let x = 0;
  let y = 0;
  for (const m of minutes) {
    x += Math.cos(m / 1440 * 2 * Math.PI);
    y += Math.sin(m / 1440 * 2 * Math.PI);
  }
  const angle = Math.atan2(y, x);
  return ((angle / (2 * Math.PI)) * 1440 + 1440) % 1440;
}

/**
 * The person's sleep need: 90-day median, kept within 7–9 h; 8 h until
 * there are 14 nights.
 * @param {number[]} nights Hours slept on earlier nights.
 * @return {number} Hours.
 */
function sleepNeed(nights) {
  if (nights.length < 14) return 8;
  return Math.min(9, Math.max(7, median(nights)));
}

/**
 * Recovery points a big day costs, from its load against the usual: 2× →
 * 40, 3× → 70, 4× or more → 90, straight lines between. Recovery is 20 of
 * Capacity's 115 weight, so that's about 7, 12 and 15 Capacity points.
 * @param {number} ratio The day's load / the usual.
 * @return {number} Recovery points, 0 below 2×.
 */
function bigDayPenalty(ratio) {
  if (ratio < BIG_DAY_RATIO) return 0;
  if (ratio <= 3) return 40 + 30 * (ratio - 2);
  return Math.min(90, 70 + 20 * (ratio - 3));
}

/**
 * What counts as a big day for someone: the usual it's measured against
 * (at least half the minimum, so for someone who rarely exercises an hour
 * reads as 2×, not 10×) and the load that crosses it.
 * @param {number} usual Median load on active days.
 * @param {number} minimum The kind's minimum (BIG_DAY_MIN).
 * @return {object} {base, threshold}.
 */
function bigDayScale(usual, minimum) {
  const base = Math.max(usual, minimum / BIG_DAY_RATIO);
  return {base, threshold: Math.max(BIG_DAY_RATIO * base, minimum)};
}

/**
 * The strongest big day in the last 3, faded: full the next day, then half,
 * then a quarter. Each day is judged against the usual of its own kind
 * (heart-rate load on a measured day, minutes otherwise), never mixed.
 * @param {Array<object|null>} days For 1, 2 and 3 days ago: {load, usual,
 *   minimum, kind}, or null when there's nothing to judge it by.
 * @return {object|null} {daysAgo, ratio, penalty, kind}, or null.
 */
function strongestBigDay(days) {
  let best = null;
  days.forEach((d, i) => {
    if (!d || !finite(d.usual) || d.usual <= 0 || !finite(d.load) ||
        d.load < d.minimum) return;
    const ratio = d.load / bigDayScale(d.usual, d.minimum).base;
    const penalty = bigDayPenalty(ratio) * BIG_DAY_FADE[i];
    if (penalty > 0 && (!best || penalty > best.penalty)) {
      best = {daysAgo: i + 1, ratio, penalty, ...(d.kind && {kind: d.kind})};
    }
  });
  return best;
}

/**
 * [strongestBigDay] when every day is the same kind.
 * @param {Array<number|null>} recent Loads for 1, 2 and 3 days ago.
 * @param {number|null} usual Median load on active days, or null.
 * @param {number} minimum The kind's minimum (BIG_DAY_MIN).
 * @return {object|null} {daysAgo, ratio, penalty}, or null.
 */
function bigDayEffect(recent, usual, minimum = BIG_DAY_MIN.minutes) {
  return strongestBigDay(recent.map((load) => ({load, usual, minimum})));
}

/**
 * Capacity for one day.
 * @param {object} input
 * @param {object} input.today {sleepHours, bedtimeMin, wakeMin, hrv, hrvKind,
 *   restingHr, restingHrKind, yesterdayEffort, usualEffort, checkInFeel,
 *   checkInSleep,
 *   bigDay ({day, ratio, penalty} from bigDayEffect), activityUsual};
 *   any may be null. bedtimeMin and wakeMin are minutes after midnight in
 *   a fixed clock (UTC is fine: only gaps between them are used).
 * @param {object[]} input.history Earlier days in the last 90, any order:
 *   {sleepHours, bedtimeMin, wakeMin, hrv, restingHr}; hrv and restingHr of
 *   today's
 *   kind only (see pickHrv in hrv.js).
 * @return {object|null} Capacity record, or null when there is no sleep,
 *   no measured body data and no check-in (never guessed).
 */
function computeCapacity({today, history}) {
  const nights = history.map((d) => d.sleepHours)
      .filter((h) => finite(h) && h > 0);
  const need = sleepNeed(nights);

  let sleep = null;
  let bedtimeOffsetMin = null;
  let wakeOffsetMin = null;
  if (finite(today.sleepHours) && today.sleepHours > 0) {
    sleep = 100 * Math.min(1, today.sleepHours / need);
    if (today.sleepHours < 5) sleep *= 0.7;
    // How far a clock time is from its usual over the last 14 nights,
    // signed (later is positive), around midnight.
    const offset = (key) => {
      const recent = history.slice(-14).map((d) => d[key]).filter(finite);
      if (!finite(today[key]) || recent.length < 5) return null;
      const diff = today[key] - usualClockTime(recent);
      return Math.round(((diff % 1440) + 2160) % 1440 - 720);
    };
    const bedtimeSigned = offset("bedtimeMin");
    bedtimeOffsetMin = bedtimeSigned === null ? null : Math.abs(bedtimeSigned);
    // A lie-in shifts the body clock as much as a late night (social jet
    // lag), and sleep capped at the need wouldn't show it otherwise. A
    // late night and a lie-in count once. Signed, so a lie-in (positive)
    // can be told from an early start.
    wakeOffsetMin = offset("wakeMin");
    if (Math.max(bedtimeOffsetMin ?? 0, Math.abs(wakeOffsetMin ?? 0)) > 60) {
      sleep -= 10;
    }
    sleep = clamp(sleep);
  }

  const normal = (key) => {
    const values = history.map((d) => d[key]).filter(finite);
    return values.length >= MIN_BASELINE ? median(values) : null;
  };
  const hrvNormal = normal("hrv");
  const restingHrNormal = normal("restingHr");
  let bodyParts = [];
  if (finite(today.hrv) && hrvNormal) {
    bodyParts.push(clamp(70 + 100 * (today.hrv / hrvNormal - 1)));
  }
  const hrvRatio = finite(today.hrv) && hrvNormal ?
    today.hrv / hrvNormal : null;
  const restingHrIgnored = finite(today.restingHr) &&
    restingHrNormal !== null &&
    Math.abs(today.restingHr - restingHrNormal) > RESTING_HR_LIMIT &&
    !(today.restingHr > restingHrNormal && hrvRatio !== null &&
      hrvRatio <= HRV_LOW);
  const bodyStrain = hrvRatio !== null && hrvRatio <= STRAIN.hrv &&
    finite(today.restingHr) && restingHrNormal !== null &&
    today.restingHr - restingHrNormal >= STRAIN.restingHr;
  if (finite(today.restingHr) && restingHrNormal && !restingHrIgnored) {
    bodyParts.push(clamp(70 - 6 * (today.restingHr - restingHrNormal)));
  }
  const checkInParts = [today.checkInFeel, today.checkInSleep].filter(finite);
  const checkIn = checkInParts.length ?
    clamp(checkInParts.reduce((a, b) => a + b) / checkInParts.length) : null;
  // Without sleep or a check-in, one body reading would decide the whole
  // score, so it takes both HRV and resting HR (never guessed from one).
  if (sleep === null && checkIn === null && bodyParts.length < 2) {
    bodyParts = [];
  }
  const bodyMeasured = bodyParts.length > 0;
  if (sleep === null && !bodyMeasured && checkIn === null) return null;
  // With only a check-in, the assumed neutral body would dilute the one real
  // signal, so it is left out until sleep or body data arrives.
  const body = bodyMeasured ?
    bodyParts.reduce((a, b) => a + b) / bodyParts.length :
    sleep === null ? null : NEUTRAL_BODY;

  // Recovery: yesterday's Effort above the usual, or a big day in the last
  // 3 (halved when the body is already back at its normal), whichever
  // costs more, so one day is never counted twice.
  const effortExcess = finite(today.yesterdayEffort) &&
    finite(today.usualEffort) ?
    Math.max(0, today.yesterdayEffort - today.usualEffort) : null;
  let bigDay = null;
  if (today.bigDay) {
    const halved = bodyMeasured && body >= BODY_RECOVERED;
    bigDay = {day: today.bigDay.day, ratio: today.bigDay.ratio,
      penalty: today.bigDay.penalty * (halved ? 0.5 : 1), halved,
      kind: today.bigDay.kind ?? "minutes"};
  }
  const recovery = effortExcess === null && bigDay === null ? null :
    clamp(100 - Math.max(effortExcess ?? 0, bigDay?.penalty ?? 0));

  const parts = {sleep, body, recovery, checkIn};
  let total = 0;
  let weight = 0;
  for (const [name, value] of Object.entries(parts)) {
    if (value === null) continue;
    total += WEIGHTS[name] * value;
    weight += WEIGHTS[name];
  }
  let score = Math.round(total / weight);
  if (bodyStrain) score = Math.min(score, STRAIN.cap);
  const round1 = (value) => value === null ? null : Math.round(value * 10) / 10;
  return {
    score,
    label: score >= 80 ? "high" : score >= 50 ? "moderate" : "low",
    version: VERSION,
    provisional: sleep === null, // recalculates when last night's sleep syncs
    parts: {sleep: round1(sleep), body: round1(body),
      recovery: round1(recovery), checkIn: round1(checkIn)},
    bodyMeasured,
    sleepHours: finite(today.sleepHours) ? today.sleepHours : null,
    sleepNeed: need,
    // False while the need is still the 8 h placeholder (under 14 nights),
    // so screens don't call it "your need" (docs/scores.md §4).
    sleepNeedSettled: nights.length >= 14,
    bedtimeOffsetMin,
    wakeOffsetMin,
    hrv: finite(today.hrv) ? today.hrv : null,
    hrvKind: finite(today.hrv) ? today.hrvKind ?? null : null,
    hrvNormal,
    restingHr: finite(today.restingHr) ? today.restingHr : null,
    // "resting" (Health's or the wearable's) or "sleeping" (the night's low).
    restingHrKind: finite(today.restingHr) ?
      today.restingHrKind ?? "resting" : null,
    restingHrNormal,
    restingHrIgnored,
    bodyStrain,
    // The morning check-in's "how do you feel" (0–100), for the weekly
    // review's mood; null without a check-in.
    checkInFeel: finite(today.checkInFeel) ? today.checkInFeel : null,
    bigDay: bigDay && {...bigDay, ratio: round1(bigDay.ratio),
      penalty: round1(bigDay.penalty)},
    activityUsual: today.activityUsual ?? null,
  };
}

/**
 * The inputs Capacity reads from a metrics_daily document.
 * @param {object} data metrics_daily document data.
 * @return {object} {sleepHours, bedtimeMin, wakeMin, hrvReadings,
 *   restingHrReadings,
 *   checkInFeel, checkInSleep}.
 */
function capacityInputs(data) {
  const clockMin = (time) => {
    const date = typeof time?.toDate === "function" ? time.toDate() : null;
    return date ? date.getUTCHours() * 60 + date.getUTCMinutes() : null;
  };
  const checkIn = data?.morning_check_in;
  return {
    sleepHours: finite(data?.sleep?.avg) ? data.sleep.avg : null,
    bedtimeMin: clockMin(data?.sleep?.bedtime),
    wakeMin: clockMin(data?.sleep?.wakeTime),
    hrvReadings: hrvReadings(data),
    restingHrReadings: restingHrReadings(data),
    checkInFeel: finite(checkIn?.feel) ? checkIn.feel : null,
    checkInSleep: finite(checkIn?.sleep) ? checkIn.sleep : null,
  };
}

/**
 * Yesterday's Effort and the usual Effort (90-day median of the same
 * formula version) for Recovery from yesterday. Both null until there are
 * 7 days of Effort, so the ingredient is left out until then.
 * @param {object} user User document reference.
 * @param {string} start First day key of the window.
 * @param {string} day The Capacity day.
 * @return {Promise<object>} {yesterdayEffort, usualEffort}.
 */
async function effortContext(user, start, day) {
  const {FieldPath} = require("firebase-admin/firestore");
  const {VERSION: EFFORT_VERSION} = require("./effort");
  const snapshot = await user.collection("scores_daily")
      .where(FieldPath.documentId(), ">=", start)
      .where(FieldPath.documentId(), "<", day)
      .select("effort")
      .get();
  const totals = new Map();
  for (const doc of snapshot.docs) {
    const effort = doc.get("effort");
    if (effort?.version === EFFORT_VERSION && finite(effort.total)) {
      totals.set(doc.id, effort.total);
    }
  }
  const yesterday = new Date(Date.parse(`${day}T00:00:00Z`) - DAY_MS)
      .toISOString().slice(0, 10);
  if (totals.size < 7 || !totals.has(yesterday)) {
    return {yesterdayEffort: null, usualEffort: null};
  }
  return {
    yesterdayEffort: totals.get(yesterday),
    usualEffort: median([...totals.values()]),
  };
}

/**
 * Each earlier day's load in both kinds and their usuals on active days:
 * heart-rate load (scores_daily activityLoad, TRIMP), counted once there
 * are 14 active days of it, and Effort's physical points (effort.js
 * physicalLoad) from workouts, Health exercise minutes and active calories,
 * read directly so the usual exists from the start. A recent day uses
 * heart-rate load when it was measured, minutes otherwise (a watch left
 * off), each against its own usual.
 * @param {object} user User document reference.
 * @param {object[]} metricsDocs The window's metrics_daily snapshots.
 * @param {string} start First day key of the window.
 * @param {string} day The Capacity day.
 * @return {Promise<object>} {bigDay, activityUsual: {heart, minutes}, each
 *   {usual, base, threshold} or null}; activityUsual is null without
 *   either.
 */
async function physicalLoads(user, metricsDocs, start, day) {
  const {FieldPath} = require("firebase-admin/firestore");
  const {VERSION: LOAD_VERSION} = require("./activity_load");
  const scores = await user.collection("scores_daily")
      .where(FieldPath.documentId(), ">=", start)
      .where(FieldPath.documentId(), "<", day)
      .select("activityLoad", "trainingLoad")
      .get();
  const heartOn = new Map();
  let previousTraining = null;
  const yesterday = new Date(Date.parse(`${day}T00:00:00Z`) - DAY_MS)
      .toISOString().slice(0, 10);
  for (const doc of scores.docs) {
    if (doc.id === yesterday) {
      previousTraining = doc.get("trainingLoad") ?? null;
    }
    const load = doc.get("activityLoad");
    if (load?.version === LOAD_VERSION && finite(load.trimp)) {
      heartOn.set(doc.id, load.trimp);
    }
  }
  const heartActive = [...heartOn.values()].filter((v) => v > 0);
  const heartUsual = heartActive.length >= MIN_ACTIVE_DAYS ?
    median(heartActive) : null;

  const {physicalLoad, loggedWorkouts} = require("./effort");
  const workouts = await user.collection("workouts")
      .where("exerciseGoalDay", ">=", start)
      .where("exerciseGoalDay", "<", day)
      .select("activityName", "activityCategory", "exercises",
          "durationMinutes", "exerciseGoalDay")
      .get();
  const byDay = new Map();
  for (const doc of workouts.docs) {
    const key = doc.get("exerciseGoalDay");
    if (!byDay.has(key)) byDay.set(key, []);
    byDay.get(key).push({
      name: doc.get("activityName"),
      category: doc.get("activityCategory"),
      exerciseCategories: (doc.get("exercises") || [])
          .map((e) => e?.category).filter(Boolean),
      minutes: doc.get("durationMinutes"),
    });
  }
  // Logged activities (Log activity) count like workouts, less what Health
  // already recorded that day (loggedWorkouts).
  const logged = await user.collection("recent_activities")
      .where("exerciseGoalDay", ">=", start)
      .where("exerciseGoalDay", "<", day)
      .select("name", "minutes", "exerciseGoalDay")
      .get();
  const loggedByDay = new Map();
  for (const doc of logged.docs) {
    const key = doc.get("exerciseGoalDay");
    if (!loggedByDay.has(key)) loggedByDay.set(key, []);
    loggedByDay.get(key).push(doc.data());
  }
  const earlier = metricsDocs.filter((d) => validDay(d.id) && d.id < day);
  const calories = earlier.map((d) => d.get("active_calories")?.sum)
      .filter((v) => finite(v) && v > 0);
  const usualCalories = calories.length >= 7 ? median(calories) : null;
  const loadOn = new Map();
  // Days measured only by calories above the usual: more movement, but no
  // sign of strain (a long walk), so never a big day.
  const caloriesOnly = new Set();
  for (const doc of earlier) {
    const healthMinutes = doc.get("exercise_time")?.healthSum ?? null;
    const load = physicalLoad({
      workouts: [...byDay.get(doc.id) ?? [],
        ...loggedWorkouts(loggedByDay.get(doc.id) ?? [], healthMinutes)],
      healthMinutes,
      activeCalories: doc.get("active_calories")?.sum ?? null,
      usualCalories,
    });
    loadOn.set(doc.id, load.points);
    if (load.source === "calories") caloriesOnly.add(doc.id);
  }
  for (const key of new Set([...byDay.keys(), ...loggedByDay.keys()])) {
    if (!loadOn.has(key)) {
      loadOn.set(key, physicalLoad({workouts: [...byDay.get(key) ?? [],
        ...loggedWorkouts(loggedByDay.get(key) ?? [], null)]}).points);
    }
  }
  const active = [...loadOn.values()].filter((v) => v > 0);
  const minutesUsual = active.length >= MIN_ACTIVE_DAYS ?
    median(active) : null;

  const daysAgo = (k) => new Date(Date.parse(`${day}T00:00:00Z`) - k * DAY_MS)
      .toISOString().slice(0, 10);
  const effect = strongestBigDay([1, 2, 3].map((k) => {
    const key = daysAgo(k);
    if (heartUsual !== null && heartOn.has(key)) {
      return {load: heartOn.get(key), usual: heartUsual,
        minimum: BIG_DAY_MIN.heart, kind: "heart"};
    }
    return minutesUsual === null || caloriesOnly.has(key) ? null :
      {load: loadOn.get(key) ?? null, usual: minutesUsual,
        minimum: BIG_DAY_MIN.minutes, kind: "minutes"};
  }));
  const round1 = (value) => Math.round(value * 10) / 10;
  const scale = (usual, kind) => {
    if (usual === null) return null;
    const {base, threshold} = bigDayScale(usual, BIG_DAY_MIN[kind]);
    return {usual: round1(usual), base: round1(base),
      threshold: round1(threshold)};
  };
  const heart = scale(heartUsual, "heart");
  const minutes = scale(minutesUsual, "minutes");
  const base = (usual, kind) => usual === null ? null :
    bigDayScale(usual, BIG_DAY_MIN[kind]).base;
  return {
    bigDay: effect && {day: daysAgo(effect.daysAgo), ratio: effect.ratio,
      penalty: effect.penalty, kind: effect.kind},
    activityUsual: heart || minutes ? {heart, minutes} : null,
    // For the training load (training_load.js).
    loads: {heartOn, heartBase: base(heartUsual, "heart"), minutesOn: loadOn,
      minutesBase: base(minutesUsual, "minutes")},
    previousTraining,
  };
}

/**
 * Recalculates and saves a day's Capacity and training load in
 * users/{uid}/scores_daily/{day}, and sends the Strained push when it
 * starts. A day is final once it is over in every time zone; final days
 * are never rewritten.
 * @param {object} db Admin Firestore instance.
 * @param {string} uid Account ID.
 * @param {string} day Day key.
 * @param {Function} timestamp Server timestamp factory.
 * @param {Date} now Current time.
 * @param {object|null} messaging Admin Messaging (default: the app's).
 * @return {Promise<string>} Outcome.
 */
async function refreshCapacity(db, uid, day, timestamp, now = new Date(),
    messaging = null) {
  if (!validDay(day)) return "ignored";
  const user = db.doc(`users/${uid}`);
  const start = new Date(Date.parse(`${day}T00:00:00Z`) -
    HISTORY_DAYS * DAY_MS).toISOString().slice(0, 10);
  const {FieldPath} = require("firebase-admin/firestore");
  // Only the fields Capacity reads, never the heart-rate arrays.
  const snapshot = await user.collection("metrics_daily")
      .where(FieldPath.documentId(), ">=", start)
      .where(FieldPath.documentId(), "<=", day)
      .select("sleep", "hrv", "hrv_rmssd", "resting_heart_rate",
          "sleeping_heart_rate", "morning_check_in", "exercise_time",
          "active_calories")
      .get();
  let todayData = null;
  const history = [];
  for (const doc of snapshot.docs) {
    if (!validDay(doc.id)) continue;
    if (doc.id === day) todayData = doc.data();
    else history.push({day: doc.id, ...capacityInputs(doc.data())});
  }
  history.sort((a, b) => a.day.localeCompare(b.day));
  let capacity = null;
  let trainingLoad = null;
  let previousTraining = null;
  if (todayData) {
    const {loads, previousTraining: previous, ...activity} =
      await physicalLoads(user, snapshot.docs, start, day);
    const today = capacityInputs(todayData);
    const hrv = pickHrv(today.hrvReadings,
        history.map((past) => past.hrvReadings), MIN_BASELINE);
    // Both kinds listed even without a reading today, so the normal (and
    // training load's last 3 mornings) still use the kind that has one.
    const resting = pickHrv(
        {resting: null, sleeping: null, ...today.restingHrReadings},
        history.map((past) => past.restingHrReadings), MIN_BASELINE,
        RESTING_HR_KINDS);
    history.forEach((past, index) => {
      past.hrv = hrv.history[index];
      past.restingHr = resting.history[index];
    });
    today.restingHr = resting.value;
    capacity = computeCapacity({
      today: {...today, hrv: hrv.value, hrvKind: hrv.kind,
        restingHrKind: resting.kind,
        ...await effortContext(user, start, day), ...activity},
      history,
    });
    // Training load (docs/scores.md §4): this week against the usual week,
    // with the last 3 mornings' HRV and resting HR as the body's say.
    const normal = (key) => {
      const values = history.map((d) => d[key]).filter(finite);
      return values.length >= MIN_BASELINE ? median(values) : null;
    };
    const past = (k) => history.find((d) => d.day === new Date(
        Date.parse(`${day}T00:00:00Z`) - k * DAY_MS).toISOString()
        .slice(0, 10));
    previousTraining = previous;
    trainingLoad = trainingLoadFor({
      day, loads, previousState: previous?.state ?? null,
      mornings: [{hrv: hrv.value, restingHr: today.restingHr}, past(1),
        past(2)].map((m) => ({hrv: m?.hrv ?? null,
        restingHr: m?.restingHr ?? null})),
      hrvNormal: normal("hrv"), restingHrNormal: normal("restingHr"),
    });
  }

  const target = user.collection("scores_daily").doc(day);
  const deletionId = crypto.createHash("sha256").update(uid).digest("hex");
  const deletion = db.doc(`account_deletion_jobs/${deletionId}`);
  // The day is over everywhere 14 h after it ends in UTC (UTC+14).
  const final = Date.parse(`${day}T00:00:00Z`) + DAY_MS + 14 * 3600000 <
    now.getTime();
  let notify = false;
  const outcome = await db.runTransaction(async (tx) => {
    const [owner, tombstone, existing] = await Promise.all([
      tx.get(user), tx.get(deletion), tx.get(target),
    ]);
    if (!owner.exists || tombstone.exists) return "unavailable";
    const old = existing.data()?.capacity;
    if (old?.final) return "final";
    const next = capacity && {...capacity, final};
    const oldContent = old ? {...old} : null;
    if (oldContent) delete oldContent.computedAt;
    const oldLoad = existing.data()?.trainingLoad ?? null;
    // The Strained push: only for a day still under way, and carried on
    // the record so a recalculation never sends it twice.
    const lastNotified = oldLoad?.lastNotified ??
      previousTraining?.lastNotified ?? null;
    notify = !final && shouldNotify(trainingLoad,
        previousTraining?.state ?? null, lastNotified, day);
    const stamp = notify ? day : lastNotified;
    const record = trainingLoad && stamp ?
      {...trainingLoad, lastNotified: stamp} : trainingLoad;
    if (isDeepStrictEqual(next, oldContent) &&
        isDeepStrictEqual(record, oldLoad)) return "unchanged";
    // Replaces both maps whole (a deep merge would keep keys a newer
    // version dropped); the document's other fields stay.
    tx.set(target, {
      capacity: next ? {...next, computedAt: timestamp()} : null,
      trainingLoad: record,
    }, {mergeFields: ["capacity", "trainingLoad"]});
    return "written";
  });
  if (outcome === "written" && notify) {
    await notifyStrained(user,
        messaging ?? require("firebase-admin").messaging(), trainingLoad);
  }
  return outcome;
}

/**
 * Whether a metrics_daily write changed anything Capacity reads.
 * @param {object|undefined} before Previous document data.
 * @param {object|undefined} after New document data.
 * @return {boolean} True when Capacity should be recalculated.
 */
function capacityInputsChanged(before, after) {
  return !isDeepStrictEqual(capacityInputs(before), capacityInputs(after));
}

module.exports = {
  VERSION, WEIGHTS, BIG_DAY_MIN, bigDayEffect, bigDayPenalty, bigDayScale,
  strongestBigDay, computeCapacity, physicalLoads,
  capacityInputs, capacityInputsChanged, refreshCapacity, sleepNeed, clockGap,
  usualClockTime,
};
