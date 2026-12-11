const {setGlobalOptions} = require("firebase-functions");
const {onCall, onRequest, HttpsError} = require("firebase-functions/v2/https");
const {onSchedule} = require("firebase-functions/v2/scheduler");
const {
  onDocumentCreated,
  onDocumentUpdated,
  onDocumentWritten,
} = require("firebase-functions/v2/firestore");
const {defineSecret} = require("firebase-functions/params");
const Anthropic = require("@anthropic-ai/sdk");
const admin = require("firebase-admin");
const {FieldPath, FieldValue, Timestamp} = require("firebase-admin/firestore");
const crypto = require("crypto");
const {removalPlan} = require("./circle_removal");
const eventInvites = require("./event_invites");
const {
  dueWhoopEndpoints,
  isWhoopAuthorizationFailureCode,
} = require("./whoop_schedule");
const {
  shouldDeleteWhoopSleep,
  whoopDateKey,
  whoopFetchMayClearSleep,
  whoopPresentSleepDays,
  whoopReconciliationDays,
} = require("./whoop_reconciliation");
const {
  mergeWhoopSteps,
  midnightMark,
  nextMidnight,
  stepsWithoutWhoop,
  whoopCycleSteps,
  whoopStepsAuthorized,
  whoopStepsGaps,
} = require("./whoop_steps");
const {
  activityGoalsFromUserData,
  calculateActivityScore,
} = require("./activity_score");
const {normalizeGoogleHealthSleep} = require("./google_health_sleep");
const {
  GOOGLE_DAILY_VITALS,
  googleHealthVitals,
  whoopVitals,
} = require("./wearable_vitals");
const {whoopDeletionPlan} = require("./whoop_deletion");
const {
  nextUsage,
  DAILY_CALL_LIMIT,
  DAILY_CHAT_LIMIT,
} = require("./ai_limits");
const {aiConsentAllows} = require("./ai_consent");
const {runAssistant, validateAssistantRequest} = require("./assistant");
const {buildTask, runTask} = require("./ai_tasks");
const {
  challengeDeletionPlan,
  hasRecentAuthentication,
} = require("./account_deletion");
const nodemailer = require("nodemailer");
const {REPORT_EMAIL, reportEmail} = require("./report_alert");
const {shortName} = require("./push");
const rateLimit = require("./rate_limit");
const {
  hasPremium,
  webhookUserIds,
  refreshFromRevenueCat,
  isStaff,
  grantStaffAccess,
} = require("./subscription");

admin.initializeApp();
setGlobalOptions({maxInstances: 10});

// Deploy explicitly after emulator validation; readers remain opt-in until
// the account's bounded backfill is verified and its rollout marker enabled.
exports.projectDailyActivitySummary = onDocumentWritten(
    {document: "users/{uid}/metrics_daily/{day}", retry: true},
    async (event) => {
      const {refreshActivitySummary} = require("./metrics_summary");
      await refreshActivitySummary(admin.firestore(), event.params.uid,
          event.params.day, () => FieldValue.serverTimestamp());
    },
);

// Hourly: a silent push to the devices where it's 11 PM, waking the app to
// record the day for Effort (functions/day_record_push.js).
exports.sendDayRecordPushes = onSchedule({
  schedule: "0 * * * *",
  timeZone: "UTC",
}, async () => {
  const {sendDayRecordPushes} = require("./day_record_push");
  const sent = await sendDayRecordPushes(admin.firestore(), admin.messaging());
  console.log("Day record pushes sent", {sent});
});

// Each minute: the Capacity Live Activity updates that are due, for phones
// where the app is closed (functions/capacity_activity.js).
exports.sendCapacityActivityUpdates = onSchedule({
  schedule: "* * * * *",
  timeZone: "UTC",
}, async () => {
  const {sendCapacityActivityUpdates} = require("./capacity_activity");
  const sent = await sendCapacityActivityUpdates(
      admin.firestore(), admin.messaging());
  if (sent) console.log("Capacity activity updates sent", {sent});
});

// Hourly: starts the Capacity Live Activity where it's morning and the
// day's Capacity is in (functions/capacity_activity.js).
exports.startCapacityActivities = onSchedule({
  schedule: "0 * * * *",
  timeZone: "UTC",
}, async () => {
  const {startCapacityActivities} = require("./capacity_activity");
  const started = await startCapacityActivities(
      admin.firestore(), admin.messaging());
  if (started) console.log("Capacity activities started", {started});
});

// Capacity (docs/scores.md §4): recalculated only when a day's sleep, HRV,
// resting heart rate or check-in changes (and for the next 3 days when the
// day's heart-rate load changes), Effort (§3) only when its
// exercise minutes or active calories change, and Physical Health (§7) only
// when its activity, sleep, VO₂ max or weight change, so other syncs cost
// nothing.
// One trigger for both, so each metrics write runs one function.
exports.computeDailyCapacity = onDocumentWritten(
    {document: "users/{uid}/metrics_daily/{day}", retry: true},
    async (event) => {
      const before = event.data?.before?.data();
      const after = event.data?.after?.data();
      const {capacityInputsChanged, refreshCapacity} = require("./capacity");
      const {effortInputsChanged, refreshEffort} = require("./effort");
      const {heartRateChanged, refreshActivityLoad} =
        require("./activity_load");
      const {physicalInputsChanged, refreshPhysicalHealth} =
        require("./physical_health");
      const timestamp = () => FieldValue.serverTimestamp();
      const {uid, day} = event.params;
      const capacity = capacityInputsChanged(before, after);
      const effort = effortInputsChanged(before, after);
      const heart = heartRateChanged(before, after);
      const physical = physicalInputsChanged(before, after);
      if (!capacity && !effort && !heart && !physical) return;
      // A history import writes old days in bulk; rebuildHistory scores
      // them in order once it's done (functions/history_import.js).
      const {leaveToImport} = require("./history_import");
      if (await leaveToImport(admin.firestore(), uid, day)) return;
      if (capacity) {
        await refreshCapacity(admin.firestore(), uid, day, timestamp);
      }
      if (effort) {
        await refreshEffort(admin.firestore(), uid, day, timestamp);
      }
      // Heart-rate load (docs/scores.md §4) from the heart rate this event
      // already carries; a changed load moves the next 3 days' Recovery.
      if (heart &&
          await refreshActivityLoad(admin.firestore(), uid, day, after,
              timestamp) === "written") {
        for (let k = 1; k <= 3; k++) {
          const next = new Date(Date.parse(`${day}T00:00:00Z`) +
            k * 86400000).toISOString().slice(0, 10);
          await refreshCapacity(admin.firestore(), uid, next, timestamp);
        }
      }
      // Physical Health (docs/scores.md §7): the 28 days ending on this day.
      if (physical) {
        await refreshPhysicalHealth(admin.firestore(), uid, day, timestamp);
      }
    },
);

// History import (docs/scores.md §4): the app calls this once its 90-day
// Health import is written, and the imported days are scored oldest first.
exports.rebuildHistory = onCall({timeoutSeconds: 540, memory: "512MiB"},
    async (request) => {
      const uid = request.auth?.uid;
      if (!uid) throw new HttpsError("unauthenticated", "Sign in first.");
      const {rebuildHistory} = require("./history_import");
      // The import's own cooldown is in the user document, which the
      // account can write; this cap is the one it can't reset.
      await rateLimit.requireBudget(admin.firestore(), uid, "history");
      return rebuildHistory(admin.firestore(), uid,
          () => FieldValue.serverTimestamp());
    },
);

// Effort (docs/scores.md §3): recalculated when the phone writes a day's
// record of events and priorities (lib/src/services/day_record_service.dart).
exports.computeDailyEffort = onDocumentWritten(
    {document: "users/{uid}/effort_inputs/{day}", retry: true},
    async (event) => {
      const {refreshEffort} = require("./effort");
      const {leaveToImport} = require("./history_import");
      if (await leaveToImport(admin.firestore(), event.params.uid,
          event.params.day)) return;
      await refreshEffort(admin.firestore(), event.params.uid,
          event.params.day, () => FieldValue.serverTimestamp());
    },
);

// Hourly: recalculates each day's Effort about an hour after that day ends
// (in its own time zone), so the final Effort counts the whole day even if
// the phone's record wasn't rewritten after the last event.
exports.finishDailyEffort = onSchedule({
  schedule: "15 * * * *",
  timeZone: "UTC",
}, async () => {
  const {refreshEffort} = require("./effort");
  const {refreshBurnout} = require("./burnout");
  const db = admin.firestore();
  const timestamp = () => FieldValue.serverTimestamp();
  const now = Date.now();
  const ended = await db.collectionGroup("effort_inputs")
      .where("dayEnd", ">=", Timestamp.fromMillis(now - 2 * 3600000))
      .where("dayEnd", "<", Timestamp.fromMillis(now - 3600000))
      .select()
      .get();
  // ponytail: one day at a time; run in parallel chunks if this hour's
  // count grows into the thousands.
  const burnout = {};
  for (const doc of ended.docs) {
    const uid = doc.ref.parent.parent.id;
    await refreshEffort(db, uid, doc.id, timestamp);
    // The burnout check for the day that just ended, on its final Effort
    // (docs/scores.md §6). One account failing doesn't stop the rest.
    try {
      const outcome = await refreshBurnout(db, admin.messaging(), uid,
          doc.id, timestamp);
      burnout[outcome] = (burnout[outcome] ?? 0) + 1;
    } catch (error) {
      console.error("Burnout check failed", {uid, day: doc.id, error});
    }
  }
  console.log("Effort and burnout finished for days",
      {count: ended.size, burnout});
});

// Effort again when an in-app workout is saved, changed or deleted: the day
// is the one whose record covers the workout's start.
exports.computeEffortFromWorkout = onDocumentWritten(
    {document: "users/{uid}/workouts/{workoutId}", retry: true},
    async (event) => {
      const workout = event.data?.after?.data() ?? event.data?.before?.data();
      // Physical Health counts strength sessions by the workout's local day.
      const {refreshPhysicalHealth} = require("./physical_health");
      if (typeof workout?.exerciseGoalDay === "string") {
        await refreshPhysicalHealth(admin.firestore(), event.params.uid,
            workout.exerciseGoalDay,
            () => FieldValue.serverTimestamp());
      }
      const startedAt = event.data?.after?.data()?.startedAt ??
        event.data?.before?.data()?.startedAt;
      if (typeof startedAt?.toMillis !== "function") return;
      const db = admin.firestore();
      const records = await db
          .collection(`users/${event.params.uid}/effort_inputs`)
          .where("dayStart", "<=", startedAt)
          .orderBy("dayStart", "desc")
          .limit(1)
          .select("dayEnd")
          .get();
      const record = records.docs[0];
      if (!record || record.get("dayEnd")?.toMillis() <= startedAt.toMillis()) {
        return;
      }
      const {refreshEffort} = require("./effort");
      await refreshEffort(db, event.params.uid, record.id,
          () => FieldValue.serverTimestamp());
    },
);

// Physical Health again when height, weight, age or sex change on the
// profile, for the newest day with synced data (the user's own today, so no
// time zone is needed). Other user document writes return straight away.
exports.computePhysicalFromProfile = onDocumentUpdated(
    {document: "users/{uid}", retry: true},
    async (event) => {
      const {profileInputsChanged, refreshPhysicalHealth} =
        require("./physical_health");
      if (!profileInputsChanged(event.data?.before?.data(),
          event.data?.after?.data())) return;
      const {uid} = event.params;
      const db = admin.firestore();
      const newest = await db.collection(`users/${uid}/metrics_daily`)
          .orderBy(FieldPath.documentId(), "desc")
          .limit(1)
          .select()
          .get();
      if (newest.empty) return;
      await refreshPhysicalHealth(db, uid, newest.docs[0].id,
          () => FieldValue.serverTimestamp());
    },
);

// New accounts start on compact achievement inputs; see
// enableSummariesForNewAccount for why only history-free accounts qualify.
exports.enableAchievementSummaries = onDocumentCreated("users/{uid}",
    async (event) => {
      const {enableSummariesForNewAccount} = require("./metrics_summary");
      await enableSummariesForNewAccount(admin.firestore(), event.params.uid,
          () => FieldValue.serverTimestamp());
    },
);

// Server-owned block records cannot be forged or removed by the other user.
exports.blockCircleUser = onCall(async (request) => {
  const uid = requireAuth(request);
  const target = request.data?.userId;
  if (typeof target !== "string" || !target || target.includes("/") ||
      target === uid || target.length > 128) {
    throw new HttpsError("invalid-argument", "Choose another Circle user.");
  }
  const db = admin.firestore();
  const batch = db.batch();
  batch.set(db.doc(`circle_blocks/${uid}/users/${target}`), {
    userId: target,
    createdAt: FieldValue.serverTimestamp(),
  });
  for (const [owner, other] of [[uid, target], [target, uid]]) {
    for (const collection of ["friends", "friend_requests"]) {
      batch.delete(db.doc(
          `users/${owner}/circle/relationships/${collection}/${other}`,
      ));
    }
  }
  await batch.commit();
  await removeSharedCircleChallenges(uid, target);
  await eventInvites.removeEventInvitesBetween(uid, target);
  return {blocked: true};
});

