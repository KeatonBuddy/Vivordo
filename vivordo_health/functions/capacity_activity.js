"use strict";

// Keeps the Capacity Live Activity (Lock Screen and Dynamic Island) current
// while the app is closed. The app works out the rest of today's changes
// and leaves them at users/{uid}/live_activities/capacity:
//   token     the activity's APNs push token
//   fcmToken  the device's FCM token (FCM needs one to route the push)
//   state     the activity's state as iOS encoded it (JSON text)
//   steps     [{at, left}] when it should next read differently, in order
//   nextAt    the first step's time, null when there are none
// and it's deleted once the last step has gone, or the activity has.
// Each minute this sends the newest step that's due: the same state with
// what's left then. A push is the whole state, so iOS redraws the card,
// which also moves "next" on to the block that has started.
//
// The app also leaves the next day's plan at
// users/{uid}/live_activities/capacity_start, so the activity can start in
// the morning without the app being opened:
//   startToken        the push-to-start token
//   fcmToken          as above
//   plan              {day, demand, blocks: [{title, startAt, endAt, level}],
//                      drops: [{at, booked}]}: booked is how much Capacity
//                     the plan has taken by then
//   startUtcHours     7 to 11 AM on that day there, as UTC hours
//   utcOffsetMinutes  that day's offset from UTC there
//   startedDay        the last day one was started, by this or by the app
// Each hour, where it's 7 to 11 AM and that day's Capacity is in (no
// longer waiting for sleep), this starts it once, with a push, and writes
// the day's schedule above. iOS then wakes the app in the background to
// hand over the new activity's token, which the app adds to it.

const GONE = new Set([
  "messaging/registration-token-not-registered",
  "messaging/invalid-registration-token",
]);

/**
 * Sends each due Live Activity update.
 * ponytail: once a minute, so "Now" can lag a block's start by up to a
 * minute; Cloud Tasks per step if that ever matters.
 * @param {object} db Admin Firestore instance.
 * @param {object} messaging Admin Messaging instance.
 * @param {Date} now Current time.
 * @return {Promise<number>} Updates accepted by FCM.
 */
async function sendCapacityActivityUpdates(db, messaging, now = new Date()) {
  const due = await db.collectionGroup("live_activities")
      .where("nextAt", "<=", now).get();
  let sent = 0;
  await Promise.all(due.docs.map(async (doc) => {
    const steps = Array.isArray(doc.get("steps")) ? doc.get("steps") : [];
    const later = steps.filter((s) => s.at.toDate() > now);
    // Several can be due after a delay: only the newest is still true.
    const step = steps.filter((s) => s.at.toDate() <= now).at(-1);
    let state;
    try {
      state = JSON.parse(doc.get("state"));
    } catch (error) {
      state = null;
    }
    const token = doc.get("token");
    const fcmToken = doc.get("fcmToken");
    if (!step || !state || typeof state !== "object" ||
        typeof fcmToken !== "string") {
      await doc.ref.delete();
      return;
    }
    if (typeof token !== "string") {
      // Started by startCapacityActivities: the app adds the token when iOS
      // wakes it. If it never does (Live Activities off), give up.
      const waited = now - (doc.get("updatedAt")?.toDate() ?? 0);
      if (waited > 3 * 3600 * 1000) await doc.ref.delete();
      return;
    }
    try {
      await messaging.send({
        token: fcmToken,
        apns: {
          liveActivityToken: token,
          // 5: no banner or sound, and it doesn't count against iOS's
          // budget for urgent updates.
          headers: {"apns-priority": "5"},
          payload: {aps: {
            "timestamp": Math.floor(now.getTime() / 1000),
            "event": "update",
            "content-state": {...state, left: step.left},
          }},
        },
      });
      sent++;
    } catch (error) {
      if (GONE.has(error?.code)) {
        await doc.ref.delete();
        return;
      }
      // Anything else: the next step carries the day forward.
      console.warn("Capacity activity update failed", {code: error?.code});
    }
    // Nothing left to send: the day's plan isn't kept (PRIVACY_POLICY.md,
    // "Capacity on your Lock Screen").
    if (!later.length) await doc.ref.delete();
    else await doc.ref.update({steps: later, nextAt: later[0].at});
  }));
  return sent;
}

// Swift's Date in JSON: seconds since the start of 2001.
const swiftDate = (date) => date.getTime() / 1000 - 978307200;

