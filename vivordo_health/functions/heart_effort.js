"use strict";

// What heart rate says a finished event took (docs/scores.md §3): its
// rating × a factor from your heart rate during it against your usual
// around that time of day. The phone's bodyReactionFor
// (lib/src/utils/body_reaction.dart) works out the usual the same way.
// Wellness estimate, not a medical score.

const MINUTE = 60000;
const HOUR = 60 * MINUTE;
const DAY = 24 * HOUR;
const MIN_READINGS = 4;
const MIN_USUAL_READINGS = 20;
const MIN_USUAL_DAYS = 3;
const SETTLE = 2 * HOUR; // late readings stop arriving by then
const UP = 0.5; // + for all of it well above usual
const ABOVE = 0.25; // + for all of it just above usual
const CALM = 0.8;
const MAX = 1.5;

const finite = (v) => typeof v === "number" && Number.isFinite(v);
const ms = (v) => typeof v?.toMillis === "function" ? v.toMillis() :
  finite(v) ? v : typeof v === "string" ? Date.parse(v) : null;

/**
 * One reading a minute from a metrics_daily document, by source
 * precedence: live wearables over a scan over older records over Apple
 * Health (mergedHeartRateHistory in heart_rate_history.dart).
 * @param {object} doc metrics_daily data.
 * @return {Array<{t: number, bpm: number}>} Sorted readings.
 */
function heartReadings(doc) {
  const byMinute = new Map();
  const add = (metric, priority) => {
    const totals = new Map();
    for (const e of metric?.entries ?? []) {
      const t = ms(e?.timestamp);
      if (!finite(t) || !finite(e.bpm)) continue;
      const key = Math.floor(t / MINUTE);
      const was = totals.get(key);
      totals.set(key, {t: was?.t ?? t, sum: (was?.sum ?? 0) + e.bpm,
        n: (was?.n ?? 0) + 1});
    }
    for (const [key, v] of totals) {
      if ((byMinute.get(key)?.priority ?? -1) > priority) continue;
      byMinute.set(key, {t: v.t, bpm: v.sum / v.n, priority});
    }
  };
  const sources = doc?.heart_rate_sources ?? {};
  const active = doc?.heart_rate;
  const live = ["whoop_ble", "fitbit_ble", "wearable_ble"];
  add(sources.apple_health, 10);
  const dedicated = active?.source === "apple_health" ?
    sources.apple_health : sources[active?.source];
  if (active && !dedicated) {
    add(active, live.includes(active.source) ? 30 :
      active.source === "apple_health" ? 10 : 15);
  }
  add(doc?.heart_rate_scan, 20);
  for (const source of live) add(sources[source], 30);
  return [...byMinute.values()].map(({t, bpm}) => ({t, bpm}))
      .sort((a, b) => a.t - b.t);
}

const quantile = (sorted, q) => {
  const at = (sorted.length - 1) * q;
  const lo = Math.floor(at);
  const hi = Math.ceil(at);
  return sorted[lo] + (sorted[hi] - sorted[lo]) * (at - lo);
};

/**
 * Heart rate's factor for one finished event.
 * @param {object} input
 * @param {number} input.start Event start (ms).
 * @param {number} input.end Event end (ms).
 * @param {number} input.dayStart The event's local midnight (ms).
 * @param {Array<{t: number, bpm: number}>} input.today That day's readings.
 * @param {Array<{t: number, bpm: number, dayStart: number}>} input.history
 *   Earlier days' readings, each with its day's local midnight.
 * @return {object} {factor (null: counts as planned), reason: "up" |
 *   "calm" | "usual" | "thin" | "no-usual", above, readings, minutes}.
 */