exports.removeCircleFriend = onCall(async (request) => {
  const uid = requireAuth(request);
  const target = request.data?.userId;
  if (typeof target !== "string" || !target || target.includes("/") ||
      target === uid || target.length > 128) {
    throw new HttpsError("invalid-argument", "Choose another Circle user.");
  }
  await removeSharedCircleChallenges(uid, target);
  const db = admin.firestore();
  const batch = db.batch();
  for (const [owner, other] of [[uid, target], [target, uid]]) {
    for (const collection of ["friends", "friend_requests"]) {
      batch.delete(db.doc(
          `users/${owner}/circle/relationships/${collection}/${other}`,
      ));
    }
  }
  await batch.commit();
  await eventInvites.removeEventInvitesBetween(uid, target);
  return {removed: true};
});

/**
 * Remove shared challenges from the departing user's list, preserving groups.
 * @param {string} uid Caller.
 * @param {string} target Removed friend.
 */
async function removeSharedCircleChallenges(uid, target) {
  const db = admin.firestore();
  const challenges = await db.collection("challenges")
      .where("participantUids", "array-contains", uid).get();
  for (const document of challenges.docs) {
    await db.runTransaction(async (tx) => {
      const fresh = await tx.get(document.ref);
      const challenge = fresh.data();
      if (!challenge?.participantUids?.includes(uid) ||
          !challenge.participantUids.includes(target)) return;
      const participant = document.ref.collection("participants").doc(uid);
      const participation = await tx.get(participant);
      const update = removalPlan(
          challenge, uid, participation.data()?.progress || 0,
      );
      const now = FieldValue.serverTimestamp();
      tx.update(document.ref, {...update, updatedAt: now});
      tx.delete(participant);
      for (const member of challenge.participantUids) {
        const mirror = db.doc(
            `challenge_memberships/${member}/items/${document.id}`,
        );
        if (!update.participantUids.includes(member)) {
          tx.delete(mirror);
        } else {
          tx.set(mirror, {
            participantUids: update.participantUids,
            participantCount: update.participantCount,
            creatorUid: update.creatorUid,
            creatorName: update.creatorName,
            role: member === update.creatorUid ? "creator" : "participant",
            updatedAt: now,
          }, {merge: true});
        }
      }
      if (update.creatorUid && update.creatorUid !== challenge.creatorUid) {
        tx.set(document.ref.collection("participants").doc(update.creatorUid), {
          role: "creator", status: "accepted", updatedAt: now,
        }, {merge: true});
      }
    });
  }
}

exports.listBlockedCircleUsers = onCall(async (request) => {
  const uid = requireAuth(request);
  const db = admin.firestore();
  const blocks = await db.collection(`circle_blocks/${uid}/users`).get();
  const users = await Promise.all(blocks.docs.map(async (block) => {
    const profile = await db.doc(`users/${block.id}/circle/profile`).get();
    return {
      userId: block.id,
      username: profile.data()?.username || "Deleted user",
    };
  }));
  return {users};
});

exports.unblockCircleUser = onCall(async (request) => {
  const uid = requireAuth(request);
  const target = request.data?.userId;
  if (typeof target !== "string" || !target || target.includes("/") ||
      target === uid || target.length > 128) {
    throw new HttpsError("invalid-argument", "Choose another Circle user.");
  }
  // Only remove the caller's block. Never recreate friendship or remove a
  // block that the other person placed against the caller.
  await admin.firestore().doc(`circle_blocks/${uid}/users/${target}`).delete();
  return {unblocked: true};
});

// Circle challenge callables, progress triggers, and expiration scheduler.
// Loading this module after Firebase Admin initialization keeps all functions
// on the same shared Admin app and Firestore connection pool.
Object.assign(exports, require("./challenges"));

// Calendar invites between Circle friends.
exports.sendEventInvites = eventInvites.sendEventInvites;
exports.respondToEventInvite = eventInvites.respondToEventInvite;
exports.updateEventInvite = eventInvites.updateEventInvite;
exports.updateEventInviteOccurrence =
  eventInvites.updateEventInviteOccurrence;
exports.cancelEventInvite = eventInvites.cancelEventInvite;

// A distinct Secret Manager binding avoids the legacy plain environment
// variable with the old name on the existing Panda Cloud Run services.
const anthropicApiKey = defineSecret("ANTHROPIC_API_KEY_SECRET");
let anthropicClient;

/**
 * Resolves the Anthropic secret at runtime and reuses the client in warm
 * function containers.
 *
 * @return {Anthropic} The configured Anthropic client.
 */
function getAnthropicClient() {
  if (!anthropicClient) {
    anthropicClient = new Anthropic({apiKey: anthropicApiKey.value()});
  }
  return anthropicClient;
}

const googleHealthClientId = defineSecret("GOOGLE_HEALTH_CLIENT_ID");
const googleHealthClientSecret = defineSecret("GOOGLE_HEALTH_CLIENT_SECRET");
const whoopClientId = defineSecret("WHOOP_CLIENT_ID");
const whoopClientSecret = defineSecret("WHOOP_CLIENT_SECRET");
const googleCalendarClientSecret =
    defineSecret("GOOGLE_CALENDAR_CLIENT_SECRET");

// Every 5 minutes: the morning briefs that are due (morning_brief.js), so
// one waiting for Capacity goes out soon after it's ready.
exports.sendMorningBriefs = onSchedule({
  schedule: "*/5 * * * *",
  timeZone: "UTC",
  secrets: [googleCalendarClientSecret, anthropicApiKey],
}, async () => {
  const {sendMorningBriefs} = require("./morning_brief");
  const sent = await sendMorningBriefs({
    db: admin.firestore(), messaging: admin.messaging(),
    client: getAnthropicClient(), secret: googleCalendarClientSecret.value(),
  });
  if (sent) console.log("Morning briefs sent", {sent});
});

// Keeps Google Calendar readable from here, for the morning brief, from a
// Google Sign-In server code.
exports.linkGoogleCalendar = onCall({secrets: [googleCalendarClientSecret]},
    async (request) => {
      if (!request.auth) {
        throw new HttpsError("unauthenticated", "Must be logged in.");
      }
      const code = request.data?.code;
      if (typeof code !== "string" || !code || code.length > 2048) {
        throw new HttpsError("invalid-argument", "A server code is needed.");
      }
      const {linkCalendar} = require("./morning_brief");
      try {
        await linkCalendar(admin.firestore(), request.auth.uid, code,
            googleCalendarClientSecret.value());
      } catch (error) {
        throw new HttpsError("failed-precondition", error.message);
      }
      return {linked: true};
    });

// Forgets that link when Google Calendar is disconnected in the app.
exports.unlinkGoogleCalendar = onCall(async (request) => {
  if (!request.auth) {
    throw new HttpsError("unauthenticated", "Must be logged in.");
  }
  const db = admin.firestore();
  await db.collection("google_calendar_credentials")
      .doc(request.auth.uid).delete();
  await require("./morning_brief").setLinked(db, request.auth.uid, false);
  return {linked: false};
});

// Sends a private push notification to an activity owner when a Circle friend
// likes or comments. The engagement document is already created atomically
// with the like/comment, making it a reliable, de-duplicated trigger source.
exports.circleEngagementNotification = onDocumentCreated(
    "users/{ownerUid}/circle_engagement/{eventId}",
    async (event) => {
      const engagement = event.data?.data();
      const ownerUid = event.params.ownerUid;
      const type = engagement?.type;
      const actorUid = engagement?.actorUid;
      const activityId = engagement?.activityId;

      if (!engagement || !["like", "comment"].includes(type) ||
          !actorUid || !activityId || actorUid === ownerUid) {
        console.warn("Circle notification skipped: invalid engagement", {
          ownerUid,
          eventId: event.params.eventId,
          type,
          hasActorUid: Boolean(actorUid),
          hasActivityId: Boolean(activityId),
        });
        return;
      }

      const db = admin.firestore();
      const owner = db.collection("users").doc(ownerUid);
      const actorProfile = db.collection("users").doc(actorUid)
          .collection("circle").doc("profile");
      const activity = owner.collection("circle_activity").doc(activityId);
      const tokens = owner.collection("notification_tokens");
      const [ownerSnapshot, actorSnapshot, tokenSnapshot] =
        await Promise.all([
          owner.get(),
          actorProfile.get(),
          tokens.get(),
        ]);

      if (ownerSnapshot.data()?.preferences?.circleNotificationsEnabled ===
          false) {
        console.info("Circle notification disabled by activity owner", {
          ownerUid,
          type,
        });
        return;
      }
      if (tokenSnapshot.empty) {
        console.warn("Circle notification skipped: owner has no FCM tokens", {
          ownerUid,
          type,
        });
        return;
      }

      const actorName =
        shortName(actorSnapshot.data()?.username, "A Circle friend");
      const title = "Circle";
      let body;

      if (type === "like") {
        body = `${actorName} liked your post`;
      } else {
        const commentId = engagement.commentId;
        let commentText = "on your post";
        if (commentId) {
          const comment = await activity.collection("comments")
              .doc(commentId).get();
          const text = comment.data()?.text;
          if (typeof text === "string" && text.trim()) {
            commentText = text.trim().slice(0, 160);
          }
        }
        body = `${actorName} commented: ${commentText}`;
      }

      const tokenDocuments = tokenSnapshot.docs.filter((document) =>
        typeof document.data().token === "string" &&
        document.data().token.length > 0,
      );
      if (tokenDocuments.length === 0) {
        console.warn("Circle notification skipped: no valid token values", {
          ownerUid,
          tokenDocumentCount: tokenSnapshot.size,
        });
        return;
      }
      const invalidCodes = new Set([
        "messaging/registration-token-not-registered",
        "messaging/invalid-registration-token",
      ]);

      for (let start = 0; start < tokenDocuments.length; start += 500) {
        const chunk = tokenDocuments.slice(start, start + 500);
        const response = await admin.messaging().sendEachForMulticast({
          tokens: chunk.map((document) => document.data().token),
          notification: {title, body},
          data: {
            screen: "circle",
            type: `circle_${type}`,
            activityId,
          },
          apns: {
            headers: {"apns-priority": "10"},
            payload: {aps: {sound: "default"}},
          },
          android: {notification: {sound: "default"}},
        });

        const staleDeletes = [];
        const deliveryErrors = [];
        response.responses.forEach((result, index) => {
          if (!result.success && invalidCodes.has(result.error?.code)) {
            staleDeletes.push(chunk[index].ref.delete());
          }
          if (!result.success) {
            deliveryErrors.push({
              code: result.error?.code || "unknown",
              message: result.error?.message || "Unknown messaging error",
            });
          }
        });
        await Promise.all(staleDeletes);
        console.info("Circle notification delivery completed", {
          ownerUid,
          type,
          activityId,
          successCount: response.successCount,
          failureCount: response.failureCount,
          staleTokensRemoved: staleDeletes.length,
          errors: deliveryErrors,
        });
      }
    },
);

// Sends a push notification when a new incoming Circle friend request is
// created. A requester can only have one pending document per recipient, so
// using an on-create trigger also prevents duplicate notifications when the
// same request document is updated.
exports.friendRequestNotification = onDocumentCreated(
    "users/{recipientUid}/circle/relationships/friend_requests/{requesterUid}",
    async (event) => {
      const request = event.data?.data();
      const recipientUid = event.params.recipientUid;
      const requesterUid = event.params.requesterUid;

      if (!request || request.fromUid !== requesterUid ||
          request.toUid !== recipientUid || requesterUid === recipientUid) {
        console.warn("Friend request notification skipped: invalid request", {
          recipientUid,
          requesterUid,
          fromUid: request?.fromUid,
          toUid: request?.toUid,
        });
        return;
      }

      const db = admin.firestore();
      const recipient = db.collection("users").doc(recipientUid);
      const requester = db.collection("users").doc(requesterUid);
      const requesterProfile = requester.collection("circle").doc("profile");
      const tokens = recipient.collection("notification_tokens");
      const [recipientSnapshot, requesterSnapshot, profileSnapshot,
        tokenSnapshot] = await Promise.all([
        recipient.get(),
        requester.get(),
        requesterProfile.get(),
        tokens.get(),
      ]);

      if (recipientSnapshot.data()?.preferences
          ?.circleNotificationsEnabled === false) {
        console.info("Friend request notification disabled by recipient", {
          recipientUid,
          requesterUid,
        });
        return;
      }

      const tokenDocuments = tokenSnapshot.docs.filter((document) =>
        typeof document.data().token === "string" &&
        document.data().token.length > 0,
      );
      if (tokenDocuments.length === 0) {
        console.warn(
            "Friend request notification skipped: recipient has no FCM tokens",
            {recipientUid, requesterUid},
        );
        return;
      }

      const profile = profileSnapshot.data();
      const requesterData = requesterSnapshot.data();
      const requesterName = shortName(profile?.username ||
        requesterData?.displayName || requesterData?.username,
      "A Vivordo user");
      // Deleting and re-sending a request would otherwise push every time.
      if (!(await rateLimit.spend(
          admin.firestore(), requesterUid, "friend_requests"))) {
        console.warn("Friend request notification skipped: daily limit",
            {requesterUid});
        return;
      }
      const title = "New Friend Request";
      const body = `from ${requesterName}`;
      const invalidCodes = new Set([
        "messaging/registration-token-not-registered",
        "messaging/invalid-registration-token",
      ]);

      for (let start = 0; start < tokenDocuments.length; start += 500) {
        const chunk = tokenDocuments.slice(start, start + 500);
        const response = await admin.messaging().sendEachForMulticast({
          tokens: chunk.map((document) => document.data().token),
          notification: {title, body},
          data: {
            screen: "circle",
            tab: "friends",
            type: "circle_friend_request",
            requesterUid,
          },
          apns: {
            headers: {"apns-priority": "10"},
            payload: {aps: {sound: "default"}},
          },
          android: {notification: {sound: "default"}},
        });

        const staleDeletes = [];
        const deliveryErrors = [];
        response.responses.forEach((result, index) => {
          if (!result.success && invalidCodes.has(result.error?.code)) {
            staleDeletes.push(chunk[index].ref.delete());
          }
          if (!result.success) {
            deliveryErrors.push({
              code: result.error?.code || "unknown",
              message: result.error?.message || "Unknown messaging error",
            });
          }
        });
        await Promise.all(staleDeletes);
        console.info("Friend request notification delivery completed", {
          recipientUid,
          requesterUid,
          successCount: response.successCount,
          failureCount: response.failureCount,
          staleTokensRemoved: staleDeletes.length,
          errors: deliveryErrors,
        });
      }
    },
);