/**
 * The Live Activity's state and the day's steps for a morning's Capacity,
 * from the plan the app left (capacityPlan in day_effort.dart).
 * @param {number} score The morning's Capacity.
 * @param {object} plan The stored plan.
 * @param {Date} now Current time.
 * @return {{state: object, steps: Array<{at: Date, left: number}>}}
 */
function capacityDay(score, plan, now) {
  const blocks = (Array.isArray(plan.blocks) ? plan.blocks : [])
      .map((b) => ({start: b.startAt.toDate(), end: b.endAt.toDate(),
        title: String(b.title ?? ""), level: String(b.level ?? "moderate")}));
  const drops = (Array.isArray(plan.drops) ? plan.drops : [])
      .map((d) => ({at: d.at.toDate(), booked: Number(d.booked) || 0}))
      .sort((a, b) => a.at - b.at);
  const leftAt = (time) => Math.max(0, Math.round(score -
    (drops.filter((d) => d.at <= time).at(-1)?.booked ?? 0)));
  const times = [...new Set([
    ...drops.map((d) => d.at.getTime()),
    ...blocks.flatMap((b) => [b.start.getTime(), b.end.getTime()]),
  ])].filter((t) => t > now.getTime()).sort((a, b) => a - b).slice(0, 60);
  return {
    state: {
      left: leftAt(now),
      morning: score,
      byTonight: Math.round(score - (Number(plan.demand) || 0)),
      // An activity's state is capped at 4 KB, as in the app.
      blocks: blocks.slice(0, 24).map((b) => ({
        title: b.title.slice(0, 40), level: b.level,
        start: swiftDate(b.start), end: swiftDate(b.end),
      })),
    },
    steps: times.map((t) => ({at: new Date(t), left: leftAt(new Date(t))})),
  };
}

/**
 * Starts the morning's Capacity Live Activity where it's due.
 * @param {object} db Admin Firestore instance.
 * @param {object} messaging Admin Messaging instance.
 * @param {Date} now Current time.
 * @return {Promise<number>} Activities started.
 */
async function startCapacityActivities(db, messaging, now = new Date()) {
  const due = await db.collectionGroup("live_activities")
      .where("startUtcHours", "array-contains", now.getUTCHours()).get();
  let started = 0;
  await Promise.all(due.docs.map(async (doc) => {
    const plan = doc.get("plan");
    const startToken = doc.get("startToken");
    const fcmToken = doc.get("fcmToken");
    const offset = Number(doc.get("utcOffsetMinutes")) || 0;
    const day = new Date(now.getTime() + offset * 60000)
        .toISOString().slice(0, 10);
    // Only with a plan for today there, and once a day.
    if (plan?.day !== day || doc.get("startedDay") === day ||
        typeof startToken !== "string" || typeof fcmToken !== "string") return;
    const user = doc.ref.parent.parent;
    const capacity = (await user.collection("scores_daily").doc(day).get())
        .get("capacity");
    // Not in yet, or still waiting for last night's sleep: next hour.
    if (typeof capacity?.score !== "number" || capacity.provisional) return;
    const score = Math.round(capacity.score);
    const {state, steps} = capacityDay(score, plan, now);
    const count = state.blocks.length;
    try {
      await messaging.send({
        token: fcmToken,
        apns: {
          liveActivityToken: startToken,
          headers: {"apns-priority": "10"},
          payload: {aps: {
            "timestamp": Math.floor(now.getTime() / 1000),
            "event": "start",
            "content-state": state,
            "attributes-type": "CapacityActivityAttributes",
            "attributes": {day},
            // iOS requires an alert to start one.
            "alert": {
              title: `Today's Capacity: ${score}`,
              body: count === 0 ? "Nothing booked today." :
                count === 1 ? "1 thing on your plan today." :
                `${count} things on your plan today.`,
            },
          }},
        },
      });
    } catch (error) {
      if (GONE.has(error?.code)) await doc.ref.delete();
      else console.warn("Capacity activity start failed", {code: error?.code});
      return;
    }
    started++;
    await Promise.all([
      doc.ref.update({startedDay: day}),
      // The day's updates, waiting for the new activity's token.
      doc.ref.parent.doc("capacity").set({
        state: JSON.stringify(state),
        steps,
        nextAt: steps[0]?.at ?? null,
        fcmToken,
        updatedAt: now,
      }),
    ]);
  }));
  return started;
}

module.exports = {
  sendCapacityActivityUpdates, startCapacityActivities, capacityDay,
};
