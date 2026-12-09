import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/cupertino.dart'
    show CupertinoActivityIndicator, CupertinoButton, CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:vivordo_health/theme/vivordo_theme.dart';

import '../src/services/ai_consent.dart';
import '../src/services/assistant_actions.dart';
import '../src/services/claude_service.dart';
import '../src/services/daily_priority_service.dart';
import '../src/services/insight_service.dart';
import '../src/services/workout_ai_advice.dart';
import '../src/utils/day_effort.dart';
import '../src/utils/panda_priority_context.dart';
import '../src/utils/workout_opening.dart';
import '../widgets/apple_ui.dart';
import '../widgets/assistant_blocks.dart';
import '../widgets/contextual_insight_bar.dart';
import '../widgets/crisis_support_card.dart';
import '../widgets/energy_forecast_view.dart' show latestEnergy;
import '../widgets/privacy_support_links.dart';
import '../widgets/vivordo_robot.dart';
import 'assistant_memory_screen.dart';

const _brand = VivordoTheme.brand;

/// Something shown in the thread that isn't a saved message: the card the
/// chat was opened with, a check-in card, or a message that failed to send.
class _LocalItem {
  _LocalItem(this.kind, {this.text, this.note, this.askedFrom, int? t})
    : t = t ?? DateTime.now().millisecondsSinceEpoch;
  final String kind; // opening | checkin | unsent
  final int t;
  String? text;

  /// Unsent: why (an error, or "Stopped"); [askedFrom] goes with a retry.
  final String? note;
  final String? askedFrom;
}

/// One row of the thread, server message or local item, in time order.
typedef _Row = ({
  int t,
  DocumentSnapshot<Map<String, dynamic>>? doc,
  _LocalItem? local,
});

/// Vivordo AI: one continuous conversation, saved on the server
/// (users/{uid}/messages, written by the `assistant` function). Replies are
/// drawn from their blocks: text, charts, proposed changes and data sources.
class AssistantScreen extends StatefulWidget {
  const AssistantScreen({
    super.key,
    this.onClose,
    this.contextPrompt,
    this.onOpenScreen,
    this.sheet,
    this.onExpand,
    this.robotKey,
    this.robotHidden,
  });

  final VoidCallback? onClose;
  final ValueNotifier<ScreenInsight?>? contextPrompt;

  /// Opens one of the app's screens (a source chip's `screen`).
  final void Function(String screen)? onOpenScreen;

  /// True while shown as a sheet over the screen it was asked from: only
  /// this exchange shows, with a handle to expand to the full thread.
  final ValueListenable<bool>? sheet;
  final VoidCallback? onExpand;

  /// Marks the header robot, and hides it while a copy flies there from
  /// the robot button as the chat opens.
  final GlobalKey? robotKey;
  final ValueListenable<bool>? robotHidden;

  @override
  State<AssistantScreen> createState() => _AssistantScreenState();
}

class _AssistantScreenState extends State<AssistantScreen> {
  final _svc = ClaudeService();
  final _input = TextEditingController();
  // The mic in the input bar: Apple's speech recognition, on the phone only,
  // typing what's said into the message box to check before sending.
  final _speech = SpeechToText();
  bool _listening = false;
  int _dictation = 0; // bumped to drop results from a finished session
  final _scroll = ScrollController();
  String _uid = '';
  String _name = 'there';

  bool _needsConsent = false;
  bool _ready = false;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _sub;
  List<DocumentSnapshot<Map<String, dynamic>>> _messages = const [];
  final _local = <_LocalItem>[];

  bool _sending = false;
  String? _pendingText;

  /// The turn being answered, so Stop can cancel it on the server.
  ({String id, String text, String? askedFrom})? _turn;
  Set<String> _idsBeforeSend = const {};

  // Context only the app has, sent with each message.
  PandaSessionData? _session;
  String? _schedule;
  String? _calendars;
  String? _priorities;
  DateTime? _prioritiesAt;
  ScreenInsight? _screen;
  WorkoutOpening? _workoutOpening;
  // Messages already in the thread when the chat was opened from a screen;
  // the sheet hides them. Opened before the thread loaded, the sheet hides
  // every message until the server's copy arrives (a cached first snapshot
  // can miss older messages) or the user sends.
  Set<String> _idsBeforeOpening = const {};
  bool _openedBeforeLoad = false;

  // The check-in card about a recent high-stress day.
  List<PandaQuestion> _questions = const [];
  int _question = 0;
  final _answers = <String, String>{};

  /// Typing the check-in answer after tapping "Something else".
  bool _typingAnswer = false;
  final _typedAnswer = TextEditingController();
  bool _spikeMarked = false;

  final _runningActions = <String>{};

  @override
  void initState() {
    super.initState();
    final user = FirebaseAuth.instance.currentUser;
    _uid = user?.uid ?? '';
    _name =
        user?.displayName?.split(' ').first ??
        user?.email?.split('@').first ??
        'there';
    widget.contextPrompt?.addListener(_receiveContext);
    widget.sheet?.addListener(_rebuild);
    _receiveContext();
    unawaited(_start());
  }