// Sends a personal push notification only when an achievement is newly
// unlocked. Progress-only writes are ignored; tiered achievements notify
// again when the user advances from bronze to silver or silver to gold.
exports.achievementUnlockNotification = onDocumentWritten(
    "users/{userUid}/achievements/{achievementId}",
    async (event) => {
      const before = event.data?.before.data();
      const after = event.data?.after.data();
      const userUid = event.params.userUid;
      const achievementId = event.params.achievementId;

      if (!after) return;

      const tierRank = (tier) => ({bronze: 1, silver: 2, gold: 3})[tier] || 0;
      const completedNow = after.completed === true &&
        before?.completed !== true;
      const tierAdvanced = tierRank(after.tier) > tierRank(before?.tier);
      const beforeTiers = new Set(Array.isArray(before?.earnedTiers) ?
        before.earnedTiers : []);
      const newlyEarnedTier = Array.isArray(after.earnedTiers) &&
        after.earnedTiers.some((tier) => !beforeTiers.has(tier));

      if (!completedNow && !tierAdvanced && !newlyEarnedTier) {
        return;
      }

      const db = admin.firestore();
      const user = db.collection("users").doc(userUid);
      const [userSnapshot, tokenSnapshot] = await Promise.all([
        user.get(),
        user.collection("notification_tokens").get(),
      ]);

      // Settings → Achievements (on unless switched off).
      const preferences = userSnapshot.data()?.preferences;
      if (preferences?.notificationsEnabled === false ||
          preferences?.achievementNotificationsEnabled === false) {
        console.info("Achievement notification disabled by user", {
          userUid,
          achievementId,
        });
        return;
      }

      const tokenDocuments = tokenSnapshot.docs.filter((document) =>
        typeof document.data().token === "string" &&
        document.data().token.length > 0,
      );
      if (tokenDocuments.length === 0) {
        console.warn("Achievement notification skipped: user has no tokens", {
          userUid,
          achievementId,
        });
        return;
      }

      const achievementName = typeof after.name === "string" &&
        after.name.trim() ? after.name.trim() : achievementId;
      const invalidCodes = new Set([
        "messaging/registration-token-not-registered",
        "messaging/invalid-registration-token",
      ]);

      for (let start = 0; start < tokenDocuments.length; start += 500) {
        const chunk = tokenDocuments.slice(start, start + 500);
        const data = {
          screen: "circle",
          tab: "goals",
          type: "achievement_unlocked",
          achievementId,
        };
        if (typeof after.tier === "string" && after.tier) {
          data.achievementTier = after.tier;
        }
        const response = await admin.messaging().sendEachForMulticast({
          tokens: chunk.map((document) => document.data().token),
          notification: {
            title: "New Achievement",
            body: achievementName,
          },
          data,
          apns: {
            headers: {"apns-priority": "10"},
            payload: {aps: {sound: "default"}},
          },
          android: {notification: {sound: "default"}},
        });

        const staleDeletes = [];
        const deliveryErrors = [];
        response.responses.forEach((result, index) => {
          if (!result.success && invalidCodes.has(result.error?.code)) {
            staleDeletes.push(chunk[index].ref.delete());
          }
          if (!result.success) {
            deliveryErrors.push({
              code: result.error?.code || "unknown",
              message: result.error?.message || "Unknown messaging error",
            });
          }
        });
        await Promise.all(staleDeletes);
        console.info("Achievement notification delivery completed", {
          userUid,
          achievementId,
          achievementName,
          tier: after.tier || null,
          successCount: response.successCount,
          failureCount: response.failureCount,
          staleTokensRemoved: staleDeletes.length,
          errors: deliveryErrors,
        });
      }
    },
);

// =============================================================================
// AI budget. The Anthropic API key stays server-side (VIV-309).
// =============================================================================

/**
 * Throws unless the account has consented to Vivordo AI (ai_consent.js). A
 * withdrawn consent always refuses; an account with no record yet is served
 * until app_config/ai has requireConsent: true.
 * @param {string} uid Account ID.
 */
async function requireAiConsent(uid) {
  const db = admin.firestore();
  const [user, config] = await Promise.all([
    db.collection("users").doc(uid).get(),
    db.collection("app_config").doc("ai").get(),
  ]);
  if (!aiConsentAllows(user.get("aiConsent"),
      config.get("requireConsent") === true)) {
    throw new HttpsError(
        "failed-precondition",
        "Vivordo AI is off for your account. Turn it on in Settings.",
    );
  }
}

/**
 * Throws unless the account may use a paid feature. Premium is required only
 * once app_config/premium has required: true (switched on at launch), so
 * this can be deployed before the paywall ships.
 * @param {string} uid Account ID.
 */
async function requirePremium(uid) {
  const db = admin.firestore();
  const config = await db.collection("app_config").doc("premium").get();
  if (config.get("required") !== true) return;
  const status = await db.collection("subscriptions").doc(uid).get();
  if (!hasPremium(status.data(), Date.now())) {
    throw new HttpsError(
        "permission-denied",
        "A Vivordo subscription is needed for this.",
    );
  }
}

/**
 * Spends one call of the account's daily AI budget: chat's own
 * (DAILY_CHAT_LIMIT) for Vivordo AI messages, otherwise the AI tasks'.
 * ai_usage has no client rule, so only the Admin SDK can read or reset it.
 *
 * @param {string} uid The caller.
 * @param {{chat: boolean}} options Whether this is a chat message.
 */
async function consumeAiQuota(uid, {chat = false} = {}) {
  const db = admin.firestore();
  const usageRef = db.collection("ai_usage").doc(chat ? uid : `${uid}_tasks`);
  const today = new Date().toISOString().slice(0, 10);
  const limit = chat ? DAILY_CHAT_LIMIT : DAILY_CALL_LIMIT;
  const allowed = await db.runTransaction(async (transaction) => {
    const next = nextUsage(
        (await transaction.get(usageRef)).data(), today, limit);
    if (next) transaction.set(usageRef, next);
    return next !== null;
  });
  if (!allowed) {
    throw new HttpsError(
        "resource-exhausted",
        "Daily AI limit reached. Try again tomorrow.",
    );
  }
}

// =============================================================================
// assistant — one Vivordo AI chat turn. The prompt and the tool loop live
// server-side (assistant.js); the app sends the conversation plus context only
// it has (device calendar, priorities, screen, check-in state).
// =============================================================================

exports.assistant = onCall(
    {secrets: [anthropicApiKey], timeoutSeconds: 120},
    async (request) => {
      const uid = requireAuth(request);
      const validated = validateAssistantRequest(request.data);
      if (validated.error) {
        throw new HttpsError("invalid-argument", validated.error);
      }
      await requireAiConsent(uid);
      await requirePremium(uid);
      await consumeAiQuota(uid, {chat: true});
      const {reply, usage, memoryChanges} = await runAssistant({
        client: getAnthropicClient(),
        db: admin.firestore(),
        uid,
        request: validated,
        now: () => FieldValue.serverTimestamp(),
      });
      console.log("[assistant] usage", JSON.stringify(usage.map((u) => ({
        input: u?.input_tokens ?? 0,
        output: u?.output_tokens ?? 0,
        cache_create: u?.cache_creation_input_tokens ?? 0,
        cache_read: u?.cache_read_input_tokens ?? 0,
      }))), `memory changes: ${memoryChanges}`,
      `blocks: ${reply.blocks?.map((b) => b.type).join(",")}`);
      // The conversation summary is stored server-side; the app doesn't use it.
      const forApp = {...reply};
      delete forApp.summary;
      return forApp;
    },
);

// =============================================================================
// aiTask — one-shot AI tasks (check-in questions, chat summaries, workout
// analysis). The prompts live server-side (ai_tasks.js); the app sends data.
// =============================================================================

exports.aiTask = onCall({secrets: [anthropicApiKey]}, async (request) => {
  const uid = requireAuth(request);
  const call = buildTask(request.data);
  if (call.error) throw new HttpsError("invalid-argument", call.error);
  await requireAiConsent(uid);
  await requirePremium(uid);
  await consumeAiQuota(uid);
  const {text, usage} = await runTask(getAnthropicClient(), call);
  console.log("[aiTask]", request.data.task, JSON.stringify({
    model: call.model,
    input: usage?.input_tokens ?? 0,
    output: usage?.output_tokens ?? 0,
  }));
  return {text};
});

// =============================================================================
// classifyPlanItems — sorts unknown calendar events and estimates blank
// priority effort and duration for Effort and Demand (plan_classifier.js).
// The app calls it only with the user's AI consent.
// =============================================================================

exports.classifyPlanItems = onCall({secrets: [anthropicApiKey]},
    async (request) => {
      if (!request.auth) {
        throw new HttpsError("unauthenticated", "Must be logged in.");
      }
      const {DAILY_CALL_LIMIT, validatePlanRequest, classifyPlanItems} =
        require("./plan_classifier");
      const validated = validatePlanRequest(request.data);
      if (validated.error) {
        throw new HttpsError("invalid-argument", validated.error);
      }
      await requireAiConsent(request.auth.uid);
      await requirePremium(request.auth.uid);
      // Its own daily budget, so it never uses up Vivordo AI chat's.
      const db = admin.firestore();
      const usageRef = db.collection("ai_usage")
          .doc(`${request.auth.uid}_planning`);
      const today = new Date().toISOString().slice(0, 10);
      const allowed = await db.runTransaction(async (transaction) => {
        const next = nextUsage((await transaction.get(usageRef)).data(),
            today, DAILY_CALL_LIMIT);
        if (next) transaction.set(usageRef, next);
        return next !== null;
      });
      if (!allowed) {
        throw new HttpsError("resource-exhausted", "Daily limit reached.");
      }
      return classifyPlanItems(getAnthropicClient(), validated);
    });

// =============================================================================
// Fitbit metric sync through the Google Health API
//
// Tokens are stored in a top-level collection that has no client Firestore
// rule, so only Admin SDK code can read them. The user document contains only
// connection status and timestamps.
// =============================================================================

const _GOOGLE_HEALTH_SECRETS = [
  googleHealthClientId,
  googleHealthClientSecret,
];
const _GOOGLE_TOKEN_URL = "https://oauth2.googleapis.com/token";
const _GOOGLE_HEALTH_API = "https://health.googleapis.com/v4";
const _GOOGLE_SCOPES = [
  "https://www.googleapis.com/auth/" +
      "googlehealth.activity_and_fitness.readonly",
  "https://www.googleapis.com/auth/" +
      "googlehealth.health_metrics_and_measurements.readonly",
  "https://www.googleapis.com/auth/googlehealth.sleep.readonly",
];
const _IOS_CALLBACK = "vivordo-fitbit://oauth2redirect";

/* eslint-disable require-jsdoc */
function requireAuth(request) {
  if (!request.auth) {
    throw new HttpsError("unauthenticated", "Must be logged in.");
  }
  return request.auth.uid;
}

function googleHealthCallbackUrl() {
  const project = process.env.GCLOUD_PROJECT || process.env.GCP_PROJECT;
  if (!project) {
    throw new HttpsError("internal", "Firebase project ID is unavailable.");
  }
  return `https://us-central1-${project}.cloudfunctions.net/` +
      "googleHealthOAuthCallback";
}

function whoopCallbackUrl() {
  const project = process.env.GCLOUD_PROJECT || process.env.GCP_PROJECT;
  if (!project) {
    throw new HttpsError("internal", "Firebase project ID is unavailable.");
  }
  return `https://us-central1-${project}.cloudfunctions.net/` +
      "whoopOAuthCallback";
}

async function requestGoogleToken(parameters) {
  const response = await fetch(_GOOGLE_TOKEN_URL, {
    method: "POST",
    headers: {
      "Content-Type": "application/x-www-form-urlencoded",
    },
    body: new URLSearchParams({
      ...parameters,
      client_id: googleHealthClientId.value(),
      client_secret: googleHealthClientSecret.value(),
    }),
  });
  const body = await response.json();
  if (!response.ok) {
    console.error(
        "[Google Health] token request failed",
        response.status,
        body,
    );
    throw new HttpsError(
        "failed-precondition",
        "Google Health could not complete authorization.",
    );
  }
  return body;
}

