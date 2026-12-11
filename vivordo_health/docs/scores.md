# Daily scores: Capacity, Demand, Effort (design, v1)

Status: implemented (each section says when and where). All numbers are
starting values to tune against real histories. These are wellness
estimates, not medical scores.

Lineup: **Capacity** (the energy you have today), **Demand** (what's still
ahead) and **Effort** (what the day took), plus **Physical Health**
(long-term, §7), which replaces Wellness. Sleep has no separate daily
score: it is Capacity's main ingredient. Heart was retired on 2026-10-03
(its HRV and resting HR were already in Capacity).

**Stress is being retired** (decided 2026-12-03): it repeated Capacity's
sleep, HRV and resting heart rate, burnout no longer reads it, and it is
the only score on an outside service. Capacity becomes Home's hero (§4,
"Live during the day"). Rollout: hide it first (Home, Siri, Watch,
widgets, AI prompts, paywall and onboarding copy), stop calling the
service and keep the stored history; delete the code a release or two
later. Until then, the Stress mentions below describe what is still in
the app. One leftover to remove: the old on-device Capacity
(`calculateDailyCapacity`, used by My Day only when there's no server
Capacity) still gives Stress 35%.

## 1. Item points (shared by Demand and Effort)

Demand and Effort price every item the same way, so they always agree.
Items are calendar events and timed priorities, priced by the existing
hourly calculator (`docs/calendar_load.md`, classifier v3 + hourly v1):

- Base demand per minute from the category: routine 15, social 20,
  collaboration 40, focused work 55, high-consequence 75; rest (breaks)
  takes no part at all, not even as a back-to-back. Priorities use
  the effort they were given, as Home does today: light 20, moderate 45,
  demanding 75 (unset = moderate).