  @override
  void dispose() {
    widget.contextPrompt?.removeListener(_receiveContext);
    widget.sheet?.removeListener(_rebuild);
    _workoutOpening?.invalidate();
    _sub?.cancel();
    _speech.cancel();
    _input.dispose();
    _typedAnswer.dispose();
    _scroll.dispose();
    super.dispose();
  }

  bool get _asSheet => widget.sheet?.value ?? false;

  void _rebuild() {
    if (mounted) setState(() {});
  }

  Future<void> _start() async {
    if (_uid.isEmpty) return;
    if (!await AiConsent.granted(_uid)) {
      if (mounted) setState(() => _needsConsent = true);
      return;
    }
    _sub = FirebaseFirestore.instance
        .collection('users')
        .doc(_uid)
        .collection('messages')
        .orderBy('t', descending: true)
        .limit(80)
        .snapshots()
        .listen((snapshot) {
          if (!mounted) return;
          setState(() {
            _messages = snapshot.docs.reversed.toList();
            if (_openedBeforeLoad && !snapshot.metadata.isFromCache) {
              _openedBeforeLoad = false;
              _idsBeforeOpening = {for (final m in _messages) m.id};
            }
            _ready = true;
            final sent = {
              for (final m in _messages)
                if (!_idsBeforeSend.contains(m.id) &&
                    m.data()?['role'] == 'user')
                  m.data()?['text'],
            };
            if (sent.contains(_pendingText)) _pendingText = null;
            // Stop came too late and the server kept the turn: drop the
            // stopped copy, the real message and its reply are here.
            _local.removeWhere(
              (item) => item.note == 'Stopped' && sent.contains(item.text),
            );
          });
        }, onError: (Object _) => setState(() => _ready = true));
    unawaited(_loadContext());
    final source = _screen;
    if (source != null && _workoutOpening != null) {
      unawaited(_loadWorkoutOpening(source));
    }
  }

  Future<void> _allow() async {
    await AiConsent.grant(_uid);
    if (!mounted || FirebaseAuth.instance.currentUser?.uid != _uid) return;
    setState(() => _needsConsent = false);
    await _start();
  }

  /// Opening the chat from a screen's insight bar: show what that screen
  /// said, and for a workout ask for an analysis.
  void _receiveContext() {
    final insight = widget.contextPrompt?.value;
    if (insight == null) return;
    widget.contextPrompt?.value = null;
    _workoutOpening?.invalidate();
    _workoutOpening = insight.screen == 'workout_summary'
        ? WorkoutOpening()
        : null;
    setState(() {
      _screen = insight;
      _idsBeforeOpening = {for (final m in _messages) m.id};
      _openedBeforeLoad = !_ready;
      _local.removeWhere((item) => item.kind == 'opening');
      _local.add(_LocalItem('opening'));
    });
    if (_workoutOpening != null && !_needsConsent && _uid.isNotEmpty) {
      unawaited(_loadWorkoutOpening(insight));
    }
  }

  Future<void> _loadWorkoutOpening(ScreenInsight source) async {
    final opening = _workoutOpening;
    final context = source.context;
    if (opening == null || context == null || !opening.active) return;
    String advice;
    try {
      advice = await loadWorkoutAiAdvice(_uid, context);
    } catch (_) {
      advice =
          'I couldn’t analyze this workout right now. Ask me about it '
          'and I’ll take another look.';
    }
    if (mounted && opening.complete(advice)) setState(() {});
  }

  Future<void> _loadContext() async {
    unawaited(
      PandaPrompts.fetchScheduleContext().then((schedule) {
        if (mounted) setState(() => _schedule = schedule);
      }),
    );
    unawaited(PandaPrompts.fetchCalendarsContext().then((c) => _calendars = c));
    try {
      final boot = await _svc.startSession(
        analyzeSpikes: _screen == null,
        userName: _name,
        userId: _uid,
      );
      if (!mounted) return;
      setState(() => _session = boot.session);
      final full = await boot.spikeAnalysis;
      if (!mounted || full == null || full.questions.isEmpty) return;
      setState(() {
        _session = full;
        _questions = full.questions;
        _local.add(_LocalItem('checkin'));
      });
    } catch (e) {
      debugPrint('[Assistant] context load failed: $e');
    }
  }

  Future<String> _prioritiesContext() async {
    final now = DateTime.now();
    final at = _prioritiesAt;
    if (_priorities != null &&
        at != null &&
        now.difference(at) < const Duration(minutes: 2)) {
      return _priorities!;
    }
    try {
      final list = await DailyPriorityService.incompleteForDay(
        now,
      ).timeout(const Duration(seconds: 8));
      _prioritiesAt = now;
      return _priorities = buildPandaPriorityContext(list, now);
    } catch (_) {
      return 'Vivordo priorities could not be loaded. Do not assume there are '
          'none or invent tasks. Ask the user for details if needed.';
    }
  }