async function saveGoogleHealthTokens(uid, tokens) {
  const expiresIn = Number(tokens.expires_in || 3600);
  const expiresAt = Timestamp.fromMillis(
      Date.now() + expiresIn * 1000,
  );
  const values = {
    accessToken: tokens.access_token,
    scope: tokens.scope || "",
    tokenType: tokens.token_type || "Bearer",
    expiresAt,
    updatedAt: FieldValue.serverTimestamp(),
  };
  if (tokens.refresh_token) values.refreshToken = tokens.refresh_token;
  await admin.firestore()
      .collection("google_health_credentials")
      .doc(uid)
      .set(values, {merge: true});
}

async function getGoogleHealthAccessToken(uid) {
  const reference =
      admin.firestore().collection("google_health_credentials").doc(uid);
  const snapshot = await reference.get();
  if (!snapshot.exists) {
    throw new HttpsError(
        "failed-precondition",
        "Connect Fitbit through Google Health before syncing.",
    );
  }

  const credentials = snapshot.data();
  const expiresAt = credentials.expiresAt?.toMillis?.() || 0;
  if (expiresAt > Date.now() + 5 * 60 * 1000) {
    return credentials.accessToken;
  }

  if (!credentials.refreshToken) {
    throw new HttpsError(
        "failed-precondition",
        "Reconnect Fitbit to grant offline access.",
    );
  }
  const tokens = await requestGoogleToken({
    grant_type: "refresh_token",
    refresh_token: credentials.refreshToken,
  });
  await saveGoogleHealthTokens(uid, tokens);
  return tokens.access_token;
}

async function revokeGoogleHealthAccess(uid) {
  const reference =
      admin.firestore().collection("google_health_credentials").doc(uid);
  const snapshot = await reference.get();
  if (!snapshot.exists) return;
  const token = snapshot.data()?.refreshToken || snapshot.data()?.accessToken;
  if (!token) return;
  const response = await fetch("https://oauth2.googleapis.com/revoke", {
    method: "POST",
    signal: AbortSignal.timeout(15000),
    headers: {
      "Content-Type": "application/x-www-form-urlencoded",
    },
    body: new URLSearchParams({token}),
  });
  // Google returns 400 when the token was already invalidated. In that case
  // there is no remaining authorization for Vivordo to revoke.
  if (!response.ok && response.status !== 400) {
    throw new Error(`Google Health revoke failed: ${response.status}`);
  }
}

