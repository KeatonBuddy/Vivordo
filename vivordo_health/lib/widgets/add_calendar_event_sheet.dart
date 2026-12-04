import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:googleapis/calendar/v3.dart' as gcal;
import 'package:intl/intl.dart';
import 'package:vivordo_health/screens/circle_screen.dart'
    show CirclePersonAvatar;
import 'package:vivordo_health/src/services/calendar_service.dart';
import 'package:vivordo_health/src/services/circle_profile_service.dart';
import 'package:vivordo_health/src/services/event_invite_service.dart';
import 'package:vivordo_health/src/utils/event_repeat.dart';
import 'package:vivordo_health/theme/vivordo_theme.dart';
import 'package:vivordo_health/widgets/vivordo_time_picker.dart';

import 'apple_ui.dart';
import 'ios_pull_down_menu.dart';

const _purple = Color(0xFF6254F4);

Color _calendarColor(String? hex) {
  final value = hex?.replaceFirst('#', '');
  if (value == null || value.length != 6) return _purple;
  return Color(int.parse('FF$value', radix: 16));
}

class CalendarEventDraft {
  const CalendarEventDraft({
    required this.title,
    required this.date,
    required this.startTime,
    required this.endTime,
    required this.isAllDay,
    required this.recurrence,
    required this.calendarId,
    this.inviteeUids = const [],
  });

  final String title;

  /// Circle friends to invite once the event is saved.
  final List<String> inviteeUids;
  final DateTime date;
  final TimeOfDay startTime;
  final TimeOfDay endTime;
  final bool isAllDay;
  final String recurrence;
  final String calendarId;

  DateTime get start => DateTime(
    date.year,
    date.month,
    date.day,
    isAllDay ? 0 : startTime.hour,
    isAllDay ? 0 : startTime.minute,
  );

  DateTime get end {
    if (isAllDay) return DateUtils.dateOnly(date).add(const Duration(days: 1));
    var value = DateTime(
      date.year,
      date.month,
      date.day,
      endTime.hour,
      endTime.minute,
    );
    if (!value.isAfter(start)) value = value.add(const Duration(days: 1));
    return value;
  }
}

int _minutesOf(TimeOfDay t) => t.hour * 60 + t.minute;

/// The end time after the start moves from [oldStart] to [newStart], keeping
/// the event's length. An end at or before its start means the next day, so
/// 10 PM – 1 AM keeps its 3 hours.
TimeOfDay keepEventLength({
  required TimeOfDay oldStart,
  required TimeOfDay oldEnd,
  required TimeOfDay newStart,
}) {
  var length = (_minutesOf(oldEnd) - _minutesOf(oldStart)) % 1440;
  if (length == 0) length = 60;
  final end = (_minutesOf(newStart) + length) % 1440;
  return TimeOfDay(hour: end ~/ 60, minute: end % 60);
}

enum CalendarEventEditAction { save, delete }

class CalendarEventEditResult {
  const CalendarEventEditResult.save(
    this.draft, {
    required this.recurrenceChanged,
    this.scope = EventScope.thisEvent,
    this.changed = true,
  }) : action = CalendarEventEditAction.save;

  const CalendarEventEditResult.delete({this.scope = EventScope.thisEvent})
    : action = CalendarEventEditAction.delete,
      draft = null,
      recurrenceChanged = false,
      changed = false;

  final CalendarEventEditAction action;
  final CalendarEventDraft? draft;
  final bool recurrenceChanged;
  final EventScope scope;

  /// False when only friends were invited: the event itself stays as is.
  final bool changed;
}

/// Saves [result] from [showEditCalendarEventSheet] to [event], then
/// invites the friends it added. Returns the message to show.
Future<String> applyEventEdit(
  gcal.Event event,
  CalendarEventEditResult result,
) async {
  if (result.action == CalendarEventEditAction.delete) {
    await CalendarService.deleteEvent(event, scope: result.scope);
    return 'Event deleted.';
  }
  final draft = result.draft!;
  if (result.changed) {
    await CalendarService.updateEvent(
      event,
      title: draft.title,
      start: draft.start,
      end: draft.end,
      recurrence: result.recurrenceChanged ? draft.recurrence : null,
      calendarId: draft.calendarId,
      isAllDay: draft.isAllDay,
      allEvents: result.scope == EventScope.allEvents,
    );
  }
  final invitees = draft.inviteeUids;
  if (invitees.isEmpty) return 'Event updated.';
  final updated = result.changed ? 'Event updated and ' : '';
  try {
    // A new invite on the same event: edits and cancels already follow
    // every invite sent for it. A series is invited from this occurrence on.
    await EventInviteService.send(
      title: draft.title,
      start: draft.start,
      end: draft.end,
      allDay: draft.isAllDay,
      recipientUids: invitees,
      senderEventId: event.recurringEventId ?? event.id,
      recurrence: draft.recurrence == 'none' ? null : draft.recurrence,
    );
    final invited = invitees.length == 1
        ? 'your friend invited.'
        : '${invitees.length} friends invited.';
    return result.changed
        ? '$updated$invited'
        : '${invited[0].toUpperCase()}${invited.substring(1)}';
  } catch (error) {
    debugPrint('Event invites not sent: $error');
    return result.changed
        ? "Event updated, but the invites couldn't be sent."
        : "The invites couldn't be sent. Try again.";
  }
}

const _scopeLabels = {
  EventScope.thisEvent: 'This event',
  EventScope.thisAndFollowing: 'This and following events',
  EventScope.allEvents: 'All events',
};