  String _demandContext() {
    final latest = latestDemand;
    if (latest == null || !DateUtils.isSameDay(latest.at, DateTime.now())) {
      return '';
    }
    final capacity = latest.capacity;
    return '${latest.demand.round()} points '
        '${latest.tomorrow ? 'expected for tomorrow' : 'still ahead today'}'
        '${capacity == null ? '' : ' against Capacity ${capacity.round()}'}, '
        'as of ${DateFormat('h:mm a').format(latest.at)}. '
        'My Day says: "${latest.headline}".';
  }

  /// The energy forecast Home or My Day last showed today (docs/scores.md
  /// §8, phase 5).
  String _energyContext() {
    final latest = latestEnergy;
    if (latest == null || !DateUtils.isSameDay(latest.at, DateTime.now())) {
      return '';
    }
    return 'As of ${DateFormat('h:mm a').format(latest.at)}. '
        '${latest.text}';
  }

  String _screenContext() {
    final screen = _screen;
    if (screen == null) return '';
    final guidance = switch (screen.screen) {
      'workout_summary' =>
        'Discuss the selected workout in WORKOUT, not an assumed latest '
            'workout. Base advice on recorded sets and comparisons. Ask about '
            'goals and difficulty where needed. Do not infer form, fatigue, '
            'recovery or medical causes. Suggestions do not change saved '
            'workouts.',
      'fitness' =>
        'Comparisons are against recorded full-day averages, not same-time '
            'activity. Verify current goals and activity before quoting exact '
            'values. Do not infer workout history, recovery needs, or medical '
            'causes from this summary.',
      'burnout' =>
        'This is Vivordo\'s nightly burnout check: the last 2 weeks of '
            'Capacity, Effort and Mood against the user\'s own normal (the 8 '
            'weeks before). It is a wellness signal, not a diagnosis: never '
            'say they have burnout or any condition. Be warm and brief. Ask '
            'what has been going on before advising, then tie what is behind '
            'it to one or two small, concrete changes, and offer calendar or '
            'priority changes for them to approve. Go easy on numbers.',
      'training_load' =>
        'This is Vivordo\'s training load: the last 7 days of activity '
            'against the user\'s usual week (the 4 weeks before), with hard '
            'days and, when Strained, HRV or resting heart rate agreeing. It '
            'is a wellness signal, not a diagnosis: do not claim injury, '
            'overtraining syndrome or any condition. Help them plan an easier '
            'few days: ask what they have coming up, then suggest swapping a '
            'hard session for an easy one or a rest day, and offer calendar '
            'or priority changes for them to approve. If something hurts, '
            'suggest rest and a professional. Be brief.',
      'weekly_review' =>
        'This is Vivordo\'s Sunday weekly review of the past Sunday to '
            'Saturday: what drained them, what helped, and next week\'s '
            'Demand by day. Help them plan the week ahead: start from the '
            'suggestion and their heaviest and lightest days, protect what '
            'helped, and offer calendar or priority changes for them to '
            'approve. Body signals are wellness signals, not a diagnosis. '
            'Be warm and brief, and go easy on numbers.',
      _ =>
        'Verify current data before quoting exact values. Do not infer '
            'medical causes.',
    };
    final opening = _workoutOpening;
    final message = opening != null && !opening.busy
        ? opening.text
        : screen.message;
    // A workout's details go in their own context block.
    final details = screen.screen == 'workout_summary' ? null : screen.context;
    return 'Opened from ${screen.screen} (${screen.title}). Shown at opening '
        '(not live data): $message'
        '${details == null ? '' : '\nDetails: $details'}\n$guidance';
  }

  Future<Map<String, String>> _turnContext() async {
    final spikes = _session?.rawSpikes ?? const [];
    final checkinOpen = _questions.isNotEmpty && _question < _questions.length;
    return {
      'screen': _screenContext(),
      'checkin': checkinOpen
          ? 'A check-in card about a recent high-stress day is showing; the '
                'user answers it in the card, not in chat.'
          : '',
      'insights': _session?.insightsContext ?? '',
      'schedule': _schedule ?? '',
      'calendars': _calendars ?? '',
      'priorities': await _prioritiesContext(),
      'spikes': spikes.isEmpty
          ? ''
          : jsonEncode(PandaPrompts.trimSpikeContext(spikes)),
      if (_screen?.screen == 'workout_summary')
        'workout': _screen!.context ?? '',
      'demand': _demandContext(),
      'energy': _energyContext(),
    };
  }

  String _errorText(Object error) =>
      error is FirebaseFunctionsException && error.code == 'resource-exhausted'
      ? 'You’ve reached today’s Vivordo AI limit. It resets tomorrow.'
      : 'That didn’t send. Check your connection and try again.';