function heartFactor({start, end, dayStart, today, history}) {
  const minutes = Math.round((end - start) / MINUTE);
  const during = today.filter((r) => r.t >= start && r.t < end);
  const base = {readings: during.length, minutes, above: 0};
  // Enough readings, spread over at least half of it: a band taken off
  // partway through, or a watch's few readings bunched at one end, can't
  // say what the event took.
  if (during.length < MIN_READINGS ||
    during.at(-1).t - during[0].t < (end - start) / 2) {
    return {...base, factor: null, reason: "thin"};
  }
  // ponytail: minute of day from each day's midnight, so the usual window
  // drifts an hour on the two daylight-saving days.
  const from = (start - dayStart) / MINUTE - 60;
  const to = (end - dayStart) / MINUTE + 60;
  const usual = [];
  const days = new Set();
  for (const r of history) {
    const m = (r.t - r.dayStart) / MINUTE;
    if (m < from || m > to) continue;
    usual.push(r.bpm);
    days.add(r.dayStart);
  }
  if (usual.length < MIN_USUAL_READINGS || days.size < MIN_USUAL_DAYS) {
    return {...base, factor: null, reason: "no-usual"};
  }
  usual.sort((a, b) => a - b);
  // The top tenth is mostly movement.
  const trimmed = usual.slice(0, Math.ceil(usual.length * 0.9));
  const low = quantile(trimmed, 0.25);
  const high = quantile(trimmed, 0.75);
  const typical = quantile(trimmed, 0.5);
  const spread = Math.max(3, (high - low) / 1.35);
  const well = during.filter((r) => r.bpm >= high + 10).length;
  const above = during.filter((r) => r.bpm > high && r.bpm < high + 10)
      .length;
  const n = during.length;
  const result = {...base, above: well + above};
  if ((well + above) / n > 0.2) {
    return {...result, reason: "up",
      factor: Math.min(MAX, 1 + UP * well / n + ABOVE * above / n)};
  }
  const bpms = during.map((r) => r.bpm).sort((a, b) => a - b);
  const delta = quantile(bpms, 0.5) - typical;
  if (delta / spread <= -0.75 && delta <= -4) {
    return {...result, reason: "calm", factor: CALM};
  }
  return {...result, reason: "usual", factor: 1};
}

/**
 * Factors for a day's finished events. Kept ones are reused: an event's is
 * settled two hours after it ends, and the heart rate history is only read
 * when some finished event still needs one.
 * @param {object} input
 * @param {object[]} input.events Day record events: {start, end,
 *   exercise?}.
 * @param {number} input.dayStart The day's local midnight (ms).
 * @param {number} input.asOf Now (ms).
 * @param {object[]} input.kept The day's stored effort.heartFactors.
 * @param {Array<{start: number, end: number}>} input.workouts In-app
 *   workouts that day.
 * @param {Function} input.readings async () => {today, history}, as
 *   heartFactor takes them.
 * @return {Promise<object[]>} {start, end, factor, reason, above,
 *   readings, minutes, settled} per finished event.
 */
async function heartFactors({events, dayStart, asOf, kept = [], workouts = [],
  readings}) {
  const finished = events.map((e) => ({start: ms(e.start), end: ms(e.end),
    exercise: e.exercise === true}))
      .filter((e) => finite(e.start) && finite(e.end) && e.end > e.start &&
        e.end <= asOf);
  const same = (a, b) => a.start === b.start && a.end === b.end;
  let data = null;
  const out = [];
  for (const e of finished) {
    const settled = asOf >= e.end + SETTLE;
    // A raised heart rate is the point of exercise: never judged.
    if (e.exercise || workouts.some((w) => w.start < e.end &&
      w.end > e.start)) {
      out.push({start: e.start, end: e.end, factor: null, reason: "exercise",
        above: 0, readings: 0, minutes: Math.round((e.end - e.start) / MINUTE),
        settled: true});
      continue;
    }
    const old = kept.find((k) => same(k, e) && k.settled === true);
    if (old) {
      out.push(old);
      continue;
    }
    if (!data) data = await readings();
    out.push({start: e.start, end: e.end, settled,
      ...heartFactor({start: e.start, end: e.end, dayStart, ...data})});
  }
  return out;
}

/**
 * Loads the heart readings heartFactor needs: the day's and the 14 before.
 * @param {object} user Admin Firestore user document reference.
 * @param {string} day Day key.
 * @param {number} dayStart The day's local midnight (ms).
 * @return {Promise<object>} {today, history}.
 */
async function loadHeartReadings(user, day, dayStart) {
  const {FieldPath} = require("firebase-admin/firestore");
  const first = new Date(Date.parse(`${day}T00:00:00Z`) - 14 * DAY)
      .toISOString().slice(0, 10);
  const snap = await user.collection("metrics_daily")
      .where(FieldPath.documentId(), ">=", first)
      .where(FieldPath.documentId(), "<=", day)
      .select("heart_rate_sources", "heart_rate", "heart_rate_scan")
      .get();
  const today = [];
  const history = [];
  for (const doc of snap.docs) {
    if (doc.id === day) {
      today.push(...heartReadings(doc.data()));
      continue;
    }
    const back = Math.round((Date.parse(`${day}T00:00:00Z`) -
      Date.parse(`${doc.id}T00:00:00Z`)) / DAY);
    const start = dayStart - back * DAY;
    for (const r of heartReadings(doc.data())) {
      history.push({...r, dayStart: start});
    }
  }
  return {today, history};
}

module.exports = {heartReadings, heartFactor, heartFactors, loadHeartReadings};