/// Asks which part of a repeating event a change to one occurrence applies
/// to, offering [scopes]. Null means cancel.
Future<EventScope?> askEventScope(
  BuildContext context, {
  required String title,
  required String message,
  required List<EventScope> scopes,
  bool destructive = false,
}) {
  const cancel = AppleAlertAction<EventScope?>('Cancel', null, bold: true);
  final choices = [
    for (final scope in scopes)
      AppleAlertAction<EventScope?>(
        _scopeLabels[scope]!,
        scope,
        destructive: destructive,
      ),
  ];
  return showAppleAlert<EventScope?>(
    context,
    title: title,
    message: message,
    // Side by side (one choice) iOS puts Cancel first; stacked, last.
    actions: choices.length == 1 ? [cancel, ...choices] : [...choices, cancel],
  );
}

/// Confirms deleting [title]. A [repeating] occurrence asks which part of
/// the series to delete. Null means cancel.
Future<EventScope?> confirmEventDelete(
  BuildContext context, {
  required String title,
  required bool repeating,
}) async {
  if (repeating) {
    return askEventScope(
      context,
      title: 'Delete repeating event?',
      message: 'Which “$title” events do you want to delete?',
      scopes: EventScope.values,
      destructive: true,
    );
  }
  final confirmed = await confirmAction(
    context,
    title: 'Delete event?',
    message: 'This deletes “$title” from your calendar.',
    confirmLabel: 'Delete',
  );
  return confirmed ? EventScope.thisEvent : null;
}

Future<CalendarEventDraft?> showAddCalendarEventSheet(
  BuildContext context, {
  required DateTime initialStart,
  DateTime? initialEnd,
}) => showModalBottomSheet<CalendarEventDraft>(
  context: context,
  useRootNavigator: true,
  isScrollControlled: true,
  useSafeArea: true,
  backgroundColor: Colors.transparent,
  barrierColor: Colors.black.withValues(alpha: .68),
  builder: (_) => _AddCalendarEventSheet(
    initialStart: initialStart,
    initialEnd: initialEnd ?? initialStart.add(const Duration(hours: 1)),
  ),
);

/// The add form for hosting in another sheet; [header] replaces the title.
/// Saving pops a [CalendarEventDraft].
/// [titleController], when given, is owned by the caller (so a title can
/// carry over to another form).
Widget addCalendarEventForm({
  required DateTime initialStart,
  required DateTime initialEnd,
  Widget? header,
  TextEditingController? titleController,
}) => _AddCalendarEventSheet(
  initialStart: initialStart,
  initialEnd: initialEnd,
  header: header,
  titleController: titleController,
);

/// [inviteOnly]: just the friend picker, for the event card's Invite
/// Friends; it saves as a [CalendarEventEditResult] that leaves the event
/// as is.
Future<CalendarEventEditResult?> showEditCalendarEventSheet(
  BuildContext context, {
  required gcal.Event event,
  bool inviteOnly = false,
}) async {
  final start =
      event.start?.dateTime?.toLocal() ?? event.start?.date?.toLocal();
  final end = event.end?.dateTime?.toLocal() ?? event.end?.date?.toLocal();
  if (start == null || end == null) return null;
  final repeating = event.recurringEventId != null;
  gcal.Event? series;
  if (repeating) {
    try {
      series = await CalendarService.seriesFor(event);
    } catch (_) {
      // Without the series the form still edits this occurrence.
    }
    if (!context.mounted) return null;
  }
  // Friends can join until the event (or its series) is over.
  Map<String, String>? invited;
  final over = repeating
      ? EventRepeat.parse(series?.recurrence).until?.isBefore(DateTime.now()) ??
            false
      : !end.isAfter(DateTime.now());
  if (!over && Firebase.apps.isNotEmpty) {
    try {
      invited = await EventInviteService.invitedTo(
        event.recurringEventId ?? event.id,
      );
    } catch (error) {
      debugPrint('Invited friends not loaded: $error');
    }
    if (!context.mounted) return null;
  }
  final allDay = event.start?.dateTime == null;
  final repeat = EventRepeat.parse(series?.recurrence ?? event.recurrence);
  if (inviteOnly) {
    if (invited == null) return null;
    return showDialog<CalendarEventEditResult>(
      context: context,
      useRootNavigator: true,
      barrierColor: Colors.black.withValues(alpha: .72),
      builder: (_) => _InviteToEventDialog(
        invited: invited!,
        title: event.summary ?? 'Untitled event',
        when: _whenLabel(start, end, allDay, repeat),
        draft: (invitees) => CalendarEventDraft(
          title: event.summary ?? 'Untitled event',
          date: DateUtils.dateOnly(start),
          startTime: TimeOfDay.fromDateTime(start),
          endTime: TimeOfDay.fromDateTime(end),
          isAllDay: allDay,
          recurrence: repeat.recurrence(allDay: allDay),
          calendarId: CalendarService.calendarIdForEvent(event) ?? 'primary',
          inviteeUids: invitees,
        ),
      ),
    );
  }

  return showModalBottomSheet<CalendarEventEditResult>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: .72),
    builder: (_) => _AddCalendarEventSheet(
      initialStart: start,
      initialEnd: end,
      initialTitle: event.summary ?? '',
      initialIsAllDay: allDay,
      initialRepeat: repeat,
      repeating: repeating,
      initialCalendarId: CalendarService.calendarIdForEvent(event),
      isEditing: true,
      invited: invited,
    ),
  );
}

/// "Wed, Dec 9 · 3:30–4:30 PM", with "· Repeats" for a series.
String _whenLabel(DateTime start, DateTime end, bool allDay, EventRepeat r) {
  final day = DateFormat('EEE, MMM d').format(start);
  final time = allDay
      ? 'All day'
      : '${DateFormat.jm().format(start)}–${DateFormat.jm().format(end)}';
  return r.repeats ? '$day · $time · Repeats' : '$day · $time';
}