  /// [askedFrom] is the insight card the message was sent from; in the
  /// sheet every message is about that insight.
  /// Starts or stops dictation into the message box.
  Future<void> _toggleDictation() async {
    if (_listening) {
      await _speech.stop();
      return;
    }
    final ready = await _speech.initialize(
      onStatus: (status) {
        final listening = status == SpeechToText.listeningStatus;
        if (mounted && listening != _listening) {
          setState(() => _listening = listening);
        }
      },
      onError: (error) {
        if (mounted) setState(() => _listening = false);
        // Silence or nothing recognised just ends the session.
        if (error.errorMsg != 'error_no_match' &&
            error.errorMsg != 'error_speech_timeout') {
          _dictationProblem();
        }
      },
    );
    if (!ready) {
      _dictationProblem(
        'To talk to Vivordo AI, allow Microphone and Speech Recognition '
        'for Vivordo in Settings.',
      );
      return;
    }
    final session = ++_dictation;
    final before = _input.text.trim();
    try {
      await _speech.listen(
        onResult: (result) {
          if (!mounted || session != _dictation) return;
          final text = [
            before,
            result.recognizedWords.trim(),
          ].where((part) => part.isNotEmpty).join(' ');
          _input.value = TextEditingValue(
            text: text,
            selection: TextSelection.collapsed(offset: text.length),
          );
        },
        listenOptions: SpeechListenOptions(
          onDevice: true,
          listenMode: ListenMode.dictation,
          autoPunctuation: true,
          cancelOnError: true,
          pauseFor: const Duration(seconds: 3),
          listenFor: const Duration(minutes: 1),
        ),
      );
    } catch (_) {
      // This phone can't recognise speech without sending it to Apple.
      _dictationProblem();
    }
  }