- **Unknown events** (titles the local rules can't classify) are sent to
  Claude Haiku 5.5 (low effort, structured JSON) through the
  `classifyPlanItems` function, which answers with one of the same five
  categories or "can't tell". It sends the title, duration and attendee
  count only, never notes, at most 20 events per call, with its own daily
  budget of 50 calls per account. Answers (including "can't tell") are
  cached on the device per title, and AI answers carry confidence 0.6.
  It needs the user's AI consent (version 2, which added this use).
  Whatever is still unknown
  ("Busy", "Hold", private events, offline) counts as 30 and lowers the
  day's confidence. Nothing is treated as free time.
- **Your own type** (2026-10-15): an event's details ("Event type")
  show its type in plain words (High stakes, Focused work, Meeting or
  class, Social, Errands and routine, Break; "Not sure" for unknown) and
  where it came from (set by you, Vivordo's guess, Vivordo AI) with its
  load in My Day's words ("Heavy load on your day"). Picking one
  applies to every event with that title (case, spacing and notes
  ignored) and beats the rules and Claude, which is never asked about that
  title again. Saved on the account as `users/{uid}.eventTypes` (hashed
  title → category, no titles), so it follows the person to a new phone.
  Home, My Day and today's day record re-sort straight away; finished days
  keep their Effort. "Use Vivordo's guess" removes it.
  Events marked Free in the calendar don't count (reminders, holds,
  events only followed), except once a type is picked for their title:
  then they count like any other (2026-10-15; class timetables imported
  as Free). Their row says "Marked Free in your calendar, so it isn't
  counted. Choose a type to count it." until then.
- Pressure: +10 while events overlap (overlapping demand is not summed),
  and a continuous-run ramp: nothing for the first 60 min, rising to +5
  at 120 min. **Gaps under 15 min don't reset the run**, so a chain of
  back-to-backs builds up like one long block; a gap of 15 min or more
  does.
- **Back-to-back events** (next event starts < 15 min after one ends): a
  flat **+0.5 points each**, whatever the event's length: +10 on the
  rating for its first 30 minutes, or packed into a shorter event (+20
  for 15 min, +30 for 10 min). Today's calculator adds +10 for the whole
  event; that changes. All events count, not only meetings. No
  time-of-day weighting: the cost is the missing buffer, after-hours time
  already has its own multiplier, and a fixed 9–5 doesn't fit shift
  workers or students. Harder transitions (straight out of a
  presentation) are left to per-event costs learned from each person's
  stress reactions.
- **After hours** (after the time the person usually wraps up their main
  work or classes; 5 PM if unanswered or "It varies"): the item's points
  × 1.25. The time comes from an onboarding question, "When do you
  usually wrap up your main work or classes for the day?", is editable in
  Settings, and existing users are asked once on My Day. There's no
  separate weekend rule. This is a separate signal from back-to-backs.

**Untimed priorities** have no slot, so they get flat points by effort:
light 2, moderate 4, demanding 6.

**Blank priority estimates** are filled in by Claude. When a priority is
saved without an effort or a duration, the same server function that
classifies unknown events estimates the missing ones from the title only
(never notes). It only fills blanks: a value the user entered is never
changed. Estimated fields are listed in `planning.estimated`, show with
"≈" in the priority editor, and become the user's own value when
changed there. It runs after saving, in the background, and only with AI
consent; without it, the defaults apply (moderate, no duration).
Recurring priorities' templates aren't estimated (each occurrence is,
when edited). Later, the person's own past durations for
similar titles replace Claude's guess.

**Points scale:** the hourly calendar load (0–100 per hour) summed over
the day, ÷ 10. One fully booked hour of collaboration (40) = 4 points, and
an 8-hour workday of mostly collaboration and focused work ≈ 40–50. 100
means an extremely heavy day. The scale is fixed rather than personal: a
person who is always overloaded should see big numbers. Personal context
comes from Capacity and from burnout's own baselines.

## 2. Demand: what's still ahead

`Demand = points of items not yet finished`:
- the remaining minutes of events in progress and of later events;
- timed priorities not yet done;
- open untimed priorities;
- workouts **planned in the calendar** (moderate intensity unless the
  title says otherwise: 0.2 points per minute).

Demand updates live and reaches ~0 once the last item is behind you. In
the evening (past the end-of-day time, with nothing timed left) the card
shows tomorrow's expected Demand; open untimed priorities carry over, so
they count there rather than holding off the evening view. A workout
logged during the day doesn't change Demand: it already happened, so it
is Effort.

**Implemented** on the phone in `buildDayEffort`
(`lib/src/utils/day_effort.dart`), the same calculation as Home's Effort
bars, so "still ahead" on Home and Demand on My Day always agree. My
Day's brief shows it in place of the old schedule score
(`analyzeBriefPlan`, removed). It isn't stored on the server yet; store
it when burnout or trends need it.

**Morning comparison** (expected Demand at wake vs Capacity, `demandFit`
in `lib/src/utils/day_effort.dart`; 2026-10-12):
- Demand above Capacity: "More than you've got: protect a break", with
  "Ways to lighten today" (the weekly review's heavy-day line too).
- Within 25 below: "A full day".
- Further below: "Room to spare".
Words mode's Light / Full / Heavy and the evening's "Tomorrow looks heavy"
use the same bands. (The old ±15 margin above Capacity left even a packed
9 AM–8 PM day short: Demand runs lower than Capacity's 0–100.)

**Ways to lighten today** (`lib/src/utils/day_fixes.dart`,
`lib/widgets/day_fixes_card.dart`): under a "More than you've got" brief,
up to 3 one-tap fixes, each priced by re-running Demand with the change
made (a real "−6", not a guess). Shown only when a fix exists; the X hides
the card until tomorrow (`users/{uid}/day_fixes/{day}.hidden`).
- **Move a priority:** the open one-off priority of your own that saves the
  most (recurring and calendar-linked ones stay put). A sheet shows the next
  5 days' expected Demand with the lightest picked; it keeps its time of day
  and `plannedDay` moves with it.
- **Buffer:** an event that starts within 15 min of another moves to 15 min
  after it, if it then fits before whatever comes next. Only Google events
  not linked to a priority, with no other guests unless you organised them
  (the sheet warns that guests will get the new time). A repeating event
  moves this occurrence only.
- **Better energy slot:** hard work in a low-energy window moves to the
  forecast's suggested time (§8). Also offered as "Move to …" on the clash
  note in My Day's timeline, even when the day isn't overloaded.
- Each fix confirms in a sheet (before and after, Demand change), applies
  through the calendar or priority service, and offers Undo for 5 seconds.

- **Break:** a 15-minute "Break" event in Google Calendar right after the
  longest back-to-back run of 90+ minutes still to come (or just before it
  if the run ends the day), unless a break is already there. Breaks are the
  rest category, so it saves nothing on paper ("Breather" on the card); it
  keeps recovery time from being booked. Undo deletes the event. Only with
  Google Calendar connected.

**Learning (phase 1)** (`rankByHistory`): each kind of fix shown, used or
undone is logged per day in `day_fixes/{day}.kinds.<kind>` (`shown`,
`used`, `undone`, and `item: {category, guests}` for later per-item
learning; never titles). From the last 4 weeks before today:
- a kind shown on 5+ days and never kept (an Undo counts as not kept) stops
  being offered; after 3 weeks unseen it gets one more try;
- the rest rank by (kept + 1) / (shown + 2) × (1 + Demand saved), so with
  no history the order is by Demand saved, and a kind someone uses can
  outrank a bigger saving they never take.
The ranking only uses earlier days, so the card doesn't change while it's
showing. The X (hidden) leaves everything on the card as shown, not used.

Not built yet: learning which items people move (phase 2, from the logged
`item`), learning which fixes help (phase 3), a morning notification and
the evening-before card.

## 3. Effort: what the day took

`Effort = mental points + physical points` (grows through the day). Both
parts are stored. Because the phone's day record can arrive late (the
nightly push may be dropped, and the next open may be the next
afternoon), the server keeps recalculating a day's Effort for 2 days
after it ends, then locks it. A day record is written only from a calendar read that
worked (`CalendarService` / `OutlookCalendarService.getScoringEvents`,
null on any failure, every Outlook page): a failed read writes nothing
and the next sync tries again, so a day is never recorded as empty.
Google counts as connected only with calendar access, not just a Google
sign-in.

**Mental:** points of what happened:
- the elapsed minutes of events (events you declined or that were
  cancelled don't count);
- timed priorities that were **completed**;
- untimed priorities completed today.

Priorities whose slot passed unfinished add no Effort. They are counted
as `unfinishedPriorities` for burnout.

**Heart rate during events** (2026-12-10): a finished event's rating ×
a factor from your heart rate during it against your usual around that
time of day (the event sheet's usual: readings an hour either side on the
14 earlier days, top tenth dropped, from 20 readings over 3 days).
- Up to **+50%** for readings well above usual (10+ bpm over its top) and
  **+25%** for readings just above it, by their share of the event's
  readings, once more than a fifth are above. 1.5 at most.
- **−20%** when it stayed clearly calmer than usual (the sheet's "calm").
- **As planned** when there are fewer than 4 readings, or they cover less
  than half of it (a band taken off partway), or there's no usual yet.
  A WHOOP's minute-by-minute readings and a watch's one every 10–12
  minutes both qualify when they span the event.
- **Never for exercise:** events whose title looks like a workout (the
  phone sends `exercise: true` in the day record, never the title) and
  events overlapping an in-app workout.
Rounded to a whole rating, at most 100; unknown events start from 30.
Stored per finished event as `effort.heartFactors` ({start, end, factor,
reason, above, readings, minutes, settled}); one is settled two hours
after the event ends and reused from then on, so heart rate history is
only read while an event still needs one. My Day and Home scale today's
finished events by the same factors (`withHeartFactors`), the breakdowns
say "+3 heart rate", and the event sheet says "Took 10" and why.
Implemented in `functions/heart_effort.js`. A factor appears at the next
Effort recalculation after the readings sync (day record, Health activity
or workout changes; heart-rate writes alone don't trigger it).

**Physical:** first source that has data (v1; heart-rate zones aren't
stored, so they're a later upgrade):
1. Exercise: in-app workouts' minutes × intensity by type (light 0.1 for
   walks, yoga and stretching; vigorous 0.35 for runs, HIIT, cycling,
   rowing, swimming and boxing; moderate 0.2 for strength, sports and
   everything else), plus Health exercise minutes outside in-app
   workouts (`exercise_time.healthSum`) × 0.2. A 45-min run ≈ 16 points.
2. No exercise: active calories above your 90-day median (from 7 days of
   history) ÷ 50 kcal (a heavy day on your feet still counts).

**Steps** (2026-12-04): steps above your usual by each hour, 2 points per
1,000 (about 10 minutes' walking, the rate of Health exercise minutes).
Your usual is the median of earlier days' running totals by each clock
hour (`steps.byHour`, last 90 days, from 7 days of hourly steps); it's
stored as `effort.usualStepsByHour` for the app. Once spent they stay
spent: the points are the highest the extra has been so far, so a big
morning walk still counts when the usual catches up in the evening. The
physical points are **the bigger of** steps and the source above, never
both, so a run's steps don't count on top of the run
(`physicalSource: "steps"` when steps win). Apple Health's hours only:
on days WHOOP counted more steps, the extra WHOOP steps don't count.
Steps don't feed the big-day load (`physicalLoad`), so a long walk is
never a big day. (Effort's formula version wasn't bumped for this: a
bump would leave Recovery out for a week while 7 new days built up.)

Physical points are capped at 25. In-app workouts and Health minutes
don't overlap (the app already subtracts one from the other), so nothing
is counted twice.

**Implemented** in `functions/effort.js` (`computeDailyEffort` on day
records, `computeEffortFromWorkout` on workouts, and the existing
`computeDailyCapacity` trigger when exercise minutes or active calories
change). `finishDailyEffort` recalculates every day about an hour after it
ends, so the final Effort counts the whole day even if the phone's
record wasn't rewritten after the last event. Its hourly loads match the
phone's calculator through shared cases in
`test/fixtures/calendar_load_cases.json`.

**Recovery from yesterday** (in Capacity) starts once there are 7 days of
Effort; until then it's left out.

**Shown on Home** as "Your Day" (replacing "Your Day's Load"),
never as a headline number. Hourly bars before now are Effort (solid,
workouts in their own colour) and after now are Demand (outlined). A
summary shows **So far** as a word only: "Heavier than usual", "About
usual" or "Lighter than usual" against your usual Effort by this time of
day, or "Still learning your usual" until there are 14 days of Effort.
With score numbers on (2026-10-15), So far is a number instead: Effort so
far on a bar (mental, then physical), a tick at your usual by now, and the
word under it; Still ahead moves below. Words view keeps the word only.
On screen, mental is called **Schedule** and physical **Activity**
("mental" read badly to users); the stored fields keep their names.
**Still ahead** shows the planned time and how heavy it is, switching to
**Tomorrow** after the last item. Implemented in `lib/src/utils/day_effort.dart`
and Home's card: "usual by this time of day" is the median of the last 28
days' `effort.byHour` at the current hour, and Home rates
events with the same Claude sorting as the day records. Tapping a bar and the "Open" row stay as
they are.
- **Like with like** (2026-10-12): a weekday is compared with weekdays
  and a weekend day with weekends once there are 8 of that kind in the
  28 days; until then all days, once there are 14.
- **Activity when it happened:** `byHour` places activity by the source
  `physicalLoad` used: in-app workouts at the hour they started, Health
  exercise minutes by `exercise_time.healthByHour` (written by the app's
  sync from the samples' hours; days synced before that use the
  `active_calories.byHour` curve), calories above the usual from the
  hour the day's total passes it, and steps in the hour they were taken.
  Anything without a time goes at the end.
  Today's "So far" adds the activity Health has recorded so far by the
  same rules (`physicalSoFar`, with the server's `effort.usualCalories`
  and `effort.usualStepsByHour`),
  so a big walk reads "Heavier than usual", like the big-day headline.
  `functions/scripts/backfill_effort_by_hour.js` re-places the last 28
  days' `byHour` once (locked totals untouched).

Priorities on the chart:
- **Untimed priorities** have no hour, so they don't get a bar. Their
  points count towards "So far", and a small tick marks the hour they
  were completed.
- **Timed priorities finished early** count as soon as they're ticked
  off and are drawn as done in their planned slot, so the chart keeps the
  plan's shape.
- Unticking a priority removes its points.

## 4. Capacity: the energy you have today

Calculated each morning, 0–100. Each ingredient becomes a 0–100 sub-score
against **your own** 90-day normal: a long memory, so a slow decline isn't
absorbed into "normal". Missing ingredients are left out and the rest are
re-weighted, except overnight body data (see below).

| Ingredient | Weight | Sub-score |
|---|---|---|
| Sleep | 45 | 100 × min(1, hours ÷ your need); below 5 h, × 0.7. −10 if bedtime or wake time is > 60 min off its 14-day median (once, not each) |
| Overnight body | 35 | Average of the available parts: HRV 70 + 100 × (HRV ÷ your 90-day HRV − 1); resting HR 70 − 6 × (bpm above your 90-day RHR) |
| Recovery | 20 | 100 − the larger of (yesterday's Effort − your usual Effort, if above) and a big day's cost (below), floored at 0. Higher = less to recover from |
| Morning check-in (optional) | +15 | Average of the parts answered: "How do you feel?" as a mood score (0–100, the same scale as mood check-ins) and "How did you sleep?" (Awful 0, Poor 25, Okay 50, Good 75, Great 100) |

`Capacity = Σ(weight × sub-score) ÷ Σ(weights of the ingredients present)`

Note the two meanings of "100": an Effort of 100 is an extremely heavy
day, but a Recovery-from-yesterday sub-score of 100 means yesterday was no
heavier than usual.

**A big day** (version 2, `strongestBigDay` in `functions/capacity.js`).
A day's load is measured two ways, each with its own usual, and the two are
never compared with each other:

- **Heart-rate load** (`functions/activity_load.js`), counted once there
  are 14 active days of it in the last 90: Banister's TRIMP over minutes at or
  above 40% of heart-rate reserve (ACSM's moderate), each minute weighted
  by reserve × 0.64e^(1.92 × reserve) (men; women 0.86e^(1.67 × reserve);
  the average when sex isn't given). Reserve uses the day's resting heart
  rate and a maximum of 208 − 0.7 × age (190 without an age), raised to
  the highest reading seen. Apple Health and Bluetooth wearables, a
  wearable winning a shared minute, scans left out; a sparse reading
  stands for up to 5 minutes. A day needs 60 readings to count as
  measured. Calculated when the day's heart rate syncs (the metrics
  trigger already has it) and saved small as `scores_daily/{day}
  .activityLoad` ({trimp, minutes, readings, peakHr, restingHr, maxHr}),
  so Capacity never reads the heart-rate arrays. Roughly: an hour at 150
  bpm for a 30-year-old is about 115; harder short sessions outweigh long
  easy ones.
- **Minutes:** Effort's physical points without the 25-point cap
  (`physicalLoad` in `functions/effort.js`: in-app workouts × intensity
  plus Health exercise minutes × 0.2, or active calories above the usual ÷
  50), read straight from workouts and metrics.

Each recent day uses heart-rate load if it was measured (and the person has
a heart-rate usual), otherwise minutes against the minutes usual, so a day
with the watch left off still counts. Each usual is the median load on
active days in the last 90. Days measured only by calories above the
usual (no heart rate, exercise minutes or workouts: a long walk on a phone)
never count as a big day; they still count towards training load. A big day is
at least 2× your usual and at least a minimum (40 TRIMP or 12 points, about
an hour of moderate exercise); the usual counts as at least half the
minimum, so an hour reads as 2× for someone who rarely exercises. It costs
Recovery 40 at 2×, 70 at 3× and 90 from 4× (straight lines between), about
7, 12 and 15 Capacity points, fading over the next 3 days (full, then half,
then a quarter); the strongest of the three counts. Halved when this
morning's overnight body sub-score is at your normal (65 or more). Saved as
`capacity.bigDay` ({day, ratio, penalty, halved, kind}) and
`capacity.activityUsual` ({heart, minutes}, each {usual, base, threshold}
or null: a day is big from `threshold`, its ratio is load ÷ `base`). The
app's evening note uses heart rate once today's is measured, minutes
otherwise.
A changed Effort or heart-rate load recalculates the next 3 days' Capacity.
One big day never feeds the training-load warning (a pattern, not a peak).

**Training load** (`functions/training_load.js`, version 1): this week's
activity against the person's usual week, calculated with Capacity each
morning (even when Capacity itself can't be) and saved as
`scores_daily/{day}.trainingLoad`.

- Each day is relative to its own measure's usual, as for a big day:
  heart-rate load ÷ its base when measured, minutes ÷ the minutes base
  otherwise, so 1.0 is an ordinary active day; a rest day is 0.
- **This week** is the sum of the last 7 complete days; **the usual week**
  is the average week before it, so this week never raises its own bar:
  the week before (days 8–14) as soon as that's on record, then the 2
  weeks before, up to the 4 weeks before (days 8–35), whichever is the
  most weeks with 3 in 4 days on record (2026-10-15; it was 4 weeks only).
  Saved as `usualWeeks`. The ratio is this week ÷ the usual week. A **hard
  day** is 1.5× or more.
- **Learning** until the week before is covered and the usual week is at
  least 1 (an ordinary active day a week): about 2 weeks from the first
  day of activity, or none with the Health import. Saved with `daysToGo`
  (null when it isn't a matter of time); Fitness shows "Learning your usual
  week · About N days to go".
- **The Strained push** needs at least 2 weeks' usual: one light week makes
  any week look big.
- **States:** Lighter under 0.8; Steady 0.8–1.3; Building 1.3 or more;
  **High** 1.5 or more with at least 3 hard days; **Strained** is High
  while the body agrees: HRV more than 5% under its 90-day median or
  resting heart rate at least 3 bpm over it, on 2 of the last 3 mornings.
  High and Strained hold until the ratio drops under 1.3.
- Saved: `{version, state, ratio, thisWeek, usualWeek, usualWeeks, hardDays, kind
  (heart, minutes or mixed), days: [{day, value, kind}] oldest first,
  body: {mornings, hrvLow, restingHigh, restingHrChange, agrees}}`, or
  `{version, state: "learning", coveredDays, daysToGo}`.
- **One push when Strained starts** (yesterday wasn't Strained, and none
  in the last 7 days; only for a day still under way): "You've trained a
  lot more than usual", naming the multiple and HRV or resting HR. Sent
  from `refreshCapacity`, recorded as `trainingLoad.lastNotified` (carried
  from yesterday's record) so recalculations never repeat it. Off with
  Settings → Training load (`preferences.trainingLoadNotificationsEnabled`,
  on unless false) or `preferences.notificationsEnabled`; opens My Day.
  Sent through `functions/push.js`, shared with the burnout warning.
- **Burnout** reads the daily ratio as a driver in the Effort group
  ("Training load about 60% above your usual"; suggestion "Take an easier
  week: swap one hard session for a walk").
- **App** (`lib/widgets/training_load_card.dart`, words from
  `lib/src/utils/training_load_view.dart`): a Training Load card on Fitness
  after This week in every state but Learning (the 7 days as bars, hard
  days in coral, the usual week's average day as a line); a coral card on
  My Day under the brief only at High or Strained, with "Plan an easier
  week" (Vivordo AI, screen `training_load`) and "Details" (the card and
  how it works in a sheet). Both read the latest of the last 3 days.
- Thresholds are estimates from sports-science norms (acute:chronic
  workload around 1.3–1.5) until there's real data.

**Resting HR as a bad reading.** A resting HR more than 12 bpm from its
90-day normal is left out (a partial day, a daytime value), unless it's
above the normal while HRV is at most 80% of its normal: then the body
really is off and it counts (2026-11-30).

**Body under strain** (`capacity.bodyStrain`, 2026-11-30): HRV at most 70%
of its 90-day normal and resting HR at least 8 bpm over its normal on the
same night caps Capacity at 30, so a good night's sleep can't hide it
(a real night with HRV 34 against 92 and resting HR 83 against 49 scored
49 before). My Day's morning headline says "Your body's under strain. Go
easy today." The app says what was measured, never why: no illness or
medical wording. The formula version stays 2, since the cap only lowers
rare days.

Without a check-in the weights are exactly 45 / 35 / 20. With one, they
work out to about 39 / 30 / 17 / 13. Each sub-score is clamped to 0–100.

**Missing overnight body data counts as 70** (a normal night) instead of
being left out. Leaving it out inflated scores without a wearable: an
ordinary day scored 99 without one and 89 with one, because the body
sub-score sits at 70 on a normal night. With a neutral 70, the same day
scores the same either way. The day is still flagged as having no body
data (`hrv` and `restingHr` stay null), so trends and burnout know it was
assumed, not measured.

**Why there is no morning stress:** the stress score is already built from
sleep, HRV and resting heart rate, so including it counted last night
twice (and, without a wearable, it adds little beyond sleep and mood).
Stress stayed its own live number until it was dropped (2026-12-03, see the top). The check-in replaces it as the one
signal sensors can't measure. It is left out on days it isn't answered.

**The daily check-in** is a one-line row on Home under the stress card
("Daily check-in · 2 taps ›", `CheckInRow`) from 5 AM (local; not before
5 AM, when most people haven't slept yet) until both questions are answered
or it's put off with "Not today"; unanswered, it goes at midnight and comes
back at 5 AM. Tapping it opens the check-in sheet (below). "How do you
feel?" uses the mood labels (Awful 10, Down 30, Okay 50, Good 75, Great 95)
and is also saved as the day's mood check-in. "How did you sleep?" is asked
even when sleep was recorded, with the recorded duration shown beside it.
Answers are saved to `metrics_daily/{day}.morning_check_in` as
`{feel, sleep, dismissed}` (scores), which the Capacity trigger reads. Once
both are answered the row disappears; an answer given late in the day still
counts for that day's Capacity. An opt-in reminder (Settings → Morning
check-in reminder, `preferences.checkInMorningReminder`,
`lib/src/services/check_in_reminder.dart`) fires at 10 AM on days the
check-in is still open; the next 7 mornings are scheduled whenever Home
loads the calendar, and today's is dropped as soon as the check-in is
answered or dismissed.

**The check-in sheet** asks everything on one screen: sleep, "Anything from
last night?" tags, then feel (answers already given show as selected). Once
both questions are answered it waits 1.5 s (any tap restarts the wait, so a
last tag still lands), shows "You're set for today" and closes itself. The
recorded-sleep hint is live, so it appears if the sleep syncs while the
sheet is open. Opened from the row, "Not today" sets `dismissed` and hides
the row for the day; a swipe down just closes it.

**The check-in pop-up.** On the first Home open between 5 AM and noon,
while the check-in is still open, the sheet opens by itself. It shows once a
day (`morning_check_in.prompted`), only over Home itself (not over another
screen, sheet or dialog, and not when the app opened to the mood check-in),
so the 10 AM reminder, which opens Home, brings it up. "Not today" or a
swipe down closes it without hiding the row. After 3 dismissals in a row
(`preferences.checkInPopupDismissals`, reset when both get answered in it)
it stops popping up and the row stays as the way in.

**Night tags.** Alcohol, late caffeine, late meal, screens in bed, sick and
travel, on the check-in sheet and in Journal for any night. Saved in
`users/{uid}/daily_tags/{day}` (`tags`, sorted ids) under the date the
evening belongs to, outside metrics_daily so a tap doesn't resend the large
day documents to their listeners. Rating sleep with the tags in view saves
the current set, so an empty list means "nothing that night": the
comparisons (planned: next-day Capacity, sleep, resting HR and HRV on tagged
vs untagged nights, shown once a tag has 5 of each) need those days.

- **Your sleep need** is your 90-day median sleep, kept between 7 and 9 h.
  With fewer than 14 nights it is 8 h, and the record says
  `sleepNeedSettled: false`. The app never calls that placeholder "your
  need": it says how long you slept, leaves out sleep debt and nights on
  target, and the wind-down text says "8 h of sleep" (`latestSleepNeed`,
  `lib/src/utils/server_capacity.dart`, returns null for it). Records from
  before the flag count as settled.
- **Your usual Effort** is the 90-day median.
- **Without a wearable:** sleep from Health, recovery from yesterday, the
  morning check-in, and a morning camera heart scan (resting HR) if one was
  done.
- **Wake time and long sleep** (2026-10-12): a lie-in shifts the body clock
  like a late night (social jet lag), and sleep capped at the need would
  otherwise hide it, so Capacity checks wake time too (`wakeOffsetMin`,
  signed: later is positive). Sleep detail names a wake time 45+ min off
  usual and counts on-time mornings; the weekly review lists "Lie-ins" (90+
  min, 2 or more mornings); on Sunday evening My Day's evening card notes a
  weekend lie-in of 90+ min against weekday wakes (`weekendLieIn`). A run
  of long sleep (4 of the last 7 nights at need + 1.5 h, the 7 before no
  more than 30 min under the need, settled need only; `longSleepAverage`)
  is a Metrics insight with a "Tag sick" button, and Sleep detail's Week
  view says the same. One long night is never penalised: it's recovery.
- **Time in bed as sleep** (2026-10-12, iOS): a night with no asleep or
  stage data from any source uses Apple Health's "In bed" records, which
  the iPhone's Sleep schedule writes without a wearable, for its hours,
  bedtime and wake time (`summarizeSleepByWakeDay`, saved with
  `sleep.measure: 'inBed'`). Asleep data always wins. Everything that
  reads `sleep.avg` uses it: Metrics, Capacity, the sleep need, Physical
  Health and the energy forecast. Time in bed runs longer than sleep, so
  for those users the need and hours read a little high. Sleep detail says
  "Last night in bed" and explains there are no stages. Health Connect
  (Android) has no "In bed" type, so this is iOS only.
- **Not enough data:** with no sleep, no overnight body data and no
  check-in, Capacity is shown as unavailable. It is never guessed.
- **History import:** the first time Health is connected on an account,
  the app imports 90 days (heart-rate samples, 30) instead of 30, so the
  usuals exist on day one (`HealthService.syncWithHistory`). Old days lock
  on their first calculation, and the import writes one metric at a time
  across all days, so scoring as it went would lock most days before their
  sleep arrived (23 of 30 in an emulator test). While `historyImport.state`
  is `running` (and under an hour old), the metrics trigger leaves old days
  alone; then `rebuildHistory` scores every imported day oldest first
  (heart-rate load, Capacity, Physical Health), so each day's normal uses
  only the days before it. Days already scored keep their score
  (`functions/history_import.js`).
- **Calendar history:** the same import records the last 28 days of
  calendar day records (`DayRecordService.syncHistory`, only once a calendar
  is connected, since days without one would read as empty), rating past
  events 20 at a time so each gets the AI sort. A day's Effort normally
  rescores the next 3 days' Capacity; during an import the day-record
  trigger leaves old days alone too, and the rebuild scores every day's
  Effort (with that cascade off) before any Capacity, so Recovery has
  yesterday and a usual from the 8th day on. `historyImport.health` and
  `.calendar` are marked done separately, each once it's scored.
  The calendar part needs calendar access (signing in with Google alone
  doesn't grant it), runs only after onboarding or from its last step (so
  AI consent is set first), and records nothing when four weeks come back
  empty, since the calendar reads return nothing on any error.
- **Onboarding's last step** ("Getting to know you") runs the import with
  the calendar now connected, shows each part as it lands, then "Here's
  what we found": one pattern and the usuals (`historyFindings` in
  `lib/src/utils/history_findings.dart`). The pattern is the first strong
  one of: sleep against the next morning's HRV (5%+), then resting heart
  rate (2+ bpm; never against Capacity, which is mostly sleep already),
  the heaviest weekday (3 of each weekday, 25% and 8 points over the
  usual day), 5+ days after hours in the last 28, or resting heart rate
  2+ bpm off where the history started. None strong enough: just the
  usuals.
- **Without HRV**, My Day's Capacity explanation says so and names what was
  used instead: resting heart rate, the lowest heart rate while asleep, or
  (with no overnight heart data) a normal night (`capacityBodyNote` in
  `lib/src/utils/server_capacity.dart`). HRV is never estimated.
- **One reading never decides it:** a resting HR more than 12 bpm from your
  normal is treated as a bad reading and left out (`restingHrIgnored`), and
  with no sleep and no check-in, the body part needs both HRV and resting
  HR. Otherwise the day is unavailable. (A lone resting HR of 67 against a
  normal of 49 used to score 0.)
- **Check-in only** (no sleep or body data yet): Capacity is the check-in
  (plus recovery from yesterday, once built), without the assumed neutral
  body, and is labelled "Based on your check-in" until sleep syncs.
- **Provisional until last night's sleep syncs.** There's no time cutoff,
  because there's no way to know when someone woke up. Capacity
  recalculates whenever last night's sleep arrives, and locks at local
  midnight. If sleep never arrives, it stays provisional on the other
  ingredients.
- **Labels:** High ≥ 80, Moderate 50–79, Low < 50. These are raised from
  70 / 40, because an ordinary day scores about 85–90 with this formula and
  the old bands called nearly every day High.

Changes from the current Capacity:
- sleep is compared with your own need, not 8 h;
- HRV and resting HR are compared with your own normal, instead of heart
  rate vs a fixed 60 bpm. HRV uses one kind only (WHOOP or Fitbit overnight
  RMSSD, else Apple SDNN; `functions/hrv.js`), since the kinds can't be
  compared; `hrvKind` records which;
- resting HR follows the same one-kind rule: Health's or the wearable's
  resting heart rate, else the night's **sleeping heart rate** (the lowest
  tenth of Health heart-rate readings while asleep, at least 12 of them;
  written as `sleeping_heart_rate` by the app's sleep sync) for wearables
  that write heart rate but no resting heart rate. It runs a few bpm lower,
  so it has its own normal; `restingHrKind` records which, and burnout
  compares one kind only;
- recovery from yesterday's Effort carries over;
- morning stress is dropped (it double-counted sleep and the body);
- an optional morning check-in adds a self-reported signal;
- missing body data counts as a neutral 70, so scores with and without a
  wearable are comparable;
- the label bands are raised to 80 / 50;
- the score recalculates when sleep arrives and locks at midnight.

**Live during the day** (My Day, 2026-11-01): this morning's Capacity is
the day's budget, on the same points scale as Demand and Effort. My Day's
brief shows one ring, `capacityLeft` in `lib/src/utils/day_effort.dart`:
- left = this morning's Capacity − Effort so far (counted as Home's Your
  day counts it, below);
- booked = Demand still ahead; free by tonight = left − booked (below 0:
  "Short by N", amber);
- the headline, "Ways to lighten today" and words mode's Today's load
  compare Demand with what's left, not with the morning's number. At wake
  nothing is spent, so the morning comparison is unchanged.
The evening keeps the two rings (your usual Capacity beside tomorrow's
Demand). The stored Capacity, its history, the weekly review and burnout
keep the morning value. The ring opens "Capacity today": what's left, why
this morning's number (the breakdown above), planned Demand against the
Effort each day took, where today's went and what's booked.
**What lowers it during the day:** only Effort so far
(`buildDayEffort` + `physicalSoFar`, the same points as §1 and §3):
- **Events that have happened:** each clock hour's load (0–100) ÷ 10, so
  a fully loaded hour costs up to 10; × 1.25 for the share after your
  wrap-up time. It steps down per clock hour: a 2:00–2:30 meeting shows
  as spent at 3:00.
- **Priorities ticked off:** a timed one in its slot; an untimed one when
  ticked (light 2, moderate 4, demanding 6). Unticking gives them back.
- **Activity, the biggest of:** in-app workouts as they run (minutes ×
  intensity) plus Health exercise minutes × 0.2; else active calories
  above your usual ÷ 50; or steps above your usual by now, 2 per 1,000
  (§3). Capped at 25.

Finished events count what their heart rate says they took (§3), from
−20% to +50% of their planned points.

What doesn't lower it: heart rate outside events, HRV, stress or how you
feel during the day (the body counts once, in the morning number; a stress drain and
recharge from rest are left until they can be checked against the next
morning's Capacity), and anything still booked, which lowers "by tonight"
until it happens. Apart from unticking, it never goes up during the day.
The morning number itself can still change once, when last night's
sleep syncs.

**Home** (2026-12, with Stress retired; in progress): Capacity is the hero
card, the same "left" as My Day's ring, with this morning's value against
your usual, what shaped it, and last night's sleep, heart rate and steps
(`lib/widgets/home_capacity_card.dart`). Its arrow opens the day's line:
spent down to now, then a paler step at each hour still booked.

My Day also sends the rest of today's path (`capacityLeftPath`: what's left
at each point the plan reaches) to the Capacity widget, the Lock Screen
sizes, the Watch Today screen and complication, and Siri, which step
through it between app updates ("41 left · 18 by tonight"). Only timed
events step it down; untimed priorities count only in "by tonight", since
nothing says when (or, in the evening, whether) they happen. Before My Day
has sent today's path they show the morning value.

## 5. Daily record

One record per day in `users/{uid}/scores_daily/{day}` (server-written,
owner-readable). It is not stored in `metrics_daily`, where writing back
would re-trigger the function, nor in the summary documents, which are
replaced whole on every projection. Capacity is implemented in
`functions/capacity.js`: the `computeDailyCapacity` trigger recalculates
only when a day's sleep, HRV, resting heart rate or check-in changes, reads just
those fields for 90 days, and never rewrites a day once it is over in
every time zone (`final`). `scripts/backfill_capacity.js` fills past days.
Field names below are the planned shape; see `capacity.js` for the exact
Capacity record.

```
capacity: { score, final, version, provisional,
            sleepHours, sleepNeed, bedtimeOffsetMin, wakeOffsetMin,
            hrv, hrvKind, hrvNormal, restingHr, restingHrNormal,
            checkInFeel, checkInSleep, yesterdayEffort, usualEffort }
effort:   { total, mental, physical, physicalSource, final, version,
            busyMinutes, backToBack, afterHoursMinutes,
            prioritiesDone, unfinishedPriorities, unknownMinutes,
            byHour }   // running total at the end of each hour
demand:   { expectedAtWake, version }
```

- Missing values are null, never 0.
- Each score carries a formula version; trends and burnout only compare
  days from the same version.
- Capacity and Effort are calculated on the server.
- The phone writes the day's calendar facts (event intervals with
  category and demand, no titles), because calendar data only exists on
  the device.
- Live Demand is calculated in the app with the same formulas, kept in
  sync with the server by shared test cases.

## 6. Burnout

**Implemented** in `functions/burnout.js`; runs each night from
`finishDailyEffort`, about an hour after a day ends in the person's time
zone, right after that day's final Effort.

- **Three areas**, each compared with the person's own normal (the 8 weeks
  ending 2 weeks before the last 2): **Capacity** (lower is worse; a
  Capacity still waiting for sleep is left out), **Effort** (heavier is
  worse) and **Mood** (lower is worse).
- **Drivers** explain it but don't decide it: sleep, resting HR (unless
  ignored as a bad reading), HRV (one kind only), back-to-backs,
  after-hours minutes and training load (§4).
- An area is **strained** when its last 2 weeks are off by at least the
  minimum meaningful change (Capacity/Effort/Mood: 5 points) on at least
  65% of days, scored against the normal's spread.
- **Levels:** learning (no area has enough data), steady, **watch** (one
  area strained; no notification), **warning** (two areas strained for 7
  nights, or one area far off plus another strained). A warning holds until
  7 calm nights.
- **Early check** (from ~3 weeks until the full check has enough data at
  ~6 weeks): the last 7 days (at least 5 with data) against every day before
  them (at least 14), no gap. It can say steady or watch but never warning
  or notify, since a short normal is noisy and may include the strain
  itself; its strained nights don't count towards a warning. Saved with
  `early: true`; the app shows "Steady · early check" and words reasons as
  "for a week".
- **An area with less history** than the rest (Effort from the 28-day
  calendar import against 90 days of Health) is checked the early way inside
  the full check: it can raise a watch, with its reason worded "for a week",
  but never counts towards a warning until it has the full history.
- **One push** when a warning starts (not within 7 days of the last), naming
  the areas: "Lower energy and heavier days than usual." Off with Settings →
  Burnout check (`preferences.burnoutNotificationsEnabled`, on unless
  false) or `preferences.notificationsEnabled`; tapping opens My Day.
- Saved in `scores_daily/{day}.burnout` (`level`, `since`, `areas`,
  `drivers`, `learningDays`, `early`, `state`). Each day is evaluated once.
- **App:** under My Day's brief (`lib/widgets/burnout_card.dart`, words
  from `lib/src/utils/burnout_view.dart`): a one-line row while learning or
  steady ("Burnout check · Learning your normal" with no day count, or
  "Steady"), the full card at Watch or Warning; both
  open a detail sheet. During a warning the brief's headline softens.
- No backfills: history starts when each person is on this build.
- Known limits: a day without a day record (app not opened that day or the
  next) isn't evaluated; strain lasting ~10+ weeks becomes the new normal.

## 7. Physical Health

**Implemented** in `functions/physical_health.js`. It replaces Wellness on
Metrics (same card, same position) and its detail screen
(`lib/screens/physical_health_screen.dart`, words from
`lib/src/utils/physical_health_view.dart`).

- **What it measures:** long-term physical habits and fitness over the last
  28 days. It has nothing to do with My Day.
- **Ingredients** (each 0–100; version 2, 2026-10-12: the guideline scores
  80 and going beyond it reaches 100, so meeting the basics is Good and
  Excellent is for more; `scripts/backfill_physical_health.js` recomputes
  stored days):

  | Ingredient | Weight | Guideline (80) | Full marks (100) |
  |---|---|---|---|
  | Active minutes | 30% | 150 min a week (WHO) | 300 (WHO additional benefits) |
  | Daily movement | 15% | 8,000 steps a day | 10,000 |
  | Strength | 20% | 2 sessions a week, from in-app workouts | 3 |
  | Cardio fitness | 20% | VO₂ max vs the median for age and sex (60 at the median, 100 at 20% above) | |
  | Sleep habits | 15% | 7–9 h, plus a regular bedtime (100) | |

  Gaps and tips are the ingredients below their guideline.

- **Counting rules:**
  - Strength counts only for people who logged any in-app workout in the
    last 90 days, so non-loggers aren't marked down.
  - Sleep habits = 70% duration and 30% on-time share; on-time needs 5
    bedtimes.
  - Without tracked sleep, sleep falls back to the morning check-in's
    "How did you sleep?" (needs 7 answers).
- **VO₂ max**, in this order:
  1. The latest measured value in 90 days, from Apple Watch (HealthKit,
     read in the app through a native channel) or Fitbit (Google Health
     `daily-vo2-max`, unless flagged estimated).
  2. Otherwise an estimate: the Jackson non-exercise formula (age, sex,
     BMI, activity), averaged with Uth (resting HR) when known. Missing
     exercise data counts as inactive.
  - WHOOP's API has no VO₂ max, so WHOOP users get the estimate.
  - Needs age (and height/weight for the estimate). Sex "prefer not to
    say" averages the male and female norms.
  - Score = 60 at the median, ±40 per 20% above or below.
- **Labels:** excellent ≥90, good ≥70, fair ≥50, low <50.
- **Building:** it stays building until there are 14 days with data and
  at least 3 of the 5 ingredients. It never guesses.
- **Where it's saved:** `scores_daily/{day}.physical` (`score`, `label`,
  `parts`, `details`, `daysOfData`).
- **When it updates:**
  - `computeDailyCapacity` recalculates it when steps, exercise, sleep,
    check-in sleep, VO₂ max or weight change.
  - `computeEffortFromWorkout` recalculates it for the workout's day.
  - `computePhysicalFromProfile` recalculates it when height, weight, age
    or sex change on the profile, for the newest day with synced data.
- **Age and sex** come from onboarding (question 11) and the profile button
  on Fitness → Body. They are stored in `preferences.personalProfile`
  (`birthYear`, `sex`).
- No backfills: history starts when each person is on this build.

## 8. Energy forecast

**Phase 1 implemented** (the model only, not yet shown in the app) in
`lib/src/utils/energy_forecast.dart`. It's calculated on the phone, like
Demand, because clash detection will need the device calendar. It's a
forecast from sleep and body clock, not a measurement, and shows as windows
and words, never a score.

- **Model:** a two-process model plus sleep inertia, every 15 min from wake
  to your usual bedtime: body clock (a 24 h wave peaking 11 h after your
  sleep midpoint, plus a 12 h wave peaking 5.5 h after it) − sleep pressure
  (rising while awake, time constant 18.2 h, starting higher after a short
  night or with sleep debt), times the share grogginess leaves you,
  e^(−1.7 × grogginess), so it never pins the curve flat at zero
  (grogginess fades over ~70 min; heavier and
  longer after going to bed in sleep debt, ×(1 + 0.06 per hour, so a
  catch-up night included), or after waking before your usual wake for that
  kind of day, ×(1 + 0.15 per hour early, up to 3 h); at most ×2. A long
  night on its own adds nothing, since one extended night in a rested
  sleeper barely changes grogginess (Hilditch, Dement & Carskadon 2022).
  The sheet names the bigger cause once it adds 0.2 or more). The constants
  are product choices fitted to the textbook day of an 11 PM–7 AM sleeper;
  tune them later against "How's your energy?" answers.
- **Inputs:** the last 14 nights (sleep start and end), last night, and
  Capacity's sleep need: the latest in the window, not just today's (8 h
  if missing or unsettled; `needIsDefault` then hides sleep debt).
  - **Chronotype:** the median sleep midpoint, preferring weekend nights
    when there are at least 2. Until there are 5 nights it comes from your
    usual sleep schedule (below), else 3:30 AM.
  - **Today's body clock** (from 5 nights): the chronotype pulled 35% of
    the way towards the last 4 nights' midpoints (last night weighted 1,
    then ½, ¼, ⅛), so a weekend lie-in makes Monday run later than Friday
    (a 3 h later weekend wake moved the clock ~40 min in Taylor et al.
    2008). Bedtime, the estimated wake and the sheet's "body clock runs
    late" still use the chronotype.
  - **Sleep debt:** the last 14 nights, oldest first: a short night adds
    its shortfall against your need, a long night pays back half its extra
    (one recovery night only partly restores, Banks et al. 2010), never
    below 0 or above 10 h, and what's carried halves every 7 days, so last
    night counts about twice as much as a night a week ago. It only drives
    the model (morning sleep pressure, heavier grogginess): it's never
    shown as hours, since how lost sleep adds up isn't precise enough to
    count. People see short nights instead (under need by 45 min or more):
    with 3+ in the last 14 the sheet says how many, and how many this week,
    or that longer nights since have made up for most of it (debt under
    1 h). The Sleep screen's "Running short lately" and "Catching up"
    patterns use the same count (`lib/src/utils/sleep_patterns.dart`).
- **Windows:**
  - groggy: until grogginess fades;
  - peak: the high point in the first half of the waking day;
  - dip: the lowest turning point after the peak, at least 0.08 below it;
  - second wind: a later turning point at least 0.04 above the dip;
  - wind-down: the hour before bed-by.
- **Bed-by:** tomorrow's first event − 60 min − your sleep need, no later
  than your usual bedtime.
- **Wake target:** your usual wake (from the schedule, else bedtime + a
  usual night), or tomorrow's first event − 60 min if that's earlier.
  Bed-by advice counts back from it: "Bed by 11:30 PM for 7 h 30 before
  you wake at 7:00 AM" when the usual bedtime leaves less than your need.
- **Missing last night:** your usual pattern is used and the forecast is
  marked `estimated`. The wake time is the median wake of nights like
  today (work nights for a work day, weekend nights for a weekend, at
  least 2), so a Monday isn't estimated from weekend lie-ins; with fewer,
  your sleep midpoint plus half a usual night.
- **Usual sleep schedule** (`preferences.sleepSchedule`: `bed`, `wake`, and
  `weekendBed`/`weekendWake` for Friday and Saturday nights when they
  differ; minutes after midnight, `lib/src/utils/sleep_schedule.dart`).
  Asked in onboarding for everyone, after Health, and changed from the Sleep
  screen's menu. Both are prefilled from the last two weeks of tracked sleep
  when there are at least 3 nights (medians, rounded to 15 min; weekend
  times only when they differ by 30 min or more). Until 5 nights are
  tracked it sets the chronotype, a usual night's length (and so the
  morning's sleep pressure when last night is missing) and tonight's
  bedtime; it also lets the forecast show with no tracked sleep at all.
  Tracked nights always win: last night's real wake time replaces the
  scheduled one, and from 5 nights on the schedule is ignored. It's never
  counted as sleep (Capacity doesn't see it).
- **Night shifts:** everything is anchored to your actual sleep, not clock
  time. Known limit: a mix of day and night sleeps gives a meaningless
  median midpoint.

**Phase 2 implemented** (logic only, not yet shown) in
`lib/src/utils/energy_fit.dart`: `fitDayToEnergy` judges the day's items
still ahead (Your Day's events and timed priorities) against the forecast.

- **Hard work:** focused-work and high-consequence events, and priorities
  rated demanding.
- **Light work:** routine events and light priorities.
- **Judged at** 30 minutes in (or the middle, if shorter), so a meeting that
  starts just before the dip still counts as in it.
- **Clash:** hard work in the groggy, dip or wind-down window. At most 2 a
  day, hardest first.
- **Good fit:** hard work in the peak or second wind, or light work in the
  dip.
- **Movable:** timed priorities, and events with no other guests. Events
  with other people get the note only.
- **Suggested slot** (movable clashes only): the earliest free start where
  the whole item fits inside the peak or the second wind, whichever comes
  first (after your end-of-day time is fine). It must be on the same day,
  at least 15 min from now, end before wind-down, and not overlap another
  event or a slot already suggested for another clash. No fit, no
  suggestion. Declined, cancelled, all-day and free-time events don't block
  slots, and the item never blocks its own new slot.

**Phase 3 implemented** (what you see):
- **Data:** the screen projections now read `sleep.bedtime` and
  `sleep.wakeTime` (Home's history window, My Day's brief window), so no
  extra Firestore reads are needed (`lib/src/utils/sleep_nights.dart`).
  Sleep need comes from today's server Capacity (`capacity.sleepNeed`). The
  forecast shows once a night is recorded or a usual sleep schedule is
  saved.
- **Home, Your Day:**
  - the curve drawn over the bars, scaled to the day's own range so its
    shape shows;
  - the peak and dip shaded;
  - Peak / Dip / Second wind chips, which open the sheet;
  - the first clash as a sentence.
- **My Day timeline:**
  - a thin energy strip beside each upcoming row;
  - good fits get "in your peak ✓";
  - clashes get an amber note with the suggested time ("Lands in your
    afternoon dip. Try 6 PM, in your second wind"), never for repeating
    events.
  - Moves aren't applied yet; they'll share the confirm sheet with "Act on
    More than you've got".
- **"Your energy today" sheet** (`lib/widgets/energy_forecast_view.dart`):
  the curve, the chips, and plain-language reasons (sleep against need,
  grogginess, body clock, recent short nights, best focus time).
- **Evening card on My Day,** after your end-of-day time:
  - wind-down time;
  - bed-by (from tomorrow's first timed event);
  - sleep debt;
  - tomorrow's windows if you're in bed by then.
- **Rounding:** windows and bedtime round to the nearest quarter-hour.

**Phase 4 implemented** (the wind-down reminder,
`lib/src/services/wind_down_reminder.dart`):
- **Opt-in:** the evening card offers "Remind me at <wind-down>" once.
  "No thanks" hides the offer for good and says where to turn it on later.
  Also switchable in Settings → Notifications and the Sleep screen's menu.
  Stored as `preferences.windDownReminder` (missing = not asked yet).
- **Scheduling:** while on, the next 7 nights are scheduled as local
  notifications at each night's wind-down start (bed-by − 60 min), skipping
  any already past. They're rescheduled whenever Home or My Day loads the
  calendar, and tonight's uses tomorrow's first timed event. Later nights
  use the usual bedtime until a reschedule. Nothing is scheduled without
  tracked sleep or a usual schedule, or while notifications are denied.
- **Text:** "Time to wind down. Bed by 11:15 PM for 8 h before you wake
  at 7:15 AM. Tomorrow's peak is 9:15–11:30 AM." The hours are your need,
  or less if the wake target comes sooner. Tapping opens My Day.

**Phase 5 implemented** (Vivordo AI context): Home and My Day keep the
forecast they last showed in `latestEnergy` (`energyContext`), and each chat
message sends it as ENERGY when it's from today:
- today's wake (or usual wake, marked estimated), groggy end, windows and
  bed-by (Home now also uses tomorrow's first event, like My Day);
- last night against need, and recent short nights (never hours owed);
- each clash still ahead, whether it can move and where;
- after the end-of-day time, tomorrow's windows if in bed by bed-by.

`functions/assistant.js` accepts the `energy` key and has one rule: it's a
forecast, suggest the peak or second wind for demanding work, propose moves
for the user to confirm, and never invent windows without it. The server
ignores unknown keys, so app and functions can ship in either order.

**Personal factors** (built 2026-10-10, `lib/src/utils/energy_factors.dart`):
last night's tags and yesterday's training add to the sleep pressure you
wake with, so today's curve runs lower, most of all early on. Each tag has
a default (alcohol 0.08, late caffeine 0.05, late meal 0.03, screens in bed
0.03, sick 0.15, travel 0.05; 0.06 is about an hour of lost sleep). Once a
tag has 3 tagged and 5 untagged nights in the last four weeks, your own
mornings replace the default: the median next-morning Capacity drop × 0.008
(up to 0.15), or nothing when it's under 3 points. A hard training day
yesterday (training load's day value ≥ 1.5) adds 0.05. The sheet lists each
under the sleep line; tags are not sent to Vivordo AI. Hours slept use the
tracker's asleep total (`sleep.avg`); bedtime and wake time are for timing
only. Home's Your Day shows last night above the curve: time asleep against
your need, and the night's tags.

## 9. Weekly review

**Implemented** in `lib/src/utils/weekly_review.dart` (rules) and
`lib/src/services/weekly_review_service.dart` (loading and saving). Each
Sunday, after the morning check-in is answered or dismissed, My Day shows a
card for the week just ended (from noon without a check-in) (Sunday to Saturday; the Sunday it's read on
isn't in it). It's built on the phone from small documents only:
`scores_daily` (the week and the 28 days before), `event_reactions`,
`daily_tags`, `day_fixes`, the week's workout count, today's open
priorities and, on the Sunday, next Monday to Friday's Demand from the
calendar. There's no review with Capacity on fewer than 4 of the 7 days.

- **Usual:** the median Capacity of the 28 days before, of the same
  Capacity version (the week's own median with fewer than 7). A heavy day is
  Effort over that usual + 15, as in the brief.
- **Headline, in order:** a sick night and 2+ low days → "A tough week
  while you were unwell"; training load High or Strained, or the burnout
  check at Watch or Warning → "A week that asked a lot"; 3+ heavy days → "A
  heavy week you handled well", or "… that wore on you" when the last 3
  days' Capacity averaged 5+ under the first 3, or the week 5+ under usual;
  5 of 7 nights on target → "A good week for sleep"; no heavy days and
  Capacity within 5 of usual → "A lighter, steadier week"; else "A mixed
  week".
- **What drained you (up to 3):** sick and travel nights; the heaviest day;
  a big day; a meeting series whose heart rate rose 7+ bpm over its usual;
  late nights before low days; after-hours time 1.5× the usual week and an
  hour more; training load High or Strained; a priority open 3+ days ("open
  since …").
- **What helped (up to 3):** nights on target with Capacity 5+ higher the
  next morning; 2+ day fixes used; meetings or focus blocks 3+ bpm calmer
  than usual; a steady training week.
- **Body signals only as a reason.** A low day is Capacity 8+ under usual;
  the body is named only when its part made the largest weighted drop. An
  off day is resting heart rate 5+ bpm over normal or HRV at 85% of normal
  or under (`bodyOffDay`, shared with meeting patterns): that day's meetings
  aren't counted against them, and the review says so.
- **Next week:** each weekday is Light (Demand 15+ under usual), About usual
  or More than your usual (15+ over), with one suggestion by rule (a slot for
  a slipping priority on the lightest day, then moving a priority off two
  busy days in a row, then protecting the evening before the heaviest).
- **Saved** once at `users/{uid}/weekly_reviews/{the week's Sunday}` (v1),
  with no event titles: meetings are stored by series key and named from
  the calendar when shown. "Anything else going on this week?" (Busy at
  home / Not feeling well / Travel / Big deadline / a note of 80 characters
  or fewer) is saved on it, sent to Vivordo AI with "Plan next week", and
  mentioned in next week's review.
- **Where:** My Day on Sundays until hidden for the day; Journal lists each
  review on its Sunday, with a dot on the mood calendar, and search finds
  it. A reminder (`preferences.weeklyReviewReminder`, on unless switched
  off) fires Sundays at 11 AM.

## 10. Words mode

**Implemented** (2026-10-11): `preferences.showScoreNumbers` (on unless
switched off), set in onboarding ("How do you want to see your scores?") or
Settings → Preferences → Show score numbers, and shared by
`ThemeController`. With it off, scores show as a sentence and a state chip
(3-4 states), never as a number, ring or fill:
- **Home** (until Stress is retired, see the top): stress becomes a sentence around the person's usual (the
  stress service's `anchor`, else 50), with the bands set for a usual of 50
  and moved with it: under 30 "Calm", 30–44 "Calmer than usual", 45–59
  "Steady", 60–79 "Quite tense", 80+ "Very tense"; with its level (Low /
  Moderate / Elevated / High, absolute) and "Higher than usual", "About
  usual" or "Lower than usual" (5 points either way); Mood shows its
  check-in word.

**One "usual" per measure** (2026-10-12):
- **Stress:** the `anchor` everywhere. Home and Stress detail say "4 above
  usual" (words: "Higher than usual"); the detail chart's band is the
  "Typical range, last 4 weeks", not a second usual.
- **Sleep:** hours are always compared with the sleep need (Capacity's,
  none while it's the placeholder), on every screen including Sleep
  detail; "usual" is only used for bedtime. Sleep detail's card bar and
  chart line are the need too ("Your need 7 h 12 m · 31 m over"), not a
  fixed 8 h goal; under 14 nights the bar shows "Learning your sleep need
  · 6 of 14 nights".
- **My Day:** the brief's Capacity and Demand rings become Energy (8 points
  either side of the usual Capacity, or its own bands without one) and
  Today's / Tomorrow's load (Light, Full or Heavy: Demand ±15 of the
  Capacity it's set beside).
- **Stress detail:** the dial, today's axis and points, and the trend's
  numbers become words and a week of coloured days; Vivordo AI still gets
  the score.
- **Metrics:** the Capacity and Effort insights drop their numbers.
Measurements (sleep, sleep debt, heart rate, steps), Your Day's bars and
energy line, Fitness, the Metrics charts, widgets, Siri, notifications and
Vivordo AI are unchanged.

## Open questions

None. Decided (2026-10-01):
- Ticking off any priority, timed or untimed, adds Effort.
- Late sleep updates Capacity, with no time cutoff.
- Unknown events are classified by Claude Haiku 5.5 at low effort (switched
  from Opus 5.5 on 2026-10-11: on 100 test events and priorities it agreed
  with Opus on 98, Sonnet 5.5 on 95, at about 1/30th of Opus's cost).
  Recheck on real titles once there are thousands of users.
- The privacy policy needs a line about event titles being processed by
  an AI provider.
- After hours = after the user's own wrap-up time (default 5 PM).