/// The event card's Invite Friends: who to invite, then Send. A centred
/// dialog; it rises with the keyboard.
class _InviteToEventDialog extends StatefulWidget {
  const _InviteToEventDialog({
    required this.invited,
    required this.title,
    required this.when,
    required this.draft,
  });

  final Map<String, String> invited;
  final String title;
  final String when;
  final CalendarEventDraft Function(List<String> invitees) draft;

  @override
  State<_InviteToEventDialog> createState() => _InviteToEventDialogState();
}

class _InviteToEventDialogState extends State<_InviteToEventDialog> {
  List<String> _invitees = const [];

  @override
  Widget build(BuildContext context) {
    final colors = context.vivordoColors;
    return DiscardChangesGuard(
      dirty: _invitees.isNotEmpty,
      child: Dialog(
        backgroundColor: colors.card,
        insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: BorderSide(color: colors.textPrimary.withValues(alpha: .18)),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 6),
            AppleSheetBar(
              title: const Text('Invite Friends'),
              doneLabel: 'Send',
              onDone: _invitees.isEmpty
                  ? null
                  : () => Navigator.pop(
                      context,
                      CalendarEventEditResult.save(
                        widget.draft(_invitees),
                        recurrenceChanged: false,
                        changed: false,
                      ),
                    ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(22, 10, 22, 22),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.title,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      widget.when,
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 15,
                      ),
                    ),
                    InviteFriendsSection(
                      invited: widget.invited,
                      selected: _invitees,
                      onChanged: (uids) => setState(() => _invitees = uids),
                      whenEmpty: Padding(
                        padding: const EdgeInsets.only(top: 22),
                        child: Text(
                          'Add friends in Circle to invite them to events.',
                          style: TextStyle(
                            color: colors.textSecondary,
                            fontSize: 15,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

enum _RepeatOption {
  none,
  daily,
  weekly,
  monthly,
  yearly,
  selectedDays,
  custom,
}

const _repeatOptions = [
  (_RepeatOption.none, 'Does not repeat'),
  (_RepeatOption.daily, 'Every day'),
  (_RepeatOption.weekly, 'Every week'),
  (_RepeatOption.monthly, 'Every month'),
  (_RepeatOption.yearly, 'Every year'),
  (_RepeatOption.selectedDays, 'Selected days'),
  (_RepeatOption.custom, 'Custom…'),
];

/// Which menu entry [repeat] is: anything beyond a plain preset is Custom.
_RepeatOption _optionFor(EventRepeat repeat) {
  final unit = repeat.unit;
  if (unit == null) return _RepeatOption.none;
  if (repeat.interval != 1 || repeat.until != null) return _RepeatOption.custom;
  if (unit == RepeatUnit.week && repeat.weekdays.isNotEmpty) {
    return _RepeatOption.selectedDays;
  }
  return switch (unit) {
    RepeatUnit.day => _RepeatOption.daily,
    RepeatUnit.week => _RepeatOption.weekly,
    RepeatUnit.month => _RepeatOption.monthly,
    RepeatUnit.year => _RepeatOption.yearly,
  };
}

class _AddCalendarEventSheet extends StatefulWidget {
  const _AddCalendarEventSheet({
    required this.initialStart,
    required this.initialEnd,
    this.initialTitle = '',
    this.initialIsAllDay = false,
    this.initialRepeat = const EventRepeat(),
    this.initialCalendarId,
    this.isEditing = false,
    this.repeating = false,
    this.invited,
    this.header,
    this.titleController,
  });

  final Widget? header;
  final TextEditingController? titleController;

  /// Editing one occurrence of a repeating event.
  final bool repeating;
  final DateTime initialStart;
  final DateTime initialEnd;
  final String initialTitle;
  final bool initialIsAllDay;
  final EventRepeat initialRepeat;
  final String? initialCalendarId;
  final bool isEditing;

  /// Editing: friends already invited, by uid with their name. Null when
  /// friends can't be invited (the event is over, or offline).
  final Map<String, String>? invited;

  @override
  State<_AddCalendarEventSheet> createState() => _AddCalendarEventSheetState();
}

class _AddCalendarEventSheetState extends State<_AddCalendarEventSheet> {
  late final TextEditingController _titleController;
  late DateTime _date;
  late TimeOfDay _startTime;
  late TimeOfDay _endTime;
  bool _isAllDay = false;
  late EventRepeat _repeat;
  List<WritableCalendar> _calendars = const [];
  WritableCalendar _selectedCalendar = const WritableCalendar(
    id: 'primary',
    name: 'Personal',
    isPrimary: true,
    colorHex: '#6254F4',
  );
  bool _loadingCalendars = true;
  bool _recurrenceChanged = false;
  // The calendar loads after opening, so only a pick counts as an edit.
  bool _calendarPicked = false;
  List<String> _inviteeUids = const [];

  /// Invites go out with new events, one-off or repeating (one answer covers
  /// the whole series), and from events still to come.
  bool get _canInvite => !widget.isEditing || widget.invited != null;

  /// What the form held when it opened; any difference asks before closing.
  late final List<Object?> _initialValues;
  List<Object?> get _values => [
    _titleController.text,
    _date,
    _startTime,
    _endTime,
    _isAllDay,
    _repeat,
    _calendarPicked,
    _inviteeUids.join(','),
  ];

  @override
  void initState() {
    super.initState();
    _titleController =
        (widget.titleController ??
              TextEditingController(text: widget.initialTitle))
          ..addListener(_titleChanged);
    _date = DateUtils.dateOnly(widget.initialStart);
    _startTime = TimeOfDay.fromDateTime(widget.initialStart);
    _endTime = TimeOfDay.fromDateTime(widget.initialEnd);
    _isAllDay = widget.initialIsAllDay;
    _repeat = widget.initialRepeat;
    _initialValues = _values;
    _loadCalendars();
  }

  @override
  void dispose() {
    _titleController.removeListener(_titleChanged);
    if (widget.titleController == null) _titleController.dispose();
    super.dispose();
  }

  void _titleChanged() => setState(() {});

  Future<void> _loadCalendars() async {
    try {
      final initial = widget.initialCalendarId;
      final saved = await CalendarService.savedDefaultCalendarId();
      final calendars = [
        for (final calendar in await CalendarService.getWritableCalendars())
          // An event stays with its account: Google events move between
          // Google calendars, Outlook ones stay where they are.
          if (!widget.isEditing ||
              initial == null ||
              (initial.startsWith('outlook:')
                  ? calendar.id == initial
                  : !calendar.id.startsWith('outlook:')))
            calendar,
      ];
      if (!mounted) return;
      setState(() {
        _calendars = calendars;
        if (calendars.isNotEmpty) {
          _selectedCalendar = calendars.firstWhere(
            (calendar) => calendar.id == (initial ?? saved),
            orElse: () => calendars.firstWhere(
              (calendar) => calendar.isPrimary,
              orElse: () => calendars.first,
            ),
          );
        }
        _loadingCalendars = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingCalendars = false);
    }
  }

  Future<void> _pickCalendar() async {
    if (_loadingCalendars) return;
    if (_calendars.isEmpty) {
      setState(() => _loadingCalendars = true);
      await _loadCalendars();
      if (!mounted || _calendars.isNotEmpty) return;
      showToast(
        context,
        "Couldn't load your calendars. Try again.",
        kind: ToastKind.error,
      );
      return;
    }

    final selected = await showAppleSheet<WritableCalendar>(
      context,
      builder: (sheetContext) {
        final colors = sheetContext.vivordoColors;
        return SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheetContext).height * .62,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const _Grabber(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
                  child: Text(
                    'Choose calendar',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                      color: colors.textPrimary,
                    ),
                  ),
                ),
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: AppleFormGroup(
                      children: [
                        for (final calendar in _calendars)
                          AppleFormRow(
                            label: calendar.name,
                            value: calendar.isPrimary ? 'Primary' : null,
                            leading: DecoratedBox(
                              decoration: BoxDecoration(
                                color: _calendarColor(calendar.colorHex),
                                shape: BoxShape.circle,
                              ),
                              child: const SizedBox(width: 12, height: 12),
                            ),
                            trailing: SizedBox(
                              width: 20,
                              child: calendar.id == _selectedCalendar.id
                                  ? const Icon(
                                      CupertinoIcons.checkmark_alt,
                                      size: 20,
                                      color: _purple,
                                    )
                                  : null,
                            ),
                            onTap: () => Navigator.pop(sheetContext, calendar),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
    if (selected != null && mounted) {
      setState(() {
        _selectedCalendar = selected;
        _calendarPicked = true;
      });
    }
  }

  Future<void> _pickDate() async {
    final value = await showVivordoDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (value != null) setState(() => _date = value);
  }

  Future<void> _pickTime({required bool start}) async {
    final value = await showVivordoTimePicker(
      context: context,
      initialTime: start ? _startTime : _endTime,
      title: start ? 'Start Time' : 'End Time',
    );
    if (value == null) return;
    setState(() {
      if (start) {
        _endTime = keepEventLength(
          oldStart: _startTime,
          oldEnd: _endTime,
          newStart: value,
        );
        _startTime = value;
      } else {
        _endTime = value;
      }
    });
  }

  Future<void> _chooseRepeat(_RepeatOption option) async {
    final weekly = _repeat.unit == RepeatUnit.week;
    final next = switch (option) {
      _RepeatOption.none => const EventRepeat(),
      _RepeatOption.daily => const EventRepeat(unit: RepeatUnit.day),
      _RepeatOption.weekly => const EventRepeat(unit: RepeatUnit.week),
      _RepeatOption.monthly => const EventRepeat(unit: RepeatUnit.month),
      _RepeatOption.yearly => const EventRepeat(unit: RepeatUnit.year),
      _RepeatOption.selectedDays => EventRepeat(
        unit: RepeatUnit.week,
        weekdays: weekly && _repeat.weekdays.isNotEmpty
            ? _repeat.weekdays
            : {_date.weekday},
      ),
      _RepeatOption.custom => await _showCustomRepeatSheet(
        context,
        initial: _repeat.repeats
            ? _repeat
            : const EventRepeat(unit: RepeatUnit.week),
        start: _date,
      ),
    };
    if (next == null || !mounted) return;
    setState(() {
      _repeat = next;
      _recurrenceChanged = true;
    });
  }

  Future<void> _submit() async {
    final title = _titleController.text.trim();
    if (title.isEmpty) return;
    final draft = CalendarEventDraft(
      title: title,
      date: _date,
      startTime: _startTime,
      endTime: _endTime,
      isAllDay: _isAllDay,
      recurrence: _repeat.recurrence(allDay: _isAllDay),
      calendarId: _selectedCalendar.id,
      inviteeUids: _canInvite ? _inviteeUids : const [],
    );
    if (!widget.isEditing) {
      Navigator.pop(context, draft);
      return;
    }
    // Only friends added: nothing to ask, and the event stays as is.
    if (listEquals(
      _values.sublist(0, _values.length - 1),
      _initialValues.sublist(0, _initialValues.length - 1),
    )) {
      Navigator.pop(
        context,
        CalendarEventEditResult.save(
          draft,
          recurrenceChanged: false,
          changed: false,
        ),
      );
      return;
    }
    final scope = widget.repeating
        ? await askEventScope(
            context,
            title: 'Edit repeating event',
            message: _recurrenceChanged
                ? 'A new repeat rule applies to every event in the series.'
                : 'Apply your changes to only this event, or to every event in the series?',
            scopes: [
              if (!_recurrenceChanged) EventScope.thisEvent,
              EventScope.allEvents,
            ],
          )
        : EventScope.thisEvent;
    if (scope == null || !mounted) return;
    Navigator.pop(
      context,
      CalendarEventEditResult.save(
        draft,
        recurrenceChanged: _recurrenceChanged,
        scope: scope,
      ),
    );
  }

  Future<void> _delete() async {
    final title = _titleController.text.trim();
    final scope = await confirmEventDelete(
      context,
      title: title.isEmpty ? 'Untitled event' : title,
      repeating: widget.repeating,
    );
    if (scope != null && mounted) {
      Navigator.pop(context, CalendarEventEditResult.delete(scope: scope));
    }
  }

  @override
  Widget build(BuildContext context) => DiscardChangesGuard(
    dirty: !listEquals(_values, _initialValues),
    child: _sheet(context),
  );

  Widget _sheet(BuildContext context) {
    final colors = context.vivordoColors;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    return AnimatedPadding(
      duration: const Duration(milliseconds: 180),
      padding: EdgeInsets.only(bottom: keyboard),
      child: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .92,
        ),
        decoration: BoxDecoration(
          color: colors.card,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
          border: Border.all(color: colors.textPrimary.withValues(alpha: .18)),
          boxShadow: const [
            BoxShadow(
              color: Colors.black54,
              blurRadius: 32,
              offset: Offset(0, -8),
            ),
          ],
        ),
        child: Column(
          children: [
            const SizedBox(height: 8),
            Container(
              width: 48,
              height: 5,
              decoration: BoxDecoration(
                color: colors.textSecondary.withValues(alpha: .55),
                borderRadius: BorderRadius.circular(99),
              ),
            ),
            AppleSheetBar(
              title:
                  widget.header ??
                  Text(widget.isEditing ? 'Edit Event' : 'New Event'),
              doneLabel: widget.isEditing ? 'Save' : 'Add',
              onDone: _titleController.text.trim().isEmpty ? null : _submit,
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(22, 14, 22, 28),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const _SheetLabel('Event'),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _titleController,
                      autofocus: !widget.isEditing,
                      textCapitalization: TextCapitalization.sentences,
                      style: TextStyle(color: colors.textPrimary, fontSize: 17),
                      decoration: InputDecoration(
                        hintText: 'Event title',
                        filled: true,
                        fillColor: colors.textPrimary.withValues(alpha: .045),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 18,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(20),
                          borderSide: BorderSide(
                            color: colors.textPrimary.withValues(alpha: .14),
                          ),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(20),
                          borderSide: BorderSide(
                            color: colors.textPrimary.withValues(alpha: .14),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 26),
                    const _SheetLabel('Schedule'),
                    const SizedBox(height: 10),
                    _SheetCard(
                      children: [
                        _PickerRow(
                          icon: CupertinoIcons.calendar,
                          label: 'Date',
                          value: formDateLabel(_date),
                          onTap: _pickDate,
                        ),
                        _PickerRow(
                          icon: CupertinoIcons.clock,
                          label: 'Start time',
                          value: _startTime.format(context),
                          enabled: !_isAllDay,
                          onTap: () => _pickTime(start: true),
                        ),
                        _PickerRow(
                          icon: CupertinoIcons.clock,
                          label: 'End time',
                          // Matches CalendarEventDraft.end, which rolls an
                          // end at or before the start into the next day.
                          value: _minutesOf(_endTime) <= _minutesOf(_startTime)
                              ? '${_endTime.format(context)} (next day)'
                              : _endTime.format(context),
                          enabled: !_isAllDay,
                          onTap: () => _pickTime(start: false),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 5,
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  'All-day event',
                                  style: TextStyle(
                                    color: colors.textPrimary,
                                    fontSize: 16,
                                  ),
                                ),
                              ),
                              AppSwitch(
                                value: _isAllDay,
                                onChanged: (value) => setState(() {
                                  _isAllDay = value;
                                  // An all-day event opens at midnight to
                                  // midnight: give it a real hour instead.
                                  if (!value &&
                                      _minutesOf(_startTime) == 0 &&
                                      _minutesOf(_endTime) == 0) {
                                    _startTime = const TimeOfDay(
                                      hour: 9,
                                      minute: 0,
                                    );
                                    _endTime = const TimeOfDay(
                                      hour: 10,
                                      minute: 0,
                                    );
                                  }
                                }),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 26),
                    const _SheetLabel('Repeat'),
                    const SizedBox(height: 10),
                    _SheetCard(
                      children: [
                        IosPullDownMenu<_RepeatOption>(
                          tooltip: 'Repeat',
                          onSelected: _chooseRepeat,
                          actions: [
                            for (final (option, label) in _repeatOptions)
                              IosMenuAction(
                                value: option,
                                label: label,
                                checked: option == _optionFor(_repeat),
                              ),
                          ],
                          // No onTap: the tap belongs to the menu button.
                          child: _PickerRow(
                            icon: CupertinoIcons.repeat,
                            label: 'Repeat',
                            trailingIcon:
                                CupertinoIcons.chevron_up_chevron_down,
                            value: switch (_optionFor(_repeat)) {
                              _RepeatOption.custom => 'Custom',
                              _RepeatOption.selectedDays => 'Selected days',
                              _ => _repeat.describe(),
                            },
                          ),
                        ),
                      ],
                    ),
                    // Long rules would be cut off in the row, so spell them out.
                    if (_optionFor(_repeat) == _RepeatOption.custom) ...[
                      const SizedBox(height: 10),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Text(
                          _repeat.describe(),
                          style: TextStyle(
                            color: colors.textSecondary,
                            fontSize: 15,
                          ),
                        ),
                      ),
                    ],
                    if (_optionFor(_repeat) == _RepeatOption.selectedDays) ...[
                      const SizedBox(height: 12),
                      _WeekdaySelector(
                        selected: _repeat.weekdays,
                        onChanged: (days) => setState(() {
                          _repeat = _repeat.copyWith(weekdays: days);
                          _recurrenceChanged = true;
                        }),
                      ),
                    ],
                    if (_canInvite)
                      InviteFriendsSection(
                        invited: widget.invited ?? const {},
                        selected: _inviteeUids,
                        onChanged: (uids) =>
                            setState(() => _inviteeUids = uids),
                      ),
                    const SizedBox(height: 26),
                    const _SheetLabel('Calendar'),
                    const SizedBox(height: 10),
                    _SheetCard(
                      children: [
                        _PickerRow(
                          icon: CupertinoIcons.calendar,
                          label: 'Calendar',
                          value: _loadingCalendars
                              ? 'Loading…'
                              : _selectedCalendar.name,
                          calendarColor: _calendarColor(
                            _selectedCalendar.colorHex,
                          ),
                          enabled: !_loadingCalendars,
                          onTap: _pickCalendar,
                        ),
                      ],
                    ),
                    if (widget.isEditing) ...[
                      const SizedBox(height: 18),
                      Center(
                        child: TextButton.icon(
                          onPressed: _delete,
                          style: TextButton.styleFrom(
                            foregroundColor: const Color(0xFFFF574D),
                            textStyle: const TextStyle(fontSize: 16),
                          ),
                          icon: const Icon(CupertinoIcons.delete),
                          label: const Text('Delete Event'),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SheetLabel extends StatelessWidget {
  const _SheetLabel(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Text(
    text,
    style: const TextStyle(
      color: Color(0xFFA9A7D8),
      fontSize: 13,
      fontWeight: FontWeight.w700,
    ),
  );
}

class _SheetCard extends StatelessWidget {
  const _SheetCard({required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) {
    final colors = context.vivordoColors;
    return Container(
      decoration: BoxDecoration(
        color: colors.textPrimary.withValues(alpha: .035),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: colors.textPrimary.withValues(alpha: .13)),
      ),
      child: Column(
        children: [
          for (var index = 0; index < children.length; index++) ...[
            children[index],
            if (index < children.length - 1)
              Divider(
                height: 1,
                indent: 16,
                endIndent: 16,
                color: colors.textPrimary.withValues(alpha: .09),
              ),
          ],
        ],
      ),
    );
  }
}

class _PickerRow extends StatelessWidget {
  const _PickerRow({
    required this.icon,
    required this.label,
    required this.value,
    this.onTap,
    this.enabled = true,
    this.calendarColor,
    this.trailingIcon = CupertinoIcons.chevron_right,
  });
  final IconData icon;
  final IconData trailingIcon;
  final String label;
  final String value;
  final VoidCallback? onTap;
  final bool enabled;
  final Color? calendarColor;

  @override
  Widget build(BuildContext context) {
    final colors = context.vivordoColors;
    return Opacity(
      opacity: enabled ? 1 : .42,
      child: InkWell(
        onTap: enabled ? onTap : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 17),
          child: Row(
            children: [
              Icon(icon, color: _purple, size: 23),
              const SizedBox(width: 16),
              SizedBox(
                width: 105,
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: colors.textPrimary, fontSize: 16),
                ),
              ),
              Expanded(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Flexible(
                      child: Text(
                        value,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.end,
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontSize: 15,
                        ),
                      ),
                    ),
                    if (calendarColor != null) ...[
                      const SizedBox(width: 9),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: calendarColor,
                          shape: BoxShape.circle,
                        ),
                        child: const SizedBox(width: 11, height: 11),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Icon(
                trailingIcon,
                color: colors.textSecondary,
                size: trailingIcon == CupertinoIcons.chevron_right ? 22 : 17,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Segmented<T> extends StatelessWidget {
  const _Segmented({
    required this.value,
    required this.choices,
    required this.onChanged,
  });
  final T value;
  final List<(T, String)> choices;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = context.vivordoColors;
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: colors.textPrimary.withValues(alpha: .035),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: colors.textPrimary.withValues(alpha: .13)),
      ),
      child: Row(
        children: [
          for (final choice in choices)
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => onChanged(choice.$1),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  decoration: BoxDecoration(
                    gradient: value == choice.$1
                        ? const LinearGradient(
                            colors: [Color(0xFF494AF5), Color(0xFF6546E7)],
                          )
                        : null,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    choice.$2,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: value == choice.$1
                          ? Colors.white
                          : colors.textSecondary,
                      fontSize: 13,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _WeekdaySelector extends StatelessWidget {
  const _WeekdaySelector({required this.selected, required this.onChanged});
  final Set<int> selected;
  final ValueChanged<Set<int>> onChanged;

  @override
  Widget build(BuildContext context) {
    const days = [
      (7, 'S'),
      (1, 'M'),
      (2, 'T'),
      (3, 'W'),
      (4, 'T'),
      (5, 'F'),
      (6, 'S'),
    ];
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        for (final day in days)
          InkWell(
            borderRadius: BorderRadius.circular(99),
            onTap: () {
              final updated = Set<int>.from(selected);
              if (updated.contains(day.$1)) {
                if (updated.length > 1) updated.remove(day.$1);
              } else {
                updated.add(day.$1);
              }
              onChanged(updated);
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              width: 38,
              height: 38,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: selected.contains(day.$1)
                    ? _purple
                    : Theme.of(context).colorScheme.surfaceContainerHighest,
                shape: BoxShape.circle,
              ),
              child: Text(
                day.$2,
                style: TextStyle(
                  color: selected.contains(day.$1)
                      ? Colors.white
                      : context.vivordoColors.textSecondary,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

Future<EventRepeat?> _showCustomRepeatSheet(
  BuildContext context, {
  required EventRepeat initial,
  required DateTime start,
}) => showAppleSheet<EventRepeat>(
  context,
  builder: (_) => _CustomRepeatSheet(initial: initial, start: start),
);

class _Grabber extends StatelessWidget {
  const _Grabber();

  @override
  Widget build(BuildContext context) => Container(
    width: 36,
    height: 5,
    margin: const EdgeInsets.only(top: 6, bottom: 4),
    decoration: BoxDecoration(
      color: context.vivordoColors.textSecondary.withValues(alpha: .35),
      borderRadius: BorderRadius.circular(3),
    ),
  );
}

class _CustomRepeatSheet extends StatefulWidget {
  const _CustomRepeatSheet({required this.initial, required this.start});
  final EventRepeat initial;
  final DateTime start;

  @override
  State<_CustomRepeatSheet> createState() => _CustomRepeatSheetState();
}

class _CustomRepeatSheetState extends State<_CustomRepeatSheet> {
  late EventRepeat _repeat =
      widget.initial.unit == RepeatUnit.week && widget.initial.weekdays.isEmpty
      ? widget.initial.copyWith(weekdays: {widget.start.weekday})
      : widget.initial;

  void _setUnit(RepeatUnit unit) => setState(() {
    _repeat = EventRepeat(
      unit: unit,
      interval: _repeat.interval,
      weekdays: unit == RepeatUnit.week ? {widget.start.weekday} : const {},
      until: _repeat.until,
    );
  });

  Future<void> _pickUntil() async {
    final value = await showVivordoDatePicker(
      context: context,
      initialDate: _repeat.until ?? widget.start.add(const Duration(days: 30)),
      firstDate: widget.start,
      lastDate: DateTime(2100),
      title: 'Ends on',
    );
    if (value != null) setState(() => _repeat = _repeat.copyWith(until: value));
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.vivordoColors;
    final interval = _repeat.interval;
    return AppleFormSheet(
      title: 'Custom repeat',
      onDone: () => Navigator.pop(context, _repeat),
      children: [
        const SizedBox(height: 8),
        const _SheetLabel('Every'),
        const SizedBox(height: 10),
        Row(
          children: [
            IconButton.filledTonal(
              tooltip: 'Fewer',
              onPressed: interval > 1
                  ? () => setState(
                      () => _repeat = _repeat.copyWith(interval: interval - 1),
                    )
                  : null,
              icon: const Icon(CupertinoIcons.minus),
            ),
            SizedBox(
              width: 44,
              child: Text(
                '$interval',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            IconButton.filledTonal(
              tooltip: 'More',
              onPressed: interval < 99
                  ? () => setState(
                      () => _repeat = _repeat.copyWith(interval: interval + 1),
                    )
                  : null,
              icon: const Icon(CupertinoIcons.add),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _Segmented(
          value: _repeat.unit!,
          choices: [
            for (final unit in RepeatUnit.values)
              (
                unit,
                '${unit.name[0].toUpperCase()}${unit.name.substring(1)}${interval == 1 ? '' : 's'}',
              ),
          ],
          onChanged: _setUnit,
        ),
        if (_repeat.unit == RepeatUnit.week) ...[
          const SizedBox(height: 20),
          const _SheetLabel('On'),
          const SizedBox(height: 10),
          _WeekdaySelector(
            selected: _repeat.weekdays,
            onChanged: (days) =>
                setState(() => _repeat = _repeat.copyWith(weekdays: days)),
          ),
        ],
        const SizedBox(height: 20),
        const _SheetLabel('Ends'),
        const SizedBox(height: 10),
        _Segmented(
          value: _repeat.until != null,
          choices: const [(false, 'Never'), (true, 'On date')],
          onChanged: (onDate) {
            if (onDate) {
              _pickUntil();
            } else {
              setState(() => _repeat = _repeat.copyWith(clearUntil: true));
            }
          },
        ),
        if (_repeat.until != null) ...[
          const SizedBox(height: 10),
          _SheetCard(
            children: [
              _PickerRow(
                icon: CupertinoIcons.calendar_badge_minus,
                label: 'End date',
                value: DateFormat('MMM d, y').format(_repeat.until!),
                onTap: _pickUntil,
              ),
            ],
          ),
        ],
        const SizedBox(height: 18),
        Text(
          _repeat.describe(),
          style: TextStyle(color: colors.textSecondary, fontSize: 15),
        ),
      ],
    );
  }
}

/// Circle friends to invite to a new event. Hidden until there are friends.
class InviteFriendsSection extends StatefulWidget {
  const InviteFriendsSection({
    super.key,
    required this.selected,
    required this.onChanged,
    this.invited = const {},
    this.friends,
    this.whenEmpty = const SizedBox.shrink(),
  });

  /// Shown instead when you have no Circle friends.
  final Widget whenEmpty;

  /// Already invited, by uid with their name: listed, not offered again.
  final Map<String, String> invited;
  final List<String> selected;
  final ValueChanged<List<String>> onChanged;

  /// For tests; Circle's friends list otherwise.
  final Stream<List<CircleProfile>>? friends;

  @override
  State<InviteFriendsSection> createState() => _InviteFriendsSectionState();
}

class _InviteFriendsSectionState extends State<InviteFriendsSection> {
  late final Stream<List<CircleProfile>> _friends =
      widget.friends ??
      (Firebase
              .apps
              .isEmpty // tests
          ? Stream.value(const [])
          : CircleProfileService.watchFriends());

  final _search = TextEditingController();

  /// At most this many matches show under the search field.
  static const _maxMatches = 5;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _add(String uid) {
    widget.onChanged([...widget.selected, uid]);
    _search.clear();
  }

  void _remove(String uid) => widget.onChanged([
    for (final id in widget.selected)
      if (id != uid) id,
  ]);

  @override
  Widget build(BuildContext context) {
    final colors = context.vivordoColors;
    return StreamBuilder<List<CircleProfile>>(
      stream: _friends,
      builder: (context, snapshot) {
        final friends = [...?snapshot.data]
          ..sort((a, b) => a.username.compareTo(b.username));
        if (friends.isEmpty) return widget.whenEmpty;
        final chosen = [
          for (final friend in friends)
            if (widget.selected.contains(friend.uid)) friend,
        ];
        return ValueListenableBuilder<TextEditingValue>(
          valueListenable: _search,
          builder: (context, value, _) {
            final query = value.text.trim().toLowerCase();
            final matches = query.isEmpty
                ? const <CircleProfile>[]
                : [
                    for (final friend in friends)
                      if (!widget.selected.contains(friend.uid) &&
                          !widget.invited.containsKey(friend.uid) &&
                          friend.username.toLowerCase().contains(query))
                        friend,
                  ].take(_maxMatches).toList();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 26),
                Row(
                  children: [
                    const Expanded(child: _SheetLabel('Invite friends')),
                    if (widget.selected.isNotEmpty)
                      Text(
                        '${widget.selected.length} selected',
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontSize: 13,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                if (widget.invited.isNotEmpty) ...[
                  Text(
                    'Already invited: ${widget.invited.values.join(', ')}',
                    style: TextStyle(color: colors.textSecondary, fontSize: 14),
                  ),
                  const SizedBox(height: 10),
                ],
                if (chosen.isNotEmpty) ...[
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final friend in chosen)
                        _FriendChip(
                          friend: friend,
                          onRemove: () => _remove(friend.uid),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                ],
                TextField(
                  controller: _search,
                  textInputAction: TextInputAction.search,
                  // Usernames aren't words: autocorrect turned "ro" into "to".
                  autocorrect: false,
                  enableSuggestions: false,
                  style: TextStyle(color: colors.textPrimary, fontSize: 16),
                  decoration: InputDecoration(
                    hintText: 'Search your Circle',
                    prefixIcon: Icon(
                      CupertinoIcons.search,
                      color: colors.textSecondary,
                      size: 20,
                    ),
                    filled: true,
                    fillColor: colors.textPrimary.withValues(alpha: .045),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 14,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(20),
                      borderSide: BorderSide(
                        color: colors.textPrimary.withValues(alpha: .14),
                      ),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(20),
                      borderSide: BorderSide(
                        color: colors.textPrimary.withValues(alpha: .14),
                      ),
                    ),
                  ),
                ),
                if (query.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  if (matches.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(
                        'No friends match “${value.text.trim()}”.',
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontSize: 15,
                        ),
                      ),
                    )
                  else
                    _SheetCard(
                      children: [
                        for (final friend in matches)
                          _FriendRow(
                            friend: friend,
                            selected: false,
                            onTap: () => _add(friend.uid),
                          ),
                      ],
                    ),
                ],
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    'Friends get the title and time in Vivordo, never your '
                    'calendar or health data.',
                    style: TextStyle(color: colors.textSecondary, fontSize: 13),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}

/// A chosen friend; tapping it takes them off the invite.
class _FriendChip extends StatelessWidget {
  const _FriendChip({required this.friend, required this.onRemove});

  final CircleProfile friend;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final colors = context.vivordoColors;
    return Semantics(
      button: true,
      label: 'Remove ${friend.username}',
      excludeSemantics: true,
      child: InkWell(
        onTap: onRemove,
        borderRadius: BorderRadius.circular(99),
        child: Container(
          constraints: const BoxConstraints(minHeight: 36),
          padding: const EdgeInsets.fromLTRB(4, 4, 10, 4),
          decoration: BoxDecoration(
            color: _purple.withValues(alpha: .14),
            borderRadius: BorderRadius.circular(99),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              CirclePersonAvatar(
                name: friend.username,
                uid: friend.uid,
                size: 28,
                photoUrl: friend.photoUrl,
              ),
              const SizedBox(width: 8),
              Text(
                friend.username,
                style: TextStyle(color: colors.textPrimary, fontSize: 15),
              ),
              const SizedBox(width: 6),
              Icon(CupertinoIcons.xmark, size: 13, color: colors.textSecondary),
            ],
          ),
        ),
      ),
    );
  }
}

class _FriendRow extends StatelessWidget {
  const _FriendRow({
    required this.friend,
    required this.selected,
    required this.onTap,
  });

  final CircleProfile friend;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.vivordoColors;
    return Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              CirclePersonAvatar(
                name: friend.username,
                uid: friend.uid,
                size: 34,
                photoUrl: friend.photoUrl,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  friend.username,
                  style: TextStyle(color: colors.textPrimary, fontSize: 16),
                ),
              ),
              Icon(
                selected
                    ? CupertinoIcons.checkmark_circle_fill
                    : CupertinoIcons.circle,
                color: selected
                    ? _purple
                    : colors.textSecondary.withValues(alpha: .5),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