async function googleHealthDailyRollup(accessToken, dataType, start, end) {
  const response = await fetch(
      `${_GOOGLE_HEALTH_API}/users/me/dataTypes/${dataType}/` +
      "dataPoints:dailyRollUp",
      {
        method: "POST",
        signal: AbortSignal.timeout(15000),
        headers: {
          "Authorization": `Bearer ${accessToken}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({
          range: {
            start: civilDate(start),
            end: civilDate(end),
          },
          windowSizeDays: 1,
          pageSize: 90,
          dataSourceFamily:
              "users/me/dataSourceFamilies/google-wearables",
        }),
      },
  );
  if (response.status === 403 || response.status === 404) {
    console.warn(`[Google Health] optional data unavailable: ${dataType}`);
    return [];
  }
  if (!response.ok) {
    const body = await response.text();
    console.error(
        "[Google Health] API request failed",
        response.status,
        dataType,
        body,
    );
    throwGoogleHealthError(response.status, body);
  }
  const body = await response.json();
  return body.rollupDataPoints || [];
}

function throwGoogleHealthError(status, body) {
  let googleError;
  try {
    googleError = JSON.parse(body)?.error;
  } catch (_) {
    // Preserve the generic error below when Google returns a non-JSON body.
  }
  const accountDetail = googleError?.details?.find(
      (detail) => detail?.reason === "ACCOUNT_NOT_LINKED",
  );
  if (accountDetail) {
    throw new HttpsError(
        "failed-precondition",
        "Finish setting up Google Health before syncing Fitbit.",
        {
          reason: "ACCOUNT_NOT_LINKED",
          setupUrl:
              accountDetail.metadata?.redirect_uri ||
              "https://fitbit.google.com/auth/signup",
        },
    );
  }
  throw new HttpsError(
      status === 401 ? "unauthenticated" : "unavailable",
      "Fitbit data could not be synced from Google Health.",
  );
}

async function googleHealthPoints(accessToken, type, start, end) {
  const dataPoints = [];
  const seenTokens = new Set();
  let pageToken;
  const dateField = type === "sleep" ? "sleep.interval.civil_end_time" :
    `${type.replace(/-/g, "_")}.date`;
  const filter =
      `${dateField} >= "${dateKey(start)}" AND ` +
      `${dateField} < "${dateKey(end)}"`;
  do {
    const query = new URLSearchParams({
      filter,
      pageSize: "25",
      dataSourceFamily: "users/me/dataSourceFamilies/google-wearables",
    });
    if (pageToken) query.set("pageToken", pageToken);
    const response = await fetch(
        `${_GOOGLE_HEALTH_API}/users/me/dataTypes/${type}/` +
        `dataPoints:reconcile?${query}`,
        {
          signal: AbortSignal.timeout(15000),
          headers: {
            "Authorization": `Bearer ${accessToken}`,
            "Accept": "application/json",
          },
        },
    );
    if (response.status === 403 || response.status === 404) {
      console.warn(`[Google Health] optional data unavailable: ${type}`);
      return [];
    }
    if (!response.ok) {
      const body = await response.text();
      console.error(
          `[Google Health] ${type} request failed`,
          response.status,
          body,
      );
      throwGoogleHealthError(response.status, body);
    }
    const body = await response.json();
    dataPoints.push(...(body.dataPoints || []));
    pageToken = body.nextPageToken;
    if (pageToken && seenTokens.has(pageToken)) {
      throw new HttpsError("unavailable", "Google Health pagination stalled.");
    }
    if (pageToken) seenTokens.add(pageToken);
  } while (pageToken);
  // ReconciledDataPoint has no dataSource field. The google-wearables query
  // already excludes HealthKit; filtering by platform here drops every point.
  return dataPoints;
}

function civilDate(date) {
  return {
    date: {
      year: date.getUTCFullYear(),
      month: date.getUTCMonth() + 1,
      day: date.getUTCDate(),
    },
    time: {hours: 0, minutes: 0, seconds: 0, nanos: 0},
  };
}

function civilDateKey(value) {
  const date = value?.date || value;
  if (!date?.year || !date?.month || !date?.day) return null;
  return [
    String(date.year).padStart(4, "0"),
    String(date.month).padStart(2, "0"),
    String(date.day).padStart(2, "0"),
  ].join("-");
}

function dateKey(date) {
  return date.toISOString().slice(0, 10);
}

function metricPayload(values) {
  const payload = {};
  for (const [key, value] of Object.entries(values)) {
    if (Number.isFinite(value) ||
        (["unit", "dimension"].includes(key) && typeof value === "string")) {
      payload[key] = value;
    }
  }
  return payload;
}

function addMetric(days, day, key, values) {
  if (!day || !["avg", "min", "max", "sum"].some(
      (field) => Number.isFinite(values[field]))) return;
  if (!days[day]) days[day] = {};
  days[day][key] = {
    ...values,
    source: "fitbit",
    syncedAt: FieldValue.serverTimestamp(),
  };
}

async function fetchGoogleHealthData(accessToken, start, end) {
  const types = [
    "distance",
    "floors",
    "active-energy-burned",
    "heart-rate",
    "weight",
  ];
  const results = await Promise.all(types.map(async (type) => {
    if (type !== "heart-rate") {
      return googleHealthDailyRollup(accessToken, type, start, end);
    }
    const entries = [];
    const chunkStart = new Date(start);
    while (chunkStart < end) {
      const chunkEnd = new Date(chunkStart);
      chunkEnd.setUTCDate(chunkEnd.getUTCDate() + 14);
      if (chunkEnd > end) chunkEnd.setTime(end.getTime());
      entries.push(...await googleHealthDailyRollup(
          accessToken,
          type,
          chunkStart,
          chunkEnd,
      ));
      chunkStart.setTime(chunkEnd.getTime());
    }
    return entries;
  }));
  const data = Object.fromEntries(types.map((type, index) => [
    type,
    results[index],
  ]));
  await Promise.all(["sleep", ...GOOGLE_DAILY_VITALS].map(async (type) => {
    data[type] = await googleHealthPoints(accessToken, type, start, end);
  }));
  return data;
}

function normalizeGoogleHealthData(data) {
  const days = {};
  for (const [type, entries] of Object.entries(data)) {
    if (type === "sleep") continue;
    for (const entry of entries) {
      const day = civilDateKey(entry.civilStartTime);
      addMetric(days, day, "distance", metricPayload({
        sum: Number(entry.distance?.millimetersSum) / 1000000,
        avg: Number(entry.distance?.millimetersSum) / 1000000,
        unit: "km",
        dimension: "activity",
      }));
      addMetric(days, day, "flights_climbed", metricPayload({
        sum: Number(entry.floors?.countSum),
        avg: Number(entry.floors?.countSum),
        unit: "flights",
        dimension: "activity",
      }));
      addMetric(days, day, "active_calories", metricPayload({
        sum: Number(entry.activeEnergyBurned?.kcalSum),
        avg: Number(entry.activeEnergyBurned?.kcalSum),
        unit: "kcal",
        dimension: "activity",
      }));
      addMetric(days, day, "heart_rate", metricPayload({
        avg: Number(entry.heartRate?.beatsPerMinuteAvg),
        min: Number(entry.heartRate?.beatsPerMinuteMin),
        max: Number(entry.heartRate?.beatsPerMinuteMax),
        unit: "bpm",
        dimension: "cardiovascular",
      }));
      addMetric(days, day, "weight", metricPayload({
        avg: Number(entry.weight?.weightGramsAvg) / 1000,
        unit: "kg",
        dimension: "body",
      }));
    }
  }
  for (const [day, metrics] of Object.entries(googleHealthVitals(data))) {
    for (const [key, value] of Object.entries(metrics)) {
      addMetric(days, day, key, value);
    }
  }
  const sleepByDay = normalizeGoogleHealthSleep(data.sleep);
  for (const [day, sleep] of Object.entries(sleepByDay)) {
    const hours = sleep.minutes / 60;
    const sleepMetric = {
      avg: hours,
      min: hours,
      max: hours,
      unit: "hours",
      dimension: "sleep",
      stages: sleep.stages || {},
    };
    if (sleep.bedtime) {
      sleepMetric.bedtime = Timestamp.fromDate(sleep.bedtime);
    }
    if (sleep.wakeTime) {
      sleepMetric.wakeTime = Timestamp.fromDate(
          sleep.wakeTime,
      );
    }
    if (sleep.efficiency !== undefined) {
      sleepMetric.efficiency = sleep.efficiency;
    }
    addMetric(days, day, "sleep", sleepMetric);
  }
  return days;
}

function addFitbitWellness(days, activityGoals) {
  const dates = Object.keys(days).sort();
  for (const date of dates) {
    const metrics = days[date];
    let weightedScore = 0;
    let totalWeight = 0;
    const sleep = metrics.sleep?.avg;
    const steps = metrics.steps?.sum;
    const exerciseMinutes = metrics.exercise_time?.sum;
    const activeCalories = metrics.active_calories?.sum;
    const activity = calculateActivityScore({
      steps,
      exerciseMinutes,
      activeCalories,
      stepsGoal: activityGoals.steps,
      exerciseMinutesGoal: activityGoals.exerciseMinutes,
      activeCaloriesGoal: activityGoals.activeCalories,
    });
    if (Number.isFinite(sleep)) {
      weightedScore += Math.max(0, Math.min(100, sleep / 8 * 100)) * 0.30;
      totalWeight += 30;
    }
    if (activity !== null) {
      weightedScore += activity.score * 0.20;
      totalWeight += 20;
    }
    if (totalWeight > 0) {
      metrics.wellness = {
        avg: weightedScore / totalWeight * 100,
        unit: "score",
        source: "computed",
        computedAt: FieldValue.serverTimestamp(),
      };
    }
  }
}

// =============================================================================
// WHOOP OAuth
//
// The callable returns only the consent URL. The client secret, authorization
// code, and eventual tokens remain in Firebase Functions.
// =============================================================================

const _WHOOP_AUTHORIZATION_URL =
    "https://api.prod.whoop.com/oauth/oauth2/auth";
const _WHOOP_TOKEN_URL = "https://api.prod.whoop.com/oauth/oauth2/token";
const _WHOOP_IOS_CALLBACK = "vivordo-whoop://oauth2redirect";
const _WHOOP_SECRETS = [whoopClientId, whoopClientSecret];
const _WHOOP_SCOPES = [
  "offline",
  "read:sleep",
  "read:recovery",
  // Cycles carry WHOOP's step count.
  "read:cycles",
];

async function requestWhoopToken(parameters) {
  const response = await fetch(_WHOOP_TOKEN_URL, {
    method: "POST",
    signal: AbortSignal.timeout(15000),
    headers: {
      "Content-Type": "application/x-www-form-urlencoded",
      "Accept": "application/json",
    },
    body: new URLSearchParams({
      ...parameters,
      client_id: whoopClientId.value(),
      client_secret: whoopClientSecret.value(),
    }),
  });
  const body = await response.json().catch(() => ({}));
  if (!response.ok || typeof body.access_token !== "string") {
    console.error("[WHOOP] token request failed", response.status, {
      error: body.error,
      errorDescription: body.error_description,
    });
    if (response.status === 400 || response.status === 401) {
      throw new HttpsError(
          "unauthenticated",
          "WHOOP authorization has expired. Reconnect WHOOP.",
      );
    }
    if (response.status === 429) {
      throw new HttpsError(
          "resource-exhausted",
          "WHOOP request limit reached. Please try again later.",
      );
    }
    throw new HttpsError(
        "unavailable",
        "WHOOP authorization could not be completed.",
    );
  }
  return body;
}

async function saveWhoopTokens(uid, tokens) {
  const expiresIn = Number(tokens.expires_in || 3600);
  const expiresAt = Timestamp.fromMillis(
      Date.now() + expiresIn * 1000,
  );
  const values = {
    accessToken: tokens.access_token,
    tokenType: tokens.token_type || "Bearer",
    expiresAt,
    refreshLease: FieldValue.delete(),
    updatedAt: FieldValue.serverTimestamp(),
  };
  // Refresh responses may omit scope; do not erase the original grant.
  if (typeof tokens.scope === "string") values.scope = tokens.scope;
  if (tokens.refresh_token) values.refreshToken = tokens.refresh_token;
  await admin.firestore()
      .collection("whoop_credentials")
      .doc(uid)
      .set(values, {merge: true});
}

async function invalidateWhoopAuthorization(uid) {
  const firestore = admin.firestore();
  const batch = firestore.batch();
  batch.delete(firestore.collection("whoop_credentials").doc(uid));
  batch.set(firestore.collection("users").doc(uid), {
    whoopConnected: false,
    whoopAuthorizationExpiredAt:
        FieldValue.serverTimestamp(),
  }, {merge: true});
  await batch.commit();
}

async function throwWhoopReconnectRequired(uid, error) {
  if (!isWhoopAuthorizationFailureCode(error?.code)) return;
  try {
    await invalidateWhoopAuthorization(uid);
  } catch (stateError) {
    console.error(
        "[WHOOP] failed to persist expired authorization state",
        stateError,
    );
  }
  throw new HttpsError(
      "failed-precondition",
      "WHOOP authorization has expired. Reconnect WHOOP.",
      {whoopReconnectRequired: true},
  );
}

function wait(milliseconds) {
  return new Promise((resolve) => setTimeout(resolve, milliseconds));
}

async function getWhoopAccessToken(uid, invalidAccessToken) {
  const reference =
      admin.firestore().collection("whoop_credentials").doc(uid);
  for (let attempt = 0; attempt < 20; attempt++) {
    const now = Date.now();
    const leaseId = crypto.randomBytes(16).toString("hex");
    let result;
    await admin.firestore().runTransaction(async (transaction) => {
      const snapshot = await transaction.get(reference);
      if (!snapshot.exists) {
        result = {missing: true};
        return;
      }
      const credentials = snapshot.data();
      const expiresAt = credentials.expiresAt?.toMillis?.() || 0;
      const tokenWasReplaced = invalidAccessToken &&
          credentials.accessToken !== invalidAccessToken;
      const canReuse = tokenWasReplaced ? expiresAt > now :
          !invalidAccessToken && expiresAt > now + 5 * 60 * 1000;
      if (canReuse && credentials.accessToken) {
        result = {accessToken: credentials.accessToken};
        return;
      }

      const leaseExpiresAt =
          credentials.refreshLease?.expiresAt?.toMillis?.() || 0;
      if (leaseExpiresAt > now) {
        result = {waiting: true};
        return;
      }
      if (!credentials.refreshToken) {
        result = {missingRefreshToken: true};
        return;
      }
      transaction.set(reference, {
        refreshLease: {
          id: leaseId,
          expiresAt: Timestamp.fromMillis(now + 60 * 1000),
        },
      }, {merge: true});
      result = {
        refreshToken: credentials.refreshToken,
        leaseId,
      };
    });

    if (result.missing) {
      throw new HttpsError(
          "failed-precondition",
          "Connect WHOOP before syncing.",
      );
    }
    if (result.missingRefreshToken) {
      throw new HttpsError(
          "failed-precondition",
          "Reconnect WHOOP to grant offline access.",
      );
    }
    if (result.accessToken) return result.accessToken;
    if (result.refreshToken) {
      try {
        const tokens = await requestWhoopToken({
          grant_type: "refresh_token",
          refresh_token: result.refreshToken,
          scope: "offline",
        });
        await saveWhoopTokens(uid, tokens);
        return tokens.access_token;
      } catch (error) {
        await admin.firestore().runTransaction(async (transaction) => {
          const snapshot = await transaction.get(reference);
          if (snapshot.data()?.refreshLease?.id === result.leaseId) {
            transaction.set(reference, {
              refreshLease: FieldValue.delete(),
            }, {merge: true});
          }
        });
        throw error;
      }
    }
    await wait(500);
  }
  throw new HttpsError(
      "unavailable",
      "WHOOP authorization is being refreshed. Please try again.",
  );
}

const _WHOOP_API = "https://api.prod.whoop.com/developer";

async function whoopApiRequest(uid, path, query, optional = false) {
  let accessToken = await getWhoopAccessToken(uid);
  for (let attempt = 0; attempt < 2; attempt++) {
    const url = new URL(`${_WHOOP_API}${path}`);
    if (query) url.search = new URLSearchParams(query).toString();
    const response = await fetch(url, {
      signal: AbortSignal.timeout(15000),
      headers: {
        "Authorization": `Bearer ${accessToken}`,
        "Accept": "application/json",
      },
    });
    if (response.status === 401 && attempt === 0) {
      accessToken = await getWhoopAccessToken(uid, accessToken);
      continue;
    }
    if (optional && response.status === 404) return null;
    if (response.status === 429) {
      throw new HttpsError(
          "resource-exhausted",
          "WHOOP request limit reached. Please sync again later.",
      );
    }
    if (!response.ok) {
      console.error("[WHOOP] API request failed", response.status, path);
      throw new HttpsError(
          response.status === 401 ? "unauthenticated" : "unavailable",
          "WHOOP data could not be synced.",
      );
    }
    return response.json();
  }
  throw new HttpsError("unauthenticated", "Reconnect WHOOP before syncing.");
}

async function revokeWhoopAccess(uid) {
  let accessToken = await getWhoopAccessToken(uid);
  for (let attempt = 0; attempt < 2; attempt++) {
    let response;
    try {
      response = await fetch(`${_WHOOP_API}/v2/user/access`, {
        method: "DELETE",
        signal: AbortSignal.timeout(15000),
        headers: {
          "Authorization": `Bearer ${accessToken}`,
          "Accept": "application/json",
        },
      });
    } catch (error) {
      console.warn("[WHOOP] revoke request failed", error);
      throw new HttpsError(
          "unavailable",
          "WHOOP could not be disconnected. Please try again.",
      );
    }
    if (response.status === 204 || response.status === 404) return;
    if (response.status === 401) {
      if (attempt === 0) {
        accessToken = await getWhoopAccessToken(uid, accessToken);
        continue;
      }
      // WHOOP no longer accepts either a refreshed or existing credential.
      // Treat the remote authorization as already inaccessible.
      return;
    }
    if (response.status === 429) {
      throw new HttpsError(
          "resource-exhausted",
          "WHOOP request limit reached. Please disconnect again later.",
      );
    }
    console.error("[WHOOP] revoke request failed", response.status);
    throw new HttpsError(
        "unavailable",
        "WHOOP could not be disconnected. Please try again.",
    );
  }
}

async function whoopCollection(uid, path, start, end) {
  const records = [];
  const seenTokens = new Set();
  let nextToken;
  do {
    const query = {
      limit: "25",
      start: start.toISOString(),
      end: end.toISOString(),
    };
    if (nextToken) query.nextToken = nextToken;
    const body = await whoopApiRequest(uid, path, query);
    records.push(...(Array.isArray(body.records) ? body.records : []));
    nextToken = body.next_token;
    if (nextToken && seenTokens.has(nextToken)) {
      throw new HttpsError("unavailable", "WHOOP pagination did not advance.");
    }
    if (nextToken) seenTokens.add(nextToken);
  } while (nextToken);
  return records;
}

/**
 * Atomically selects the WHOOP endpoints due for one sync invocation.
 * Endpoint leases prevent overlapping app lifecycle calls from duplicating
 * the same WHOOP requests.
 *
 * @param {string} uid Firebase user id.
 * @param {boolean} force Whether this is an explicit user refresh.
 * @param {number} timezoneOffsetMinutes User-local UTC offset in minutes.
 * @return {Promise<Object>} Claimed endpoints and their schedule slot.
 */
async function claimWhoopSync(uid, force, timezoneOffsetMinutes) {
  const reference = admin.firestore()
      .collection("whoop_credentials")
      .doc(uid);
  const nowMs = Date.now();
  const claimId = crypto.randomBytes(16).toString("hex");
  return admin.firestore().runTransaction(async (transaction) => {
    const snapshot = await transaction.get(reference);
    if (!snapshot.exists) {
      throw new HttpsError(
          "failed-precondition",
          "Connect WHOOP before syncing.",
      );
    }
    const credentials = snapshot.data() || {};
    const state = credentials.syncState || {};
    const schedule = dueWhoopEndpoints({
      nowMs,
      force,
      timezoneOffsetMinutes,
      lastSleepMorningDate: state.lastSleepMorningDate,
      lastSleepMiddayDate: state.lastSleepMiddayDate,
    });
    const leases = credentials.syncLeases || {};
    const leaseAvailable = (endpoint) =>
      (endpoint?.expiresAt?.toMillis?.() || 0) <= nowMs;
    const sleep = schedule.sleep && leaseAvailable(leases.sleep);
    if (sleep) {
      const expiresAt = Timestamp.fromMillis(
          nowMs + 2 * 60 * 1000,
      );
      const nextLeases = {...leases};
      if (sleep) nextLeases.sleep = {id: claimId, expiresAt};
      transaction.set(reference, {syncLeases: nextLeases}, {merge: true});
    }
    return {
      reference,
      claimId,
      sleep,
      localDate: schedule.localDate,
      sleepSlot: schedule.sleepSlot,
      recoveryAuthorized: (credentials.scope || "").split(/\s+/)
          .includes("read:recovery"),
    };
  });
}

/**
 * Releases endpoint leases and advances only schedules whose data was saved.
 *
 * @param {Object} claim Claim returned by claimWhoopSync.
 * @param {Object} succeeded Per-endpoint save results.
 * @return {Promise<void>}
 */
async function finishWhoopSync(claim, succeeded) {
  if (!claim.sleep) return;
  await admin.firestore().runTransaction(async (transaction) => {
    const snapshot = await transaction.get(claim.reference);
    if (!snapshot.exists) return;
    const leases = snapshot.data()?.syncLeases || {};
    const updates = {};
    if (claim.sleep && leases.sleep?.id === claim.claimId) {
      updates["syncLeases.sleep"] = FieldValue.delete();
      if (succeeded.sleep &&
          ["morning", "midday"].includes(claim.sleepSlot)) {
        const slot = claim.sleepSlot === "morning" ? "Morning" : "Midday";
        updates[`syncState.lastSleep${slot}Date`] = claim.localDate;
      }
    }
    if (Object.keys(updates).length > 0) {
      transaction.update(claim.reference, updates);
    }
  });
}

function whoopNumber(value) {
  if (value === null || value === undefined || value === "") return null;
  const number = Number(value);
  return Number.isFinite(number) ? number : null;
}

function setWhoopMetric(days, day, key, values) {
  if (!day) return;
  const payload = {};
  for (const [name, value] of Object.entries(values)) {
    if (value === undefined || value === null) continue;
    if (typeof value === "number" && !Number.isFinite(value)) continue;
    payload[name] = value;
  }
  const hasMeasurement = ["avg", "min", "max", "sum", "count"]
      .some((name) => Number.isFinite(payload[name]));
  if (!hasMeasurement) return;
  if (!days[day]) days[day] = {};
  days[day][key] = {
    ...payload,
    source: "whoop",
    syncedAt: FieldValue.serverTimestamp(),
  };
}

function normalizeWhoopData({sleeps, recoveries = []}) {
  const days = {};
  const sleepTotals = {};
  for (const sleep of sleeps) {
    if (sleep.score_state !== "SCORED" || !sleep.score) continue;
    const day = whoopDateKey(sleep.end, sleep.timezone_offset);
    if (!day) continue;
    const stages = sleep.score.stage_summary || {};
    const stageMinutes = {
      awake: (whoopNumber(stages.total_awake_time_milli) || 0) / 60000,
      core: (whoopNumber(stages.total_light_sleep_time_milli) || 0) / 60000,
      deep: (whoopNumber(stages.total_slow_wave_sleep_time_milli) || 0) /
          60000,
      rem: (whoopNumber(stages.total_rem_sleep_time_milli) || 0) / 60000,
    };
    const asleepMinutes = stageMinutes.core + stageMinutes.deep +
        stageMinutes.rem;
    if (!sleepTotals[day]) {
      sleepTotals[day] = {
        minutes: 0,
        stages: {awake: 0, core: 0, deep: 0, rem: 0},
        bedtime: null,
        wakeTime: null,
        mainSleep: null,
      };
    }
    const total = sleepTotals[day];
    total.minutes += asleepMinutes;
    for (const stage of Object.keys(total.stages)) {
      total.stages[stage] += stageMinutes[stage];
    }
    const start = Date.parse(sleep.start);
    const end = Date.parse(sleep.end);
    if (Number.isFinite(start) &&
        (!total.bedtime || start < total.bedtime.getTime())) {
      total.bedtime = new Date(start);
    }
    if (Number.isFinite(end) &&
        (!total.wakeTime || end > total.wakeTime.getTime())) {
      total.wakeTime = new Date(end);
    }
    if (!sleep.nap) total.mainSleep = sleep;
  }
  for (const [day, total] of Object.entries(sleepTotals)) {
    const score = total.mainSleep?.score || {};
    setWhoopMetric(days, day, "sleep", {
      avg: total.minutes / 60,
      min: total.minutes / 60,
      max: total.minutes / 60,
      unit: "hours",
      dimension: "sleep",
      bedtime: total.bedtime ?
        Timestamp.fromDate(total.bedtime) : null,
      wakeTime: total.wakeTime ?
        Timestamp.fromDate(total.wakeTime) : null,
      stages: total.stages,
      performance: whoopNumber(score.sleep_performance_percentage),
      consistency: whoopNumber(score.sleep_consistency_percentage),
      efficiency: whoopNumber(score.sleep_efficiency_percentage),
    });
  }
  const vitals = whoopVitals(sleeps, recoveries);
  for (const [day, metrics] of Object.entries(vitals)) {
    for (const [key, value] of Object.entries(metrics)) {
      setWhoopMetric(days, day, key, value);
    }
  }
  return days;
}

async function saveAndReconcileWhoopSleep(
    uid,
    days,
    sleeps,
    claim,
    daysBack,
) {
  const firestore = admin.firestore();
  const userReference = firestore.collection("users").doc(uid);
  const metricsCollection = userReference.collection("metrics_daily");
  const presentDays = whoopPresentSleepDays(sleeps);
  const reconciliationDays = whoopReconciliationDays({
    localDate: claim.localDate,
    daysBack,
    includeCurrentDay: claim.sleepSlot === "midday",
  });
  const reconciliationReferences = reconciliationDays.map(
      (day) => metricsCollection.doc(day),
  );

  // A fetch that returned no sleep at all cannot distinguish "no nights" from
  // "could not read nights", so it clears nothing.
  const mayClear = whoopFetchMayClearSleep(presentDays);

  return firestore.runTransaction(async (transaction) => {
    // Do not restore a connection (or deleted imports) if a disconnect won
    // the race while the upstream HTTP requests were running.
    const credentials = await transaction.get(claim.reference);
    const user = await transaction.get(userReference);
    if (!credentials.exists || !user.exists) {
      throw new HttpsError("failed-precondition", "WHOOP was disconnected.");
    }
    const existingSnapshots = reconciliationReferences.length > 0 && mayClear ?
      await transaction.getAll(...reconciliationReferences) : [];
    let removed = 0;
    // Only the deletions are skipped — the writes below still run, so an
    // empty fetch leaves saved nights alone without stalling the sync.
    for (let index = 0; mayClear && index < reconciliationDays.length;
      index += 1) {
      const day = reconciliationDays[index];
      const snapshot = existingSnapshots[index];
      const existingSleep = snapshot.data()?.sleep;
      if (!snapshot.exists || !shouldDeleteWhoopSleep(
          existingSleep,
          presentDays.has(day),
      )) {
        continue;
      }
      const update = {
        sleep: FieldValue.delete(),
        updatedAt: FieldValue.serverTimestamp(),
      };
      for (const key of ["resting_heart_rate", "hrv_rmssd",
        "blood_oxygen", "respiratory_rate"]) {
        if (snapshot.data()?.[key]?.source === "whoop") {
          update[key] = FieldValue.delete();
        }
      }
      transaction.update(reconciliationReferences[index], update);
      removed += 1;
    }

    for (const [day, metrics] of Object.entries(days)) {
      transaction.set(metricsCollection.doc(day), {
        ...metrics,
        date: day,
        updatedAt: FieldValue.serverTimestamp(),
      }, {mergeFields: [...Object.keys(metrics), "date", "updatedAt"]});
    }
    transaction.set(userReference, {
      whoopConnected: true,
      lastWhoopSync: FieldValue.serverTimestamp(),
      lastWhoopSleepSync: FieldValue.serverTimestamp(),
    }, {merge: true});
    return removed;
  });
}

exports.beginWhoopConnection = onCall(
    {secrets: [whoopClientId]},
    async (request) => {
      const uid = requireAuth(request);
      // WHOOP requires client-generated OAuth state values to be 8 characters.
      const state = crypto.randomBytes(6).toString("base64url");
      await admin.firestore()
          .collection("whoop_oauth_states")
          .doc(state)
          .set({
            uid,
            expiresAt: Timestamp.fromMillis(
                Date.now() + 10 * 60 * 1000,
            ),
          });

      const authorizationUrl = new URL(_WHOOP_AUTHORIZATION_URL);
      authorizationUrl.search = new URLSearchParams({
        response_type: "code",
        client_id: whoopClientId.value(),
        redirect_uri: whoopCallbackUrl(),
        scope: _WHOOP_SCOPES.join(" "),
        state,
      }).toString();
      return {authorizationUrl: authorizationUrl.toString()};
    },
);

exports.whoopOAuthCallback = onRequest(
    {secrets: _WHOOP_SECRETS},
    async (request, response) => {
      const state = request.query.state;
      const code = request.query.code;
      const oauthError = request.query.error;
      const fail = (message) => response.redirect(
          `${_WHOOP_IOS_CALLBACK}?error=authorization_failed&` +
          `error_description=${encodeURIComponent(message)}`,
      );
      if (typeof state !== "string") return fail("Missing OAuth state.");

      const reference = admin.firestore()
          .collection("whoop_oauth_states")
          .doc(state);
      let values;
      await admin.firestore().runTransaction(async (transaction) => {
        const snapshot = await transaction.get(reference);
        if (snapshot.exists) {
          values = snapshot.data();
          transaction.delete(reference);
        }
      });
      if (!values || (values.expiresAt?.toMillis?.() || 0) < Date.now()) {
        return fail("The authorization request expired.");
      }
      if (oauthError || typeof code !== "string") {
        return fail("WHOOP authorization was cancelled.");
      }

      try {
        const tokens = await requestWhoopToken({
          grant_type: "authorization_code",
          code,
          redirect_uri: whoopCallbackUrl(),
        });
        // OAuth may omit scope when the grant exactly matches the request.
        if (tokens.scope === undefined) tokens.scope = _WHOOP_SCOPES.join(" ");
        await saveWhoopTokens(values.uid, tokens);
        await admin.firestore().collection("users").doc(values.uid).set({
          whoopConnected: true,
          whoopConnectedAt: FieldValue.serverTimestamp(),
          // False until reconnected for accounts connected before steps.
          whoopStepsAuthorized: whoopStepsAuthorized(tokens.scope),
        }, {merge: true});
        return response.redirect(`${_WHOOP_IOS_CALLBACK}?status=success`);
      } catch (error) {
        console.error("[WHOOP] OAuth callback failed", error);
        return fail("WHOOP could not complete authorization.");
      }
    },
);

// The least time between WHOOP step refreshes, unless forced: WHOOP limits
// requests per app.
const _WHOOP_STEPS_INTERVAL_MS = 10 * 60 * 1000;

// How long after a midnight its WHOOP step mark still means midnight.
const _WHOOP_MARK_LATE_MS = 2 * 60 * 60 * 1000;

/**
 * The WHOOP cycle that started last.
 * @param {object[]} cycles WHOOP cycle records.
 * @return {?object}
 */
function latestCycle(cycles) {
  return (cycles || []).reduce((latest, cycle) =>
    !latest || Date.parse(cycle?.start) > Date.parse(latest.start) ?
      cycle : latest, null);
}

/**
 * Writes WHOOP's steps per day (whoop_steps.js) next to Apple Health's,
 * and takes them off days a cycle has moved away from.
 * @param {string} uid Account ID.
 * @param {object[]} cycles WHOOP cycle records.
 * @param {?object} marks Midnight marks, by cycle id.
 * @return {Promise<number>} Days with WHOOP steps.
 */
async function saveWhoopSteps(uid, cycles, marks) {
  const firestore = admin.firestore();
  const metrics = firestore.collection("users").doc(uid)
      .collection("metrics_daily");
  const byDay = whoopCycleSteps(cycles, Date.now(), marks || {});
  for (const [day, whoopSum] of Object.entries(byDay)) {
    const reference = metrics.doc(day);
    await firestore.runTransaction(async (transaction) => {
      const existing = (await transaction.get(reference)).data()?.steps;
      if (existing?.whoopSum === whoopSum) return;
      transaction.set(reference, {
        steps: {
          ...mergeWhoopSteps(existing, whoopSum),
          whoopSyncedAt: FieldValue.serverTimestamp(),
        },
        date: day,
        updatedAt: FieldValue.serverTimestamp(),
      }, {merge: true});
    });
  }
  for (const day of whoopStepsGaps(cycles, byDay)) {
    const reference = metrics.doc(day);
    await firestore.runTransaction(async (transaction) => {
      const existing = (await transaction.get(reference)).data()?.steps;
      if (existing?.whoopSum === undefined) return;
      // update, not a merge: the whole steps map is replaced, so
      // WHOOP's count goes with it.
      transaction.update(reference, {
        steps: stepsWithoutWhoop(existing) ?? FieldValue.delete(),
        updatedAt: FieldValue.serverTimestamp(),
      });
    });
  }
  return Object.keys(byDay).length;
}

// Every 15 minutes: WHOOP's running step count as each WHOOP user's local
// midnight passes, so a cycle splits into calendar days (whoop_steps.js),
// and the day that ended gets its final count with the app closed.
exports.snapshotWhoopSteps = onSchedule({
  schedule: "*/15 * * * *",
  timeZone: "UTC",
  secrets: _WHOOP_SECRETS,
  timeoutSeconds: 540,
}, async () => {
  const firestore = admin.firestore();
  const now = Date.now();
  const due = await firestore.collection("whoop_credentials")
      .where("stepsMidnightAt", "<=", Timestamp.fromMillis(now)).get();
  let marked = 0;
  for (const document of due.docs) {
    const data = document.data();
    const midnight = data.stepsMidnightAt.toMillis();
    try {
      if (!whoopStepsAuthorized(data.scope)) {
        await document.ref.update({stepsMidnightAt: FieldValue.delete()});
        continue;
      }
      // Too late to mean midnight (WHOOP was down): wait for the next one.
      const cycles = now - midnight > _WHOOP_MARK_LATE_MS ? [] :
        await whoopCollection(document.id, "/v2/cycle",
            new Date(now - 3 * 86400000), new Date(now));
      const mark = cycles.map((cycle) => midnightMark(cycle, midnight))
          .find(Boolean);
      const marks = {...(data.stepMarks || {})};
      if (mark) marks[mark.id] = {...marks[mark.id], [mark.day]: mark.count};
      // Cycles over 40 days old are past any sync's reach.
      const oldest = new Date(now - 40 * 86400000).toISOString().slice(0, 10);
      for (const [id, days] of Object.entries(marks)) {
        if (Object.keys(days).every((day) => day < oldest)) delete marks[id];
      }
      const offset = latestCycle(cycles)?.timezone_offset ??
        data.stepsTimezoneOffset;
      await document.ref.update({
        stepMarks: marks,
        stepsMidnightAt: Timestamp.fromMillis(nextMidnight(now, offset)),
        ...(offset ? {stepsTimezoneOffset: offset} : {}),
      });
      if (mark) {
        await saveWhoopSteps(document.id, cycles, marks);
        marked++;
      }
    } catch (error) {
      // Left due, so the next run tries again.
      console.warn("[WHOOP] midnight steps mark failed", document.id,
          error?.message);
    }
  }
  if (due.size) console.log("WHOOP midnight steps", {due: due.size, marked});
});

/**
 * Saves WHOOP's step count (each cycle's, filed by day as whoop_steps.js
 * says) next to Apple Health's; the day's steps are the larger.
 * Today's cycle is "steps so far", so this runs through the day (on app
 * open, at most every 10 minutes), apart from the sleep schedule.
 */
exports.syncWhoopSteps = onCall(
    {secrets: _WHOOP_SECRETS, timeoutSeconds: 60},
    async (request) => {
      const uid = requireAuth(request);
      const requestedDays = Number(request.data?.daysBack || 2);
      const daysBack = Math.max(1, Math.min(30,
          Math.floor(Number.isFinite(requestedDays) ? requestedDays : 2)));
      const force = request.data?.force === true;
      const firestore = admin.firestore();
      const credentials = firestore.collection("whoop_credentials").doc(uid);
      const userReference = firestore.collection("users").doc(uid);

      let stored = {};
      const due = await firestore.runTransaction(async (transaction) => {
        const snapshot = await transaction.get(credentials);
        if (!snapshot.exists) {
          throw new HttpsError(
              "failed-precondition",
              "Connect WHOOP before syncing.",
          );
        }
        const data = snapshot.data() || {};
        stored = data;
        if (!whoopStepsAuthorized(data.scope)) return "permission_required";
        const last = data.stepsSyncedAt?.toMillis?.() || 0;
        if (!force && Date.now() - last < _WHOOP_STEPS_INTERVAL_MS) {
          return "not_due";
        }
        transaction.set(credentials, {
          stepsSyncedAt: FieldValue.serverTimestamp(),
        }, {merge: true});
        return "due";
      });
      if (due === "permission_required") {
        await userReference.set({whoopStepsAuthorized: false}, {merge: true});
        return {steps: due};
      }
      if (due === "not_due") return {steps: due};

      const end = new Date();
      const start = new Date(end);
      // A day extra: a cycle starts the morning before it ends.
      start.setUTCDate(start.getUTCDate() - daysBack - 1);
      start.setUTCHours(0, 0, 0, 0);
      let cycles;
      try {
        cycles = await whoopCollection(uid, "/v2/cycle", start, end);
      } catch (error) {
        await throwWhoopReconnectRequired(uid, error);
        if (error instanceof HttpsError) throw error;
        console.error("[WHOOP] steps sync failed", error);
        throw new HttpsError("unavailable", "WHOOP steps could not be synced.");
      }
      const days = await saveWhoopSteps(uid, cycles, stored.stepMarks);
      // Starts the midnight marks (snapshotWhoopSteps keeps them going),
      // or restarts them if they stopped.
      const midnightAt = stored.stepsMidnightAt?.toMillis?.();
      const offset = latestCycle(cycles)?.timezone_offset;
      if (offset && !(Date.now() - midnightAt <= _WHOOP_MARK_LATE_MS)) {
        await credentials.set({
          stepsMidnightAt: Timestamp.fromMillis(
              nextMidnight(Date.now(), offset)),
          stepsTimezoneOffset: offset,
        }, {merge: true});
      }
      await userReference.set({whoopStepsAuthorized: true}, {merge: true});
      return {steps: "synced", days};
    },
);

exports.syncWhoop = onCall(
    {secrets: _WHOOP_SECRETS, timeoutSeconds: 120},
    async (request) => {
      const uid = requireAuth(request);
      const rawRequestedDays = Number(request.data?.daysBack || 30);
      const requestedDays = Number.isFinite(rawRequestedDays) ?
        rawRequestedDays : 30;
      const daysBack = Math.max(1, Math.min(30, Math.floor(requestedDays)));
      const force = request.data?.force === true;
      const timezoneOffsetMinutes =
        Number(request.data?.timezoneOffsetMinutes || 0);
      let claim;
      try {
        claim = await claimWhoopSync(
            uid,
            force,
            timezoneOffsetMinutes,
        );
      } catch (error) {
        await throwWhoopReconnectRequired(uid, error);
        throw error;
      }
      if (!claim.sleep) {
        return {
          daysSynced: 0,
          records: {sleeps: 0},
          endpoints: {sleep: "not_due"},
        };
      }

      // Scheduled refreshes need only the current/previous local day. Explicit
      // user refreshes retain the requested history window.
      const effectiveDaysBack = force ? daysBack : 2;
      const end = new Date();
      const start = new Date(end);
      // Fetch one extra UTC day so timezone boundaries cannot make the oldest
      // local reconciliation day look falsely absent.
      start.setUTCDate(start.getUTCDate() - effectiveDaysBack);
      start.setUTCHours(0, 0, 0, 0);

      try {
        const sleeps = await whoopCollection(
            uid,
            "/v2/activity/sleep",
            start,
            end,
        );
        // Vitals are best-effort: sleep already succeeded with this token, so
        // a recovery failure must not fail the sync or force a reconnect.
        let recoveries = [];
        let vitals = claim.recoveryAuthorized ?
          "synced" : "permission_required";
        if (claim.recoveryAuthorized) {
          try {
            recoveries = await whoopCollection(uid, "/v2/recovery", start, end);
          } catch (error) {
            console.warn("[WHOOP] recovery fetch failed; syncing sleep only",
                error);
            vitals = "failed";
          }
        }
        const days = normalizeWhoopData({sleeps, recoveries});
        const sleepRemoved = await saveAndReconcileWhoopSleep(
            uid,
            days,
            sleeps,
            claim,
            effectiveDaysBack,
        );
        await finishWhoopSync(claim, {sleep: true});
        return {
          daysSynced: Object.keys(days).length,
          sleepRemoved,
          records: {sleeps: sleeps.length, recoveries: recoveries.length},
          endpoints: {sleep: "synced", vitals},
        };
      } catch (error) {
        await finishWhoopSync(claim, {sleep: false});
        await throwWhoopReconnectRequired(uid, error);
        if (error instanceof HttpsError) throw error;
        console.error("[WHOOP] health sync failed", error);
        throw new HttpsError(
            "unavailable",
            "WHOOP could not be synced. Please try again.",
        );
      }
    },
);

/**
 * Deletes imported WHOOP measurements while preserving other providers in the
 * same daily documents. Kept separate so full account deletion can invoke the
 * same cleanup before removing the user tree.
 *
 * @param {string} uid Authenticated Firebase user ID.
 * @return {Promise<number>} Number of affected daily documents.
 */
async function deleteWhoopImportedData(uid) {
  const firestore = admin.firestore();
  const userReference = firestore.collection("users").doc(uid);
  await userReference.set({
    whoopDataDeletionStatus: "pending",
    whoopDataDeletionStartedAt:
      FieldValue.serverTimestamp(),
  }, {merge: true});

  try {
    const metrics = await userReference.collection("metrics_daily").get();
    const writer = firestore.bulkWriter();
    let affectedDays = 0;
    for (const document of metrics.docs) {
      const plan = whoopDeletionPlan(document.data());
      if (!plan.changed) continue;
      const update = {
        ...plan.setFields,
        updatedAt: FieldValue.serverTimestamp(),
      };
      for (const path of plan.deletePaths) {
        update[path] = FieldValue.delete();
      }
      writer.update(document.ref, update);
      affectedDays += 1;
    }
    await writer.close();
    await userReference.set({
      whoopImportedDataRetained: false,
      whoopDataDeletionStatus: "complete",
      whoopDataDeletedAt: FieldValue.serverTimestamp(),
      whoopDataDeletionAffectedDays: affectedDays,
    }, {merge: true});
    return affectedDays;
  } catch (error) {
    await userReference.set({
      whoopDataDeletionStatus: "failed",
      whoopDataDeletionFailedAt:
        FieldValue.serverTimestamp(),
    }, {merge: true});
    throw error;
  }
}

exports.disconnectWhoop = onCall(
    {secrets: _WHOOP_SECRETS},
    async (request) => {
      const uid = requireAuth(request);
      const deleteImportedData = request.data?.deleteImportedData === true;
      const credentials = admin.firestore()
          .collection("whoop_credentials")
          .doc(uid);
      const snapshot = await credentials.get();
      if (snapshot.exists) {
        try {
          await revokeWhoopAccess(uid);
        } catch (error) {
          if (!["unauthenticated", "failed-precondition"]
              .includes(error?.code)) {
            throw error;
          }
          console.info("[WHOOP] remote authorization already inaccessible");
        }
      }

      const batch = admin.firestore().batch();
      batch.delete(credentials);
      batch.set(admin.firestore().collection("users").doc(uid), {
        whoopConnected: false,
        whoopDisconnectedAt: FieldValue.serverTimestamp(),
        whoopImportedDataRetained: deleteImportedData ? null : true,
        whoopDataDeletionStatus: deleteImportedData ?
          "pending" : "not_requested",
      }, {merge: true});
      await batch.commit();
      const affectedDays = deleteImportedData ?
        await deleteWhoopImportedData(uid) : 0;
      return {
        connected: false,
        importedDataDeleted: deleteImportedData,
        affectedDays,
      };
    },
);

exports.beginFitbitConnection = onCall(
    {secrets: [googleHealthClientId]},
    async (request) => {
      const uid = requireAuth(request);
      const state = crypto.randomBytes(32).toString("base64url");
      await admin.firestore()
          .collection("google_health_oauth_states")
          .doc(state)
          .set({
            uid,
            expiresAt: Timestamp.fromMillis(
                Date.now() + 10 * 60 * 1000,
            ),
          });
      const authorizationUrl = new URL(
          "https://accounts.google.com/o/oauth2/v2/auth",
      );
      authorizationUrl.search = new URLSearchParams({
        response_type: "code",
        client_id: googleHealthClientId.value(),
        redirect_uri: googleHealthCallbackUrl(),
        scope: _GOOGLE_SCOPES.join(" "),
        access_type: "offline",
        prompt: "consent",
        include_granted_scopes: "true",
        state,
      }).toString();
      return {authorizationUrl: authorizationUrl.toString()};
    },
);

exports.googleHealthOAuthCallback = onRequest(
    {secrets: _GOOGLE_HEALTH_SECRETS},
    async (request, response) => {
      const state = request.query.state;
      const code = request.query.code;
      const oauthError = request.query.error;
      const fail = (message) => response.redirect(
          `${_IOS_CALLBACK}?error=authorization_failed&` +
          `error_description=${encodeURIComponent(message)}`,
      );
      if (typeof state !== "string") return fail("Missing OAuth state.");
      const reference = admin.firestore()
          .collection("google_health_oauth_states")
          .doc(state);
      const snapshot = await reference.get();
      await reference.delete();
      const values = snapshot.data();
      if (!snapshot.exists ||
          (values?.expiresAt?.toMillis?.() || 0) < Date.now()) {
        return fail("The authorization request expired.");
      }
      if (oauthError || typeof code !== "string") {
        return fail("Google Health authorization was cancelled.");
      }
      try {
        const tokens = await requestGoogleToken({
          grant_type: "authorization_code",
          code,
          redirect_uri: googleHealthCallbackUrl(),
        });
        await saveGoogleHealthTokens(values.uid, tokens);
        await admin.firestore().collection("users").doc(values.uid).set({
          fitbitConnected: true,
          fitbitConnectedAt: FieldValue.serverTimestamp(),
        }, {merge: true});
        return response.redirect(`${_IOS_CALLBACK}?status=success`);
      } catch (error) {
        console.error("[Google Health] OAuth callback failed", error);
        return fail("Google Health could not complete authorization.");
      }
    },
);

exports.syncFitbit = onCall(
    {secrets: _GOOGLE_HEALTH_SECRETS, timeoutSeconds: 120},
    async (request) => {
      const uid = requireAuth(request);
      const requestedDays = Number(request.data?.daysBack || 30);
      const daysBack = Math.max(1, Math.min(30, Math.floor(requestedDays)));
      const endDate = new Date();
      const startDate = new Date();
      startDate.setUTCDate(endDate.getUTCDate() - daysBack + 1);
      const exclusiveEndDate = new Date(endDate);
      exclusiveEndDate.setUTCDate(exclusiveEndDate.getUTCDate() + 1);

      const accessToken = await getGoogleHealthAccessToken(uid);
      const raw = await fetchGoogleHealthData(
          accessToken,
          startDate,
          exclusiveEndDate,
      );
      const days = normalizeGoogleHealthData(raw);
      const firestore = admin.firestore();
      const userReference = firestore.collection("users").doc(uid);
      const entries = Object.entries(days);
      const references = entries.map(([day]) => userReference
          .collection("metrics_daily")
          .doc(day));
      // WHOOP is the highest-priority wearable. A transaction makes the
      // decision deterministic even if WHOOP and Fitbit finish syncing at
      // nearly the same time.
      const daysSynced = await firestore.runTransaction(async (transaction) => {
        const credentials = await transaction.get(
            firestore.collection("google_health_credentials").doc(uid));
        if (!credentials.exists) {
          throw new HttpsError("failed-precondition", "Fitbit disconnected.");
        }
        const snapshots = references.length > 0 ?
          await transaction.getAll(userReference, ...references) :
          [await transaction.get(userReference)];
        const userSnapshot = snapshots[0];
        if (!userSnapshot.exists) {
          throw new HttpsError("failed-precondition", "Account unavailable.");
        }
        const existingSnapshots = snapshots.slice(1);
        const whoopConnected =
            userSnapshot.data()?.whoopConnected === true;
        const resolvedDays = {};
        const mergedDays = {};
        let written = 0;
        for (let index = 0; index < entries.length; index += 1) {
          const [day, metrics] = entries[index];
          const existing = existingSnapshots[index]?.data() || {};
          const resolvedMetrics = {};
          for (const [key, value] of Object.entries(metrics)) {
            const existingSource = existing[key]?.source;
            if (whoopConnected && existingSource === "whoop") continue;
            resolvedMetrics[key] = value;
          }
          if (Object.keys(resolvedMetrics).length === 0) continue;
          resolvedDays[day] = resolvedMetrics;
          mergedDays[day] = {...existing, ...resolvedMetrics};
        }
        // Scores must use the selected canonical values, including WHOOP and
        // Apple fallback data, not values discarded by source precedence.
        addFitbitWellness(mergedDays,
            activityGoalsFromUserData(userSnapshot.data()));
        for (let index = 0; index < entries.length; index += 1) {
          const day = entries[index][0];
          const resolvedMetrics = resolvedDays[day];
          if (!resolvedMetrics) continue;
          if (mergedDays[day].wellness) {
            resolvedMetrics.wellness = mergedDays[day].wellness;
          }
          transaction.set(references[index], {
            ...resolvedMetrics,
            date: day,
            updatedAt: FieldValue.serverTimestamp(),
          }, {mergeFields: [...Object.keys(resolvedMetrics),
            "date", "updatedAt"]});
          written += 1;
        }
        transaction.set(userReference, {
          fitbitConnected: true,
          lastFitbitSync: FieldValue.serverTimestamp(),
        }, {merge: true});
        return written;
      });
      return {daysSynced};
    },
);

async function deleteQueryDocuments(query) {
  const snapshot = await query.get();
  if (snapshot.empty) return 0;
  const writer = admin.firestore().bulkWriter();
  for (const document of snapshot.docs) writer.delete(document.ref);
  await writer.close();
  return snapshot.size;
}

async function deleteCircleRelationships(uid) {
  const db = admin.firestore();
  const friends = await db.collection("users").doc(uid)
      .collection("circle").doc("relationships")
      .collection("friends").get();
  if (!friends.empty) {
    const writer = db.bulkWriter();
    for (const friend of friends.docs) {
      const friendUid = friend.data()?.uid || friend.id;
      if (typeof friendUid !== "string" || !friendUid) continue;
      writer.delete(db.collection("users").doc(friendUid)
          .collection("circle").doc("relationships")
          .collection("friends").doc(uid));
    }
    await writer.close();
  }
}

async function deleteUserChallenges(uid) {
  const db = admin.firestore();
  const challenges = await db.collection("challenges")
      .where("participantUids", "array-contains", uid).get();
  for (const challengeDocument of challenges.docs) {
    const challengeReference = challengeDocument.ref;
    const outcome = await db.runTransaction(async (transaction) => {
      const challengeSnapshot = await transaction.get(challengeReference);
      if (!challengeSnapshot.exists) return null;
      const participantReference = challengeReference
          .collection("participants").doc(uid);
      const participantSnapshot = await transaction.get(participantReference);
      const participantProgress = participantSnapshot.data()?.progress || 0;
      const plan = challengeDeletionPlan(
          challengeSnapshot.data(),
          uid,
          participantProgress,
      );
      if (plan.deleteChallenge) return plan;

      const now = FieldValue.serverTimestamp();
      transaction.update(challengeReference, {...plan.update, updatedAt: now});
      transaction.delete(participantReference);
      for (const remainingUid of plan.remainingParticipantUids) {
        const membership = db.collection("challenge_memberships")
            .doc(remainingUid).collection("items")
            .doc(challengeReference.id);
        const update = {
          participantUids: plan.remainingParticipantUids,
          participantCount: plan.remainingParticipantUids.length,
          creatorUid: plan.update.creatorUid,
          creatorName: plan.update.creatorName,
          updatedAt: now,
        };
        if (plan.update.status === "cancelled") {
          update.status = "cancelled";
        }
        if (remainingUid === plan.newCreatorUid) {
          update.role = "creator";
          if (plan.update.status !== "cancelled") update.status = "waiting";
        }
        transaction.set(membership, update, {merge: true});
      }
      if (plan.newCreatorUid) {
        const participantUpdate = {role: "creator", updatedAt: now};
        if (plan.newCreatorWasPending) {
          participantUpdate.status = "accepted";
          participantUpdate.acceptedAt = now;
        }
        transaction.set(challengeReference.collection("participants")
            .doc(plan.newCreatorUid), participantUpdate, {merge: true});
      }
      return plan;
    });
    if (outcome?.deleteChallenge) {
      await db.recursiveDelete(challengeReference);
    }
  }
}

async function deleteGlobalUserReferences(uid) {
  const db = admin.firestore();
  const queries = [
    db.collection("circle_usernames").where("uid", "==", uid),
    db.collection("circle_friend_codes").where("uid", "==", uid),
    db.collection("whoop_oauth_states").where("uid", "==", uid),
    db.collection("google_health_oauth_states").where("uid", "==", uid),
    db.collection("goals").where("userId", "==", uid),
    db.collection("metrics_daily").where("userId", "==", uid),
    db.collection("questionnaire_responses").where("userId", "==", uid),
    db.collection("questionaire_responses").where("userId", "==", uid),
    db.collection("insights").where("userId", "==", uid),
    db.collection("bug_reports").where("userId", "==", uid),
    db.collection("batch_jobs").where("userId", "==", uid),
    db.collection("baas_scores").where("userId", "==", uid),
    db.collection("baas_scores_full").where("userId", "==", uid),
    db.collection("baas_training_samples").where("user_id", "==", uid),
    db.collectionGroup("friend_requests").where("fromUid", "==", uid),
    db.collectionGroup("comments").where("authorUid", "==", uid),
    db.collectionGroup("likes").where("userUid", "==", uid),
    db.collectionGroup("contributions").where("uid", "==", uid),
    db.collectionGroup("circle_engagement").where("actorUid", "==", uid),
  ];
  for (const query of queries) await deleteQueryDocuments(query);
  // Entries for this account left in other people's friends lists (the
  // account's own list, walked above, may not name them all). Needs the
  // friends.uid index; without it the rest of the deletion still goes on.
  await deleteQueryDocuments(
      db.collectionGroup("friends").where("uid", "==", uid),
  ).catch((error) =>
    console.error("[Account deletion] friend mirrors left", error));
}

async function revokeConnectedProviders(uid) {
  const db = admin.firestore();
  const whoopCredentials = db.collection("whoop_credentials").doc(uid);
  const googleCredentials = db.collection("google_health_credentials").doc(uid);
  const [whoopSnapshot, googleSnapshot] = await Promise.all([
    whoopCredentials.get(),
    googleCredentials.get(),
  ]);
  if (whoopSnapshot.exists) {
    await revokeWhoopAccess(uid);
  }
  if (googleSnapshot.exists) {
    await revokeGoogleHealthAccess(uid);
  }
  await Promise.all([whoopCredentials.delete(), googleCredentials.delete()]);
}

async function deleteVivordoAccountData(uid) {
  const db = admin.firestore();
  await revokeConnectedProviders(uid);
  await deleteCircleRelationships(uid);
  await deleteUserChallenges(uid);
  await eventInvites.deleteUserEventInvites(uid);
  await deleteGlobalUserReferences(uid);
  await Promise.all([
    db.recursiveDelete(db.collection("challenge_memberships").doc(uid)),
    db.recursiveDelete(db.collection("challenge_medal_awards").doc(uid)),
    db.recursiveDelete(db.collection("baas_state").doc(uid)),
    db.recursiveDelete(db.collection("baas_weights").doc(uid)),
    db.recursiveDelete(db.collection("circle_blocks").doc(uid)),
    db.collection("founders").doc(uid).delete(),
    db.collection("ai_usage").doc(uid).delete(),
    db.collection("ai_usage").doc(`${uid}_planning`).delete(),
    db.collection("ai_usage").doc(`${uid}_tasks`).delete(),
    ...Object.keys(rateLimit.LIMITS).map((kind) =>
      db.collection("rate_limits").doc(`${uid}_${kind}`).delete()),
    db.collection("subscriptions").doc(uid).delete(),
    db.collection("google_calendar_credentials").doc(uid).delete(),
  ]);
  await admin.storage().bucket().deleteFiles({
    prefix: `circle_profiles/${uid}/`,
  });
  await db.recursiveDelete(db.collection("users").doc(uid));
}

exports.deleteVivordoAccount = onCall(
    {
      secrets: [..._WHOOP_SECRETS, ..._GOOGLE_HEALTH_SECRETS],
      timeoutSeconds: 540,
      memory: "512MiB",
    },
    async (request) => {
      const uid = requireAuth(request);
      if (request.data?.confirmation !== "DELETE") {
        throw new HttpsError(
            "invalid-argument",
            "Type DELETE to confirm permanent account deletion.",
        );
      }
      if (!hasRecentAuthentication(request.auth)) {
        throw new HttpsError(
            "failed-precondition",
            "Sign in again before deleting your account.",
        );
      }

      const db = admin.firestore();
      const deletionId = crypto.createHash("sha256").update(uid).digest("hex");
      const deletionJob = db.collection("account_deletion_jobs")
          .doc(deletionId);
      await deletionJob.set({
        status: "deleting",
        startedAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      }, {merge: true});

      await admin.auth().updateUser(uid, {disabled: true});
      try {
        await deleteVivordoAccountData(uid);
        await admin.auth().deleteUser(uid);
        await deletionJob.set({
          status: "complete",
          completedAt: FieldValue.serverTimestamp(),
          updatedAt: FieldValue.serverTimestamp(),
          error: FieldValue.delete(),
        }, {merge: true});
        return {deleted: true};
      } catch (error) {
        console.error("[Account deletion] failed", {uid, error});
        try {
          await admin.auth().updateUser(uid, {disabled: false});
        } catch (restoreError) {
          if (restoreError?.code !== "auth/user-not-found") {
            console.error("[Account deletion] could not restore user", {
              uid,
              restoreError,
            });
          }
        }
        await deletionJob.set({
          status: "failed",
          failedAt: FieldValue.serverTimestamp(),
          updatedAt: FieldValue.serverTimestamp(),
          error: "cleanup_failed",
        }, {merge: true});
        throw new HttpsError(
            "internal",
            "Your account could not be deleted. Please try again.",
        );
      }
    },
);

exports.disconnectFitbit = onCall(
    {secrets: _GOOGLE_HEALTH_SECRETS},
    async (request) => {
      const uid = requireAuth(request);
      const reference =
          admin.firestore().collection("google_health_credentials").doc(uid);
      await revokeGoogleHealthAccess(uid).catch((error) => {
        console.warn("[Google Health] revoke request failed", error);
      });
      await reference.delete();
      await admin.firestore().collection("users").doc(uid).set({
        fitbitConnected: false,
        fitbitDisconnectedAt: FieldValue.serverTimestamp(),
      }, {merge: true});
      return {connected: false};
    },
);
/* eslint-enable require-jsdoc */

// Gmail app password for contact.vivordo@gmail.com (Google Account →
// Security → App passwords), which sends report alerts to itself.
const reportMailPassword = defineSecret("REPORT_MAIL_APP_PASSWORD");

/** Emails each new Circle abuse report to the support inbox. */
exports.reportAlert = onDocumentCreated({
  document: "reports/{reportId}",
  secrets: [reportMailPassword],
}, async (event) => {
  const report = event.data?.data();
  if (!report) return;
  // The report is stored either way; only the email is capped, so one
  // account can't flood the inbox (or use up Gmail's daily sending limit).
  if (typeof report.reporterUid !== "string" || !(await rateLimit.spend(
      admin.firestore(), report.reporterUid, "reports"))) {
    console.warn("[reportAlert] email skipped: daily limit",
        event.params.reportId);
    return;
  }
  const mail = nodemailer.createTransport({
    service: "gmail",
    auth: {user: REPORT_EMAIL, pass: reportMailPassword.value()},
  });
  await mail.sendMail({
    from: `Vivordo reports <${REPORT_EMAIL}>`,
    to: REPORT_EMAIL,
    ...reportEmail(event.params.reportId, report),
  });
});

// RevenueCat's secret API key (Project settings → API keys → Secret), and
// the Authorization header value set on the RevenueCat webhook.
const revenueCatApiKey = defineSecret("REVENUECAT_API_KEY");
const revenueCatWebhookAuth = defineSecret("REVENUECAT_WEBHOOK_AUTH");

/**
 * RevenueCat calls this on every purchase, renewal, cancellation, expiry and
 * transfer. The event only says who changed; each account's status is
 * fetched fresh from RevenueCat. A failure returns 500 so RevenueCat retries.
 */
exports.revenueCatWebhook = onRequest({
  secrets: [revenueCatApiKey, revenueCatWebhookAuth],
}, async (req, res) => {
  if (req.method !== "POST") {
    res.status(405).send("POST only");
    return;
  }
  const given = Buffer.from(req.get("Authorization") ?? "");
  const expected = Buffer.from(revenueCatWebhookAuth.value());
  if (given.length !== expected.length ||
      !crypto.timingSafeEqual(given, expected)) {
    res.status(401).send("Unauthorized");
    return;
  }
  const event = req.body?.event;
  try {
    for (const uid of webhookUserIds(event)) {
      await refreshFromRevenueCat(
          admin.firestore(), uid, revenueCatApiKey.value());
    }
    res.status(200).send("ok");
  } catch (error) {
    console.error("[revenueCatWebhook]", event?.type, error);
    res.status(500).send("Retry");
  }
});

/**
 * The app calls this right after a purchase or restore, so Premium unlocks
 * without waiting for the webhook, and before showing the paywall. A
 * verified email on the staff list (staff_access/list.emails, edited in the
 * console) without a subscription is granted one in RevenueCat, so staff go
 * straight in. Returns the stored status.
 */
exports.refreshSubscription = onCall({
  secrets: [revenueCatApiKey],
}, async (request) => {
  const uid = requireAuth(request);
  const db = admin.firestore();
  let status = await refreshFromRevenueCat(db, uid, revenueCatApiKey.value());
  if (!status.active) {
    const staff = await db.collection("staff_access").doc("list").get();
    if (isStaff(request.auth.token, staff.get("emails"))) {
      status = await grantStaffAccess(db, uid, revenueCatApiKey.value());
    }
  }
  return {
    active: status.active,
    period: status.period,
    expiresAt: status.expiresAt?.toISOString() ?? null,
    willRenew: status.willRenew,
  };
});