  void _dictationProblem([
    String message = 'Voice input isn’t available on this iPhone right now.',
  ]) {
    if (!mounted) return;
    setState(() => _listening = false);
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _send([String? preset, String? askedFrom]) async {
    if (_listening) {
      _dictation++;
      await _speech.cancel();
      if (mounted) setState(() => _listening = false);
    }
    final text = (preset ?? _input.text).trim();
    askedFrom ??= _asSheet ? _screen?.title : null;
    if (text.isEmpty || _sending || _uid.isEmpty) return;
    if (!await AiConsent.granted(_uid)) {
      if (mounted) setState(() => _needsConsent = true);
      return;
    }
    if (!mounted) return;
    _input.clear();
    final turnId = '${DateTime.now().microsecondsSinceEpoch}';
    setState(() {
      _turn = (id: turnId, text: text, askedFrom: askedFrom);
      if (_openedBeforeLoad) {
        _openedBeforeLoad = false;
        _idsBeforeOpening = {for (final m in _messages) m.id};
      }
      _sending = true;
      _pendingText = text;
      _idsBeforeSend = {for (final m in _messages) m.id};
      _local.removeWhere((item) => item.kind == 'unsent');
    });
    // The list is reversed: offset 0 is the newest message.
    if (_scroll.hasClients) {
      unawaited(
        _scroll.animateTo(
          0,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        ),
      );
    }
    try {
      await _svc
          .processTurn(
            userMessage: text,
            askedFrom: askedFrom,
            context: await _turnContext(),
            workoutCoach: _screen?.screen == 'workout_summary',
            turnId: turnId,
          )
          .timeout(const Duration(seconds: 120));
    } catch (error) {
      // A stopped turn already shows as stopped.
      if (!mounted || _turn?.id != turnId) return;
      setState(() {
        _pendingText = null;
        _local.add(
          _LocalItem(
            'unsent',
            text: text,
            note: _errorText(error),
            askedFrom: askedFrom,
          ),
        );
      });
    } finally {
      if (mounted && _turn?.id == turnId) {
        setState(() {
          _sending = false;
          _turn = null;
        });
      }
    }
  }

  /// Stops waiting for the reply and tells the server to drop it, so it
  /// never turns up later. The message stays, marked Stopped, with Retry.
  Future<void> _stop() async {
    final turn = _turn;
    if (turn == null) return;
    setState(() {
      // Already in the thread (the server saved it): nothing to mark.
      if (_pendingText != null) {
        _local.add(
          _LocalItem(
            'unsent',
            text: turn.text,
            note: 'Stopped',
            askedFrom: turn.askedFrom,
          ),
        );
      }
      _turn = null;
      _sending = false;
      _pendingText = null;
    });
    try {
      await _svc.stopTurn(turn.id);
    } catch (error) {
      debugPrint('Stopping the reply failed: $error');
    }
  }

  // ── Proposed changes ──────────────────────────────────────────────────────

  Future<void> _setActionStatus(
    DocumentSnapshot<Map<String, dynamic>> doc,
    int index,
    String status, [
    String? note,
  ]) async {
    try {
      await doc.reference.update({
        'actionStatus.$index': status,
        'actionNotes.$index': ?note,
      });
    } catch (e) {
      debugPrint('[Assistant] saving action status failed: $e');
    }
  }

  Future<void> _confirm(
    DocumentSnapshot<Map<String, dynamic>> doc,
    int index,
    Map<String, dynamic> action,
  ) async {
    final key = '${doc.id}:$index';
    setState(() => _runningActions.add(key));
    try {
      if (action['type'] == 'workout') {
        final result = await applyWorkoutAction(action);
        await _setActionStatus(
          doc,
          index,
          result.startsWith('Saved') ? 'done' : 'failed',
          result,
        );
      } else if (action['type'] == 'calendar') {
        final calendar = PandaPrompts.calendarActionFrom(action);
        if (calendar == null) throw StateError('That change is incomplete.');
        await applyCalendarAction(calendar);
        await _setActionStatus(doc, index, 'done');
        unawaited(
          PandaPrompts.fetchScheduleContext().then((s) => _schedule = s),
        );
      } else {
        final result = await applyPriorityAction(
          context,
          Map<String, dynamic>.from(action)..remove('type'),
        );
        _priorities = null;
        final status = result.startsWith('Priority')
            ? 'done'
            : result.startsWith('Cancelled')
            ? 'cancelled'
            : 'failed';
        await _setActionStatus(doc, index, status, result);
      }
    } catch (error) {
      await _setActionStatus(
        doc,
        index,
        'failed',
        error is StateError
            ? error.message
            : error.toString().replaceFirst(RegExp(r'^\w+Error: '), ''),
      );
    } finally {
      if (mounted) setState(() => _runningActions.remove(key));
    }
  }

  // ── Check-in card ─────────────────────────────────────────────────────────

  Future<void> _answer(String? answer) async {
    final question = _questions[_question];
    if (!_spikeMarked) {
      _spikeMarked = true;
      unawaited(
        PandaPrompts.markSpikeDaysAnalyzed(
          _uid,
          PandaPrompts.spikeDays(_session?.rawSpikes ?? const []),
        ),
      );
    }
    setState(() {
      _answers[question.prompt] = answer ?? 'skipped';
      _question++;
      _typingAnswer = false;
      _typedAnswer.clear();
    });
    if (_question < _questions.length) return;
    final answered = {
      for (final e in _answers.entries)
        if (e.value != 'skipped') e.key: e.value,
    };
    if (answered.isEmpty) return;
    try {
      await InsightService().saveSessionInsight(
        userId: _uid,
        sessionDate: DateTime.now(),
        sessionSlots: const {},
        labeledAnswers: answered,
      );
    } catch (e) {
      debugPrint('[Assistant] saving check-in failed: $e');
    }
  }

  void _answerTyped() {
    final text = _typedAnswer.text.trim();
    if (text.isNotEmpty) _answer(text);
  }

  // ── Building the thread ───────────────────────────────────────────────────

  List<_Row> _rows() {
    // As a sheet, the thread starts at the card it was opened with.
    final opening = _local.where((item) => item.kind == 'opening').firstOrNull;
    final sheet = _asSheet && opening != null;
    return <_Row>[
      for (final m in _messages)
        if (!sheet || (!_openedBeforeLoad && !_idsBeforeOpening.contains(m.id)))
          (t: (m.data()?['t'] as num?)?.toInt() ?? 0, doc: m, local: null),
      for (final item in _local)
        if (!sheet || item.t >= opening.t) (t: item.t, doc: null, local: item),
    ]..sort((a, b) => a.t.compareTo(b.t));
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.vivordoColors;
    return Scaffold(
      backgroundColor: colors.page,
      body: SafeArea(
        top: !_asSheet,
        child: Column(
          children: [
            if (_asSheet) _handle(),
            _header(),
            Expanded(child: _needsConsent ? _consentView() : _thread()),
            if (!_needsConsent) _inputBar(),
          ],
        ),
      ),
    );
  }

  Widget _header() {
    final colors = context.vivordoColors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 8, 8),
      child: Row(
        children: [
          if (widget.onClose != null)
            IconButton(
              tooltip: 'Close',
              icon: const Icon(CupertinoIcons.xmark),
              onPressed: widget.onClose,
            ),
          ValueListenableBuilder<bool>(
            valueListenable: widget.robotHidden ?? const _AlwaysFalse(),
            builder: (context, hidden, robot) =>
                Opacity(opacity: hidden ? 0 : 1, child: robot),
            child: KeyedSubtree(
              key: widget.robotKey,
              child: const VivordoRobot(size: 40),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Vivordo AI',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  _sending
                      ? 'Thinking…'
                      : _asSheet && _screen != null
                      ? 'Looking at: ${_screen!.title}'
                      : 'Personal health companion',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: colors.textSecondary, fontSize: 12),
                ),
              ],
            ),
          ),
          if (_asSheet && widget.onExpand != null)
            IconButton(
              tooltip: 'Open full conversation',
              icon: Icon(
                CupertinoIcons.arrow_up_left_arrow_down_right,
                color: colors.textSecondary,
              ),
              onPressed: widget.onExpand,
            ),
          if (!_asSheet)
            IconButton(
              tooltip: 'What Vivordo AI remembers',
              icon: Icon(CupertinoIcons.bookmark, color: colors.textSecondary),
              onPressed: () => Navigator.of(context, rootNavigator: true).push(
                MaterialPageRoute<void>(
                  builder: (_) => const AssistantMemoryScreen(),
                ),
              ),
            ),
          IconButton(
            tooltip: 'Data & privacy',
            icon: Icon(CupertinoIcons.shield, color: colors.textSecondary),
            onPressed: _showPrivacy,
          ),
        ],
      ),
    );
  }

  /// Above a message sent from an insight card.
  Widget _askedFrom(String title) => Align(
    alignment: Alignment.centerRight,
    child: Text(
      'Asked from $title',
      style: TextStyle(
        color: context.vivordoColors.textSecondary,
        fontSize: 12,
      ),
    ),
  );

  /// Tap or swipe up for the full thread, swipe down to close.
  Widget _handle() {
    final colors = context.vivordoColors;
    return Semantics(
      button: true,
      label: 'Open full conversation',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onExpand,
        onVerticalDragEnd: (details) {
          final velocity = details.primaryVelocity ?? 0;
          if (velocity < -200) widget.onExpand?.call();
          if (velocity > 200) widget.onClose?.call();
        },
        child: SizedBox(
          height: 22,
          width: double.infinity,
          child: Center(
            child: Container(
              width: 40,
              height: 5,
              decoration: BoxDecoration(
                color: colors.textSecondary.withValues(alpha: .4),
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _thread() {
    final rows = _rows();
    String? latestAssistantId;
    for (final m in _messages) {
      if (m.data()?['role'] == 'assistant') latestAssistantId = m.id;
    }
    final children = <Widget>[];
    // The support card goes under the reply (which points to it), or under
    // the user's message while no reply has arrived.
    var crisisCard = false;
    for (final row in rows) {
      final local = row.local;
      if (local != null) {
        children.add(_localWidget(local));
        continue;
      }
      final doc = row.doc!;
      final data = doc.data() ?? const {};
      if (data['role'] == 'user') {
        if (crisisCard) children.add(const CrisisSupportCard());
        final text = data['text'] as String? ?? '';
        final askedFrom = data['askedFrom'];
        if (askedFrom is String) children.add(_askedFrom(askedFrom));
        children.add(AssistantBubble(text: text, mine: true));
        crisisCard = mentionsCrisis(text);
        continue;
      }
      children.addAll(
        _assistantWidgets(doc, latest: doc.id == latestAssistantId),
      );
      if (crisisCard || data['crisis'] == true) {
        children.add(const CrisisSupportCard());
      }
      crisisCard = false;
    }
    final pending = _pendingText;
    if (pending != null) {
      if (crisisCard) children.add(const CrisisSupportCard());
      children.add(AssistantBubble(text: pending, mine: true));
      crisisCard = mentionsCrisis(pending);
    }
    if (crisisCard) children.add(const CrisisSupportCard());
    if (_sending) children.add(const _Typing());
    if (children.isEmpty) children.add(_welcome());

    return ListView.separated(
      controller: _scroll,
      reverse: true,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      itemCount: children.length,
      separatorBuilder: (_, _) => const SizedBox(height: 12),
      itemBuilder: (_, i) => children[children.length - 1 - i],
    );
  }

  List<Widget> _assistantWidgets(
    DocumentSnapshot<Map<String, dynamic>> doc, {
    required bool latest,
  }) {
    final data = doc.data() ?? const {};
    final blocks = [
      for (final b in (data['blocks'] as List? ?? const []))
        if (b is Map) Map<String, dynamic>.from(b),
    ];
    if (blocks.isEmpty) {
      blocks.add({'type': 'text', 'text': data['text'] ?? ''});
    }
    final statuses = Map<String, dynamic>.from(
      data['actionStatus'] as Map? ?? {},
    );
    final notes = Map<String, dynamic>.from(data['actionNotes'] as Map? ?? {});
    final widgets = <Widget>[];
    final sources = <Map<String, dynamic>>[];
    var actionIndex = 0;
    for (final block in blocks) {
      switch (block['type']) {
        case 'text':
          widgets.add(
            AssistantBubble(text: block['text'] as String? ?? '', mine: false),
          );
        case 'metric':
          widgets.add(
            MetricChartCard(
              block: block,
              onOpen: block['screen'] is String
                  ? () => widget.onOpenScreen?.call(block['screen'] as String)
                  : null,
            ),
          );
        case 'action' when block['action'] is Map:
          final i = actionIndex++;
          final action = Map<String, dynamic>.from(block['action'] as Map);
          final key = '${doc.id}:$i';
          final status = _runningActions.contains(key)
              ? ActionStatus.running
              : switch (statuses['$i']) {
                  'done' => ActionStatus.done,
                  'cancelled' => ActionStatus.cancelled,
                  'failed' => ActionStatus.failed,
                  _ => latest ? ActionStatus.open : ActionStatus.expired,
                };
          widgets.add(
            ActionCard(
              action: action,
              status: status,
              note: notes['$i'] as String?,
              onConfirm: () => _confirm(doc, i, action),
              onCancel: () => _setActionStatus(doc, i, 'cancelled'),
            ),
          );
        case 'source':
          sources.add(block);
      }
    }
    if (sources.isNotEmpty) {
      widgets.add(SourceChips(sources: sources, onOpen: widget.onOpenScreen));
    }
    final suggestions = [
      for (final s in (data['suggestions'] as List? ?? const []))
        if (s is String) s,
    ];
    if (latest && !_sending && suggestions.isNotEmpty) {
      widgets.add(SuggestionChips(suggestions: suggestions, onTap: _send));
    }
    return [
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, w) in widgets.indexed) ...[
            if (i > 0) const SizedBox(height: 8),
            w,
          ],
        ],
      ),
    ];
  }

  Widget _localWidget(_LocalItem item) {
    switch (item.kind) {
      case 'unsent':
        return Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            AssistantBubble(text: item.text ?? '', mine: true),
            const SizedBox(height: 4),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                const Icon(
                  CupertinoIcons.exclamationmark_circle,
                  size: 15,
                  color: appleRed,
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    item.note ?? 'Not sent',
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontSize: 13,
                      color: context.vivordoColors.textSecondary,
                    ),
                  ),
                ),
                CupertinoButton(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  minimumSize: const Size(44, 44),
                  onPressed: _sending
                      ? null
                      : () => _send(item.text, item.askedFrom),
                  child: Text(
                    'Retry',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: appleTint(context),
                    ),
                  ),
                ),
              ],
            ),
          ],
        );
      case 'checkin':
        return _checkinCard();
      default:
        return _openingCard();
    }
  }

  Widget _card({required String label, required List<Widget> children}) {
    final colors = context.vivordoColors;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _brand.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(
              color: _brand,
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          ...children,
        ],
      ),
    );
  }

  Widget _openingCard() {
    final screen = _screen;
    if (screen == null) return const SizedBox.shrink();
    final colors = context.vivordoColors;
    final opening = _workoutOpening;
    final chips = switch (screen.screen) {
      'workout_summary' => [
        'Compare performance',
        'Plan my next session',
        'What could I improve?',
      ],
      'fitness' => [
        'Understand my progress',
        'Plan some movement',
        'Review my goals',
      ],
      'my_day' => ['Help me prioritize', 'Find a break', 'Review my schedule'],
      'burnout' => [
        'What\'s behind this?',
        'What should I change this week?',
        'Help me lighten my week',
      ],
      'workout_routine' => [
        'Build me a push day',
        'A full-body workout',
        'A leg day',
      ],
      'training_load' => [
        'Plan an easier week',
        'Which session should I swap?',
        'What counts as a hard day?',
      ],
      'weekly_review' => [
        'Plan next week',
        'Protect time for my priorities',
        'What should I do less of?',
      ],
      _ => ['What does this mean?', 'What can I do about it?'],
    };
    return _card(
      label: screen.title,
      children: [
        if (opening != null && opening.busy)
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: LinearProgressIndicator(minHeight: 3),
          ),
        Text(
          opening?.text ?? screen.message,
          style: TextStyle(
            color: colors.textPrimary,
            fontSize: 15,
            height: 1.45,
          ),
        ),
        const SizedBox(height: 12),
        SuggestionChips(
          suggestions: chips,
          onTap: _sending || (opening?.busy ?? false)
              ? null
              : (question) => _send(question, screen.title),
        ),
      ],
    );
  }

  Widget _checkinCard() {
    final colors = context.vivordoColors;
    final done = _question >= _questions.length;
    if (done) {
      return _card(
        label: 'Check-in',
        children: [
          Text(
            _answers.values.every((a) => a == 'skipped')
                ? 'Skipped. I won’t ask about that day again.'
                : 'Thanks, saved. This helps me spot what wears you down.',
            style: TextStyle(color: colors.textPrimary, height: 1.4),
          ),
        ],
      );
    }
    final question = _questions[_question];
    return _card(
      label: 'Check-in · ${_question + 1} of ${_questions.length}',
      children: [
        Text(
          question.prompt,
          style: TextStyle(
            color: colors.textPrimary,
            fontSize: 15,
            fontWeight: FontWeight.w600,
            height: 1.4,
          ),
        ),
        const SizedBox(height: 12),
        if (_typingAnswer)
          TextField(
            controller: _typedAnswer,
            autofocus: true,
            maxLength: 200,
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.done,
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _answerTyped(),
            decoration: InputDecoration(
              hintText: 'What was going on?',
              suffixIcon: IconButton(
                tooltip: 'Save answer',
                onPressed: _typedAnswer.text.trim().isEmpty
                    ? null
                    : _answerTyped,
                icon: const Icon(CupertinoIcons.arrow_up_circle_fill),
              ),
            ),
          )
        else
          SuggestionChips(
            suggestions: question.options,
            onTap: (option) => PandaPrompts.isSomethingElse(option)
                ? setState(() => _typingAnswer = true)
                : _answer(option),
          ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            onPressed: () => _answer(null),
            child: const Text('Skip'),
          ),
        ),
      ],
    );
  }

  Widget _welcome() {
    final colors = context.vivordoColors;
    if (!_ready) {
      return const Padding(
        padding: EdgeInsets.only(top: 80),
        child: Center(child: CupertinoActivityIndicator()),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Hi $_name',
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 22,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Ask me about your sleep, energy or plans. I can look at '
            'your data and help you organise your day.',
            style: TextStyle(color: colors.textSecondary, height: 1.45),
          ),
          const SizedBox(height: 16),
          SuggestionChips(
            suggestions: const [
              'How did I sleep this week?',
              'What’s my Capacity today?',
              'Plan my day',
            ],
            onTap: _sending ? null : _send,
          ),
        ],
      ),
    );
  }

  Widget _inputBar() {
    final colors = context.vivordoColors;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      decoration: BoxDecoration(
        color: colors.card,
        border: Border(top: BorderSide(color: colors.border)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  controller: _input,
                  minLines: 1,
                  maxLines: 4,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: InputDecoration(
                    hintText: _listening
                        ? 'Listening…'
                        : 'Ask Vivordo AI anything',
                    filled: true,
                    suffixIcon: IconButton(
                      tooltip: _listening ? 'Stop listening' : 'Speak',
                      onPressed: _sending ? null : _toggleDictation,
                      icon: Icon(
                        _listening
                            ? CupertinoIcons.mic_fill
                            : CupertinoIcons.mic,
                        color: _listening ? _brand : colors.textSecondary,
                      ),
                    ),
                    fillColor: colors.input,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(20),
                      borderSide: BorderSide.none,
                    ),
                  ),
                  onSubmitted: (_) => _send(),
                ),
              ),
              const SizedBox(width: 8),
              // While a reply is coming, Send becomes Stop.
              IconButton.filled(
                tooltip: _sending ? 'Stop' : 'Send',
                onPressed: _sending ? _stop : _send,
                style: IconButton.styleFrom(backgroundColor: _brand),
                icon: Icon(
                  _sending ? CupertinoIcons.stop_fill : CupertinoIcons.arrow_up,
                  color: Colors.white,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Vivordo AI can make mistakes. Not medical advice.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: colors.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _consentView() {
    final colors = context.vivordoColors;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const VivordoRobot(size: 72),
            const SizedBox(height: 16),
            Text(
              'Allow Vivordo AI?',
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 22,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              aiConsentDisclosure,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 15,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 20),
            FilledButton(onPressed: _allow, child: const Text('Allow')),
            TextButton(onPressed: widget.onClose, child: const Text('Not now')),
            TextButton(
              onPressed: () =>
                  openVivordoLink(context, Uri.parse(vivordoPrivacyUrl)),
              child: const Text('Privacy Policy'),
            ),
          ],
        ),
      ),
    );
  }

  void _showPrivacy() => showInfoSheet(
    context,
    icon: CupertinoIcons.shield,
    title: 'Privacy & Safety',
    items: const [
      AppleInfoItem(
        'Where your messages go',
        'Vivordo AI uses Anthropic’s Claude through Vivordo’s servers. Your '
            'messages and the health, fitness, calendar, priority and '
            'past-conversation information relevant to them are sent to '
            'Anthropic for processing.',
        icon: CupertinoIcons.cloud,
      ),
      AppleInfoItem(
        'Saved to your account',
        'Your conversation is saved to your account so it’s here next time.',
        icon: CupertinoIcons.arrow_counterclockwise,
      ),
      AppleInfoItem(
        'Not medical advice',
        'Vivordo AI provides wellness information, not medical advice. '
            'Responses can be inaccurate. Consult a qualified healthcare '
            'professional before making medical decisions.',
        icon: CupertinoIcons.shield_lefthalf_fill,
      ),
    ],
    body: Builder(
      builder: (ctx) => TextButton(
        onPressed: () => openVivordoLink(ctx, Uri.parse(vivordoPrivacyUrl)),
        child: const Text('Privacy Policy'),
      ),
    ),
  );
}

class _Typing extends StatelessWidget {
  const _Typing();

  @override
  Widget build(BuildContext context) {
    final colors = context.vivordoColors;
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: colors.card,
          border: Border.all(color: colors.border),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text('Thinking…', style: TextStyle(color: colors.textSecondary)),
      ),
    );
  }
}

class _AlwaysFalse extends ValueListenable<bool> {
  const _AlwaysFalse();
  @override
  bool get value => false;
  @override
  void addListener(VoidCallback listener) {}
  @override
  void removeListener(VoidCallback listener) {}
}
