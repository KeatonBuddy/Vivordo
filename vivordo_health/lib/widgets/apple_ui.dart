import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart' show VelocityTracker;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../theme/vivordo_theme.dart';
import 'duo_layout.dart';

/// Apple-style building blocks shared across the app: alerts, action sheets,
/// toasts, form and info sheets, and small controls. Use these instead of
/// Material's AlertDialog, ListTile sheets, raw SnackBars and checkboxes.

const appleRed = Color(0xFFFF3B30);
const _purple = Color(0xFF534AB7);

/// Vivordo's purple for text buttons and checkmarks, lighter in dark mode.
Color appleTint(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? const Color(0xFFAFA9EC)
    : _purple;

// ── Alerts ───────────────────────────────────────────────────────────────────

class AppleAlertButton {
  const AppleAlertButton(
    this.label, {
    required this.onPressed,
    this.destructive = false,
    this.bold = false,
  });

  final String label;

  /// Null shows the button disabled.
  final VoidCallback? onPressed;
  final bool destructive;
  final bool bold;
}

/// An iOS alert: centred title and message, optional [content] (a field or a
/// short list), and buttons side by side when there are two, stacked
/// otherwise. Use [showAppleAlert] or [confirmAction] unless the alert needs
/// its own state (wrap this in a StatefulBuilder then).
class AppleAlert extends StatelessWidget {
  const AppleAlert({
    super.key,
    required this.title,
    this.message,
    this.content,
    required this.buttons,
    this.maxWidth = 290,
  });

  final String title;
  final String? message;
  final Widget? content;
  final List<AppleAlertButton> buttons;

  /// iOS's alert width; wider for an alert with a lot to say.
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final colors = context.vivordoColors;
    final divider = colors.textSecondary.withValues(alpha: .28);
    TextStyle labelStyle(AppleAlertButton b) => TextStyle(
      fontSize: 17,
      fontWeight: b.bold ? FontWeight.w600 : FontWeight.w400,
    );
    Widget button(AppleAlertButton b) => InkWell(
      onTap: b.onPressed,
      child: Container(
        constraints: const BoxConstraints(minHeight: 46),
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 11),
        child: Text(
          b.label,
          textAlign: TextAlign.center,
          style: labelStyle(b).copyWith(
            color: b.onPressed == null
                ? colors.textSecondary.withValues(alpha: .5)
                : b.destructive
                ? appleRed
                : appleTint(context),
          ),
        ),
      ),
    );

    return Dialog(
      backgroundColor: colors.card,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 50),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Scrolls at large text sizes; the buttons stay in view.
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(18, 20, 18, 16),
                child: Column(
                  children: [
                    Text(
                      title,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                        color: colors.textPrimary,
                      ),
                    ),
                    if (message != null) ...[
                      const SizedBox(height: 5),
                      Text(
                        message!,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.35,
                          color: colors.textSecondary,
                        ),
                      ),
                    ],
                    if (content != null) ...[
                      const SizedBox(height: 12),
                      content!,
                    ],
                  ],
                ),
              ),
            ),
            Divider(height: .5, thickness: .5, color: divider),
            LayoutBuilder(
              builder: (context, constraints) {
                // Side by side only when both labels fit on one line, as
                // iOS does; otherwise stacked, the first (cancel) button at
                // the bottom.
                // With room to spare, so a label never runs to the edges.
                final half = (constraints.maxWidth - .5) / 2 - 32;
                // Measured in the dialog's own text style, as drawn.
                final base = DefaultTextStyle.of(context).style;
                bool fits(AppleAlertButton b) => !(TextPainter(
                  text: TextSpan(
                    text: b.label,
                    style: base.merge(labelStyle(b)),
                  ),
                  maxLines: 1,
                  textDirection: Directionality.of(context),
                  textScaler: MediaQuery.textScalerOf(context),
                )..layout(maxWidth: half)).didExceedMaxLines;
                if (buttons.length == 2 && buttons.every(fits)) {
                  return IntrinsicHeight(
                    child: Row(
                      children: [
                        Expanded(child: button(buttons[0])),
                        VerticalDivider(
                          width: .5,
                          thickness: .5,
                          color: divider,
                        ),
                        Expanded(child: button(buttons[1])),
                      ],
                    ),
                  );
                }
                final stacked = buttons.length == 2
                    ? buttons.reversed.toList()
                    : buttons;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < stacked.length; i++) ...[
                      if (i > 0)
                        Divider(height: .5, thickness: .5, color: divider),
                      button(stacked[i]),
                    ],
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class AppleAlertAction<T> {
  const AppleAlertAction(
    this.label,
    this.value, {
    this.destructive = false,
    this.bold = false,
  });

  final String label;
  final T value;
  final bool destructive;
  final bool bold;
}

/// Shows an [AppleAlert] whose buttons close it with their value.
Future<T?> showAppleAlert<T>(
  BuildContext context, {
  required String title,
  String? message,
  Widget? content,
  required List<AppleAlertAction<T>> actions,
}) => showDialog<T>(
  context: context,
  anchorPoint: duoTrailingHalf,
  // An iOS alert stays until a button is tapped.
  barrierDismissible: false,
  builder: (dialogContext) => AppleAlert(
    title: title,
    message: message,
    content: content,
    buttons: [
      for (final action in actions)
        AppleAlertButton(
          action.label,
          destructive: action.destructive,
          bold: action.bold,
          onPressed: () => Navigator.pop(dialogContext, action.value),
        ),
    ],
  ),
);

/// Cancel / [confirmLabel] alert; true only when confirmed.
Future<bool> confirmAction(
  BuildContext context, {
  required String title,
  String? message,
  required String confirmLabel,
  String cancelLabel = 'Cancel',
  bool destructive = true,
}) async =>
    await showAppleAlert<bool>(
      context,
      title: title,
      message: message,
      actions: [
        // iOS bolds the likely choice: the action, or Cancel when the
        // action is destructive.
        AppleAlertAction(cancelLabel, false, bold: destructive),
        AppleAlertAction(
          confirmLabel,
          true,
          destructive: destructive,
          bold: !destructive,
        ),
      ],
    ) ??
    false;

/// A plain text field sized for an [AppleAlert].
class AppleAlertField extends StatelessWidget {
  const AppleAlertField({
    super.key,
    required this.controller,
    this.placeholder,
    this.obscureText = false,
    this.autofocus = true,
    this.enabled = true,
    this.keyboardType,
    this.autofillHints,
    this.onChanged,
  });

  final TextEditingController controller;
  final String? placeholder;
  final bool obscureText;
  final Iterable<String>? autofillHints;
  final bool autofocus;
  final bool enabled;
  final TextInputType? keyboardType;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = context.vivordoColors;
    return TextField(
      controller: controller,
      autofocus: autofocus,
      enabled: enabled,
      obscureText: obscureText,
      keyboardType: keyboardType,
      autofillHints: autofillHints,
      onChanged: onChanged,
      style: TextStyle(fontSize: 15, color: colors.textPrimary),
      decoration: InputDecoration(
        isDense: true,
        hintText: placeholder,
        filled: true,
        fillColor: colors.input,
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        border: _fieldBorder(colors.border),
        enabledBorder: _fieldBorder(colors.border),
        disabledBorder: _fieldBorder(colors.border),
        focusedBorder: _fieldBorder(appleTint(context)),
      ),
    );
  }

  static OutlineInputBorder _fieldBorder(Color color) => OutlineInputBorder(
    borderRadius: BorderRadius.circular(8),
    borderSide: BorderSide(color: color, width: .5),
  );
}

// ── Action sheets ────────────────────────────────────────────────────────────

class AppleSheetAction<T> {
  const AppleSheetAction(
    this.label,
    this.value, {
    this.destructive = false,
    this.selected = false,
  });

  final String label;
  final T value;
  final bool destructive;

  /// Shown bold, the way iOS marks the current choice.
  final bool selected;
}

/// An iOS action sheet in Vivordo purple, with a separate Cancel button.
Future<T?> showAppleActionSheet<T>(
  BuildContext context, {
  String? title,
  String? message,
  required List<AppleSheetAction<T>> actions,
  String cancelLabel = 'Cancel',
}) => showCupertinoModalPopup<T>(
  context: context,
  anchorPoint: duoTrailingHalf,
  builder: (sheetContext) => CupertinoTheme(
    data: CupertinoThemeData(
      brightness: Theme.of(context).brightness,
      primaryColor: appleTint(context),
    ),
    child: CupertinoActionSheet(
      title: title == null ? null : Text(title),
      message: message == null ? null : Text(message),
      actions: [
        for (final action in actions)
          CupertinoActionSheetAction(
            isDestructiveAction: action.destructive,
            isDefaultAction: action.selected,
            onPressed: () => Navigator.pop(sheetContext, action.value),
            child: Text(action.label),
          ),
      ],
      cancelButton: CupertinoActionSheetAction(
        onPressed: () => Navigator.pop(sheetContext),
        child: Text(cancelLabel),
      ),
    ),
  ),
);

// ── Toasts ───────────────────────────────────────────────────────────────────

enum ToastKind { info, success, offline, error }

/// A short floating capsule message. Error toasts say what failed in plain
/// words; never pass raw exception text (log it with debugPrint instead).
/// From a sheet or dialog it shows above it, and returns null.
ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? showToast(
  BuildContext context,
  String message, {
  ToastKind kind = ToastKind.info,
  IconData? icon,
  String? actionLabel,
  VoidCallback? onAction,
  Duration? duration,
}) {
  // The capsule is dark in light mode and light in dark mode.
  final onDark = Theme.of(context).brightness == Brightness.light;
  final (defaultIcon, iconColor) = switch (kind) {
    ToastKind.success => (
      CupertinoIcons.check_mark_circled,
      onDark ? const Color(0xFF5DCAA5) : const Color(0xFF0F6E56),
    ),
    ToastKind.offline => (
      CupertinoIcons.cloud,
      onDark ? const Color(0xFFAFA9EC) : _purple,
    ),
    ToastKind.error => (
      CupertinoIcons.exclamationmark_circle,
      onDark ? const Color(0xFFF09595) : const Color(0xFFA32D2D),
    ),
    ToastKind.info => (null, Colors.transparent),
  };
  final shownIcon = icon ?? defaultIcon;
  // Felt as well as seen, the way iOS marks an outcome.
  switch (kind) {
    case ToastKind.success:
      HapticFeedback.successNotification();
    case ToastKind.error:
      HapticFeedback.errorNotification();
    case ToastKind.offline:
      HapticFeedback.warningNotification();
    case ToastKind.info:
  }
  final snackBar = SnackBar(
    // A toast with a button (Undo) gets longer, and with VoiceOver on it
    // stays until it's used or dismissed: reaching it takes time.
    duration:
        duration ??
        Duration(
          seconds: actionLabel != null
              ? 8
              : kind == ToastKind.error
              ? 5
              : 3,
        ),
    persist: actionLabel != null && MediaQuery.accessibleNavigationOf(context),
    content: Row(
      children: [
        if (shownIcon != null) ...[
          Icon(shownIcon, size: 19, color: iconColor),
          const SizedBox(width: 10),
        ],
        Expanded(child: Text(message)),
      ],
    ),
    action: actionLabel == null
        ? null
        : SnackBarAction(label: actionLabel, onPressed: onAction ?? () {}),
  );
  // The page's Scaffold draws its toasts under a sheet or dialog.
  if (ModalRoute.of(context) is PopupRoute) {
    _OverlayToast.show(context, snackBar);
    return null;
  }
  return (ScaffoldMessenger.of(
    context,
  )..hideCurrentSnackBar()).showSnackBar(snackBar);
}

/// A toast in the root overlay, above every route; one at a time.
class _OverlayToast extends StatefulWidget {
  const _OverlayToast({required this.snackBar, required this.onDone});

  final SnackBar snackBar;
  final VoidCallback onDone;

  static OverlayEntry? _current;

  static void show(BuildContext context, SnackBar snackBar) {
    _current?.remove();
    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => _OverlayToast(
        snackBar: snackBar,
        onDone: () {
          entry.remove();
          if (_current == entry) _current = null;
        },
      ),
    );
    _current = entry;
    Overlay.of(context, rootOverlay: true).insert(entry);
  }

  @override
  State<_OverlayToast> createState() => _OverlayToastState();
}

class _OverlayToastState extends State<_OverlayToast>
    with SingleTickerProviderStateMixin {
  late final _animation = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 250),
  )..forward();
  late final Timer _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(widget.snackBar.duration, () async {
      await _animation.reverse();
      if (mounted) widget.onDone();
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    _animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.bottomCenter,
    child: Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      // Its own messenger, so the toast's Undo or swipe can't close one
      // on the page.
      child: ScaffoldMessenger(
        child: widget.snackBar.withAnimation(_animation),
      ),
    ),
  );
}

// ── Sheets ───────────────────────────────────────────────────────────────────

/// iOS raises sheets in dark mode: a shade lighter than the page, with the
/// sheet's own cards and fields lighter again. Light mode is unchanged.
VivordoColors raisedColors(BuildContext context) {
  final colors = context.vivordoColors;
  if (Theme.of(context).brightness == Brightness.light) return colors;
  Color lift(Color color) =>
      Color.alphaBlend(Colors.white.withValues(alpha: .07), color);
  return colors.copyWith(
    page: colors.card,
    card: lift(colors.card),
    cardMuted: lift(colors.cardMuted),
    input: lift(colors.input),
    border: lift(colors.border),
  );
}

/// Gives [child] the [raisedColors], for the body of a sheet.
class RaisedSheetTheme extends StatelessWidget {
  const RaisedSheetTheme({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Theme(
      data: theme.copyWith(extensions: [raisedColors(context)]),
      child: child,
    );
  }
}

/// A modal sheet with a grabber and rounded top corners on the raised page colour.
Future<T?> showAppleSheet<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  bool isDismissible = true,
}) => showModalBottomSheet<T>(
  context: context,
  anchorPoint: duoTrailingHalf,
  // Above the tab bar and the Vivordo AI bubble, like an iOS sheet.
  useRootNavigator: true,
  isScrollControlled: true,
  useSafeArea: true,
  isDismissible: isDismissible,
  enableDrag: isDismissible,
  backgroundColor: raisedColors(context).page,
  shape: const RoundedRectangleBorder(
    borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
  ),
  builder: (sheetContext) => RaisedSheetTheme(
    child: Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.viewInsetsOf(sheetContext).bottom,
      ),
      child: Builder(builder: builder),
    ),
  ),
);

/// Closes a bottom sheet the way iOS does. Flutter's sheet only closes when
/// dragged past half its height or flicked hard, so it springs back from a
/// normal swipe; here a pull of a quarter of its height, or a quicker flick,
/// closes it. A sheet whose content scrolls doesn't move at all (the scroll
/// view takes the drag), so it also closes when its content is pulled down
/// past the top. It wraps the whole app (MaterialApp.builder, with
/// [observer] on the navigator), so it covers every sheet that can be swiped
/// away (isDismissible and enableDrag), however it was opened, and only
/// sheets: a full-screen page pulled down stays put. Not while typing, so a
/// pull in a form doesn't throw away what's being written.
class PullDownToCloseSheets extends StatefulWidget {
  const PullDownToCloseSheets({super.key, required this.child});

  final Widget child;

  /// Knows the top route of the app's navigator, so a touch can be matched
  /// to the sheet it lands on.
  static final observer = _TopRouteObserver();

  @override
  State<PullDownToCloseSheets> createState() => _PullDownToCloseSheetsState();
}

class _TopRouteObserver extends NavigatorObserver {
  Route<dynamic>? top;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      top = route;

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      top = previousRoute;

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route == top) top = previousRoute;
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (oldRoute == top) top = newRoute;
  }
}

class _PullDownToCloseSheetsState extends State<PullDownToCloseSheets> {
  ModalBottomSheetRoute<dynamic>? _sheet;
  int? _pointer;
  VelocityTracker? _velocity;

  static bool _swipeable(Route<dynamic>? route) =>
      route is ModalBottomSheetRoute &&
      route.isCurrent &&
      route.isDismissible &&
      route.enableDrag &&
      FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<EditableText>() ==
          null;

  void _close(ModalBottomSheetRoute<dynamic> sheet) {
    // isCurrent turns false once popped, so one swipe closes one sheet.
    // maybePop, so a sheet with unsaved edits (DiscardChangesGuard) asks.
    if (sheet.isCurrent) sheet.navigator?.maybePop();
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (event) {
      if (_pointer != null) return;
      final top = PullDownToCloseSheets.observer.top;
      _sheet = _swipeable(top) ? top as ModalBottomSheetRoute : null;
      _pointer = event.pointer;
      _velocity = VelocityTracker.withKind(event.kind)
        ..addPosition(event.timeStamp, event.position);
    },
    onPointerMove: (event) {
      if (event.pointer == _pointer) {
        _velocity?.addPosition(event.timeStamp, event.position);
      }
    },
    onPointerUp: (event) {
      if (event.pointer != _pointer) return;
      final sheet = _sheet;
      final speed = _velocity?.getVelocity().pixelsPerSecond.dy ?? 0;
      _sheet = _pointer = _velocity = null;
      if (sheet == null || !_swipeable(sheet)) return;
      // How far the sheet itself was dragged down (content scrolling
      // doesn't move it).
      final pulled = 1 - (sheet.animation?.value ?? 1);
      if (pulled > .25 || (pulled > .05 && speed > 300)) {
        // After the sheet's own drag end, which would spring it back.
        scheduleMicrotask(() => _close(sheet));
      }
    },
    onPointerCancel: (event) {
      if (event.pointer == _pointer) _sheet = _pointer = _velocity = null;
    },
    child: NotificationListener<ScrollUpdateNotification>(
      onNotification: (update) {
        final source = update.context;
        // iOS lets the content bounce past the top while it's dragged.
        if (source != null &&
            update.dragDetails != null &&
            update.metrics.axis == Axis.vertical &&
            update.metrics.pixels < -60) {
          final route = ModalRoute.of(source);
          if (route is ModalBottomSheetRoute && _swipeable(route)) {
            _close(route);
          }
        }
        return false;
      },
      child: widget.child,
    ),
  );
}

/// Keeps a sheet with unsaved edits open, as iOS does: closing it any way
/// (the close button, tapping outside, swiping down) asks "Discard
/// Changes?" first. While [dirty] the sheet no longer follows a swipe, so
/// Flutter's own drag can't close it without asking.
class DiscardChangesGuard extends StatefulWidget {
  const DiscardChangesGuard({
    super.key,
    required this.dirty,
    required this.child,
  });

  final bool dirty;
  final Widget child;

  @override
  State<DiscardChangesGuard> createState() => _DiscardChangesGuardState();
}

class _DiscardChangesGuardState extends State<DiscardChangesGuard> {
  bool _asking = false;
  double _pulled = 0;

  Future<void> _confirm() async {
    if (_asking) return;
    _asking = true;
    final discard = await showAppleActionSheet<bool>(
      context,
      actions: const [
        AppleSheetAction('Discard Changes', true, destructive: true),
      ],
      cancelLabel: 'Keep Editing',
    );
    _asking = false;
    if (discard == true && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !widget.dirty,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) unawaited(_confirm());
    },
    // Always here, with no handlers while clean, so the form below keeps
    // its state when it becomes dirty.
    child: GestureDetector(
      onVerticalDragStart: widget.dirty ? (_) => _pulled = 0 : null,
      onVerticalDragUpdate: widget.dirty
          ? (details) => _pulled += details.delta.dy
          : null,
      onVerticalDragEnd: widget.dirty
          ? (details) {
              if (_pulled > 40 || (details.primaryVelocity ?? 0) > 300) {
                unawaited(Navigator.maybePop(context));
              }
            }
          : null,
      child: widget.child,
    ),
  );
}

/// The handle at the top of a sheet.
class AppleGrabber extends StatelessWidget {
  const AppleGrabber({super.key});

  @override
  Widget build(BuildContext context) => Center(
    child: Container(
      width: 36,
      height: 5,
      margin: const EdgeInsets.only(top: 6, bottom: 4),
      decoration: BoxDecoration(
        color: context.vivordoColors.textSecondary.withValues(alpha: .35),
        borderRadius: BorderRadius.circular(3),
      ),
    ),
  );
}

/// A sheet's top bar: Cancel on the left, [title] centred, [doneLabel] on
/// the right (disabled while [onDone] is null), as in iOS form sheets.
class AppleSheetBar extends StatelessWidget {
  const AppleSheetBar({
    super.key,
    required this.title,
    required this.doneLabel,
    required this.onDone,
  });

  final Widget title;
  final String doneLabel;
  final VoidCallback? onDone;

  @override
  Widget build(BuildContext context) {
    final colors = context.vivordoColors;
    return SizedBox(
      height: 52,
      child: Row(
        children: [
          CupertinoButton(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            onPressed: () => Navigator.maybePop(context),
            child: Text(
              'Cancel',
              style: TextStyle(fontSize: 17, color: appleTint(context)),
            ),
          ),
          Expanded(
            child: DefaultTextStyle.merge(
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 17,
                fontWeight: FontWeight.w600,
              ),
              child: title,
            ),
          ),
          CupertinoButton(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            onPressed: onDone,
            child: Text(
              doneLabel,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w600,
                color: onDone == null
                    ? colors.textSecondary.withValues(alpha: .5)
                    : appleTint(context),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The body of a form sheet: Cancel · title · [doneLabel] across the top,
/// then [children] (usually [AppleFormGroup]s) on the page colour.
class AppleFormSheet extends StatelessWidget {
  const AppleFormSheet({
    super.key,
    required this.title,
    required this.children,
    this.doneLabel = 'Done',
    this.onDone,
    this.onCancel,
    this.busy = false,
  });

  final String title;
  final List<Widget> children;
  final String doneLabel;

  /// Null shows Done disabled.
  final VoidCallback? onDone;

  /// Defaults to closing the sheet.
  final VoidCallback? onCancel;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final colors = context.vivordoColors;
    final tint = appleTint(context);
    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const AppleGrabber(),
          SizedBox(
            height: 48,
            child: Row(
              children: [
                CupertinoButton(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  onPressed: busy
                      ? null
                      : onCancel ?? () => Navigator.maybePop(context),
                  child: Text(
                    'Cancel',
                    style: TextStyle(fontSize: 17, color: tint),
                  ),
                ),
                Expanded(
                  child: Text(
                    title,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                      color: colors.textPrimary,
                    ),
                  ),
                ),
                CupertinoButton(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  onPressed: busy ? null : onDone,
                  child: busy
                      ? const CupertinoActivityIndicator()
                      : Text(
                          doneLabel,
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                            color: onDone == null
                                ? colors.textSecondary.withValues(alpha: .5)
                                : tint,
                          ),
                        ),
                ),
              ],
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// An inset grouped section: optional small caps [header], rounded rows with
/// hairlines between them, optional [footer] note.
class AppleFormGroup extends StatelessWidget {
  const AppleFormGroup({
    super.key,
    this.header,
    this.footer,
    required this.children,
  });

  final String? header;
  final String? footer;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final colors = context.vivordoColors;
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (header != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
              child: Text(
                header!,
                style: TextStyle(fontSize: 13, color: colors.textSecondary),
              ),
            ),
          Container(
            decoration: BoxDecoration(
              color: colors.card,
              borderRadius: BorderRadius.circular(12),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (var i = 0; i < children.length; i++) ...[
                  if (i > 0)
                    Divider(
                      height: .5,
                      thickness: .5,
                      indent: 16,
                      color: colors.border,
                    ),
                  children[i],
                ],
              ],
            ),
          ),
          if (footer != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 14, 0),
              child: Text(
                footer!,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.35,
                  color: colors.textSecondary,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A row in an [AppleFormGroup]: [label] on the left, [trailing] (a value,
/// switch or checkmark) on the right; tappable when [onTap] is set.
class AppleFormRow extends StatelessWidget {
  const AppleFormRow({
    super.key,
    required this.label,
    this.trailing,
    this.value,
    this.onTap,
    this.chevron = false,
    this.destructive = false,
    this.leading,
  });

  final String label;
  final Widget? trailing;

  /// Shorthand for a secondary-text [trailing].
  final String? value;
  final VoidCallback? onTap;
  final bool chevron;
  final bool destructive;
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    final colors = context.vivordoColors;
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 46),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            children: [
              if (leading != null) ...[leading!, const SizedBox(width: 12)],
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 16,
                    color: destructive ? appleRed : colors.textPrimary,
                  ),
                ),
              ),
              if (value != null)
                Flexible(
                  // Fills its share of the row so the value sits on the right.
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: Text(
                      value!,
                      textAlign: TextAlign.right,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        color: colors.textSecondary,
                      ),
                    ),
                  ),
                ),
              if (trailing != null) ...[const SizedBox(width: 8), trailing!],
              if (chevron) ...[
                const SizedBox(width: 6),
                Icon(
                  CupertinoIcons.chevron_right,
                  size: 15,
                  color: colors.textSecondary.withValues(alpha: .6),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// A text entry row in an [AppleFormGroup]: [label] left, borderless field
/// right-aligned (or full width when [label] is null).
class AppleFormTextRow extends StatelessWidget {
  const AppleFormTextRow({
    super.key,
    this.label,
    required this.controller,
    this.placeholder,
    this.keyboardType,
    this.obscureText = false,
    this.autofocus = false,
    this.maxLines = 1,
    this.enabled = true,
    this.onChanged,
    this.textCapitalization = TextCapitalization.none,
  });

  final String? label;
  final TextEditingController controller;
  final String? placeholder;
  final TextInputType? keyboardType;
  final bool obscureText;
  final bool autofocus;
  final int maxLines;
  final bool enabled;
  final ValueChanged<String>? onChanged;
  final TextCapitalization textCapitalization;

  @override
  Widget build(BuildContext context) {
    final colors = context.vivordoColors;
    final field = TextField(
      controller: controller,
      autofocus: autofocus,
      enabled: enabled,
      obscureText: obscureText,
      keyboardType: keyboardType,
      maxLines: maxLines,
      minLines: 1,
      onChanged: onChanged,
      textCapitalization: textCapitalization,
      textAlign: label == null ? TextAlign.start : TextAlign.end,
      style: TextStyle(fontSize: 16, color: colors.textPrimary),
      decoration: InputDecoration(
        isDense: true,
        filled: false,
        hintText: placeholder,
        hintStyle: TextStyle(color: colors.textSecondary.withValues(alpha: .7)),
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        disabledBorder: InputBorder.none,
        contentPadding: EdgeInsets.zero,
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      child: label == null
          ? field
          : Row(
              children: [
                Text(
                  label!,
                  style: TextStyle(fontSize: 16, color: colors.textPrimary),
                ),
                const SizedBox(width: 16),
                Expanded(child: field),
              ],
            ),
    );
  }
}

/// A rounded value chip for a form row, like iOS date and time buttons.
class AppleValuePill extends StatelessWidget {
  const AppleValuePill(this.text, {super.key, this.active = false});

  final String text;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final colors = context.vivordoColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: active
            ? appleTint(context).withValues(alpha: .14)
            : colors.input,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 15,
          color: active ? appleTint(context) : colors.textPrimary,
        ),
      ),
    );
  }
}

class AppleInfoItem {
  const AppleInfoItem(this.title, this.detail, {this.icon});

  final String title;
  final String detail;
  final IconData? icon;
}

/// An explainer sheet: icon tile, title, one-line summary, inset rows, and a
/// single button. For longer copy pass [body] instead of [items].
Future<void> showInfoSheet(
  BuildContext context, {
  required IconData icon,
  required String title,
  String? summary,
  List<AppleInfoItem> items = const [],
  Widget? body,
  String buttonLabel = 'Got it',
}) => showAppleSheet<void>(
  context,
  builder: (sheetContext) {
    final colors = sheetContext.vivordoColors;
    final tint = appleTint(sheetContext);
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const AppleGrabber(),
            const SizedBox(height: 10),
            Center(
              child: Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: tint.withValues(alpha: .14),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: tint, size: 26),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w700,
                color: colors.textPrimary,
              ),
            ),
            if (summary != null) ...[
              const SizedBox(height: 6),
              Text(
                summary,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 15,
                  height: 1.4,
                  color: colors.textSecondary,
                ),
              ),
            ],
            const SizedBox(height: 16),
            if (items.isNotEmpty)
              AppleFormGroup(
                children: [
                  for (final item in items)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 11,
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (item.icon != null) ...[
                            Icon(item.icon, size: 20, color: tint),
                            const SizedBox(width: 12),
                          ],
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  item.title,
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                    color: colors.textPrimary,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  item.detail,
                                  style: TextStyle(
                                    fontSize: 13,
                                    height: 1.35,
                                    color: colors.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ?body,
            const SizedBox(height: 4),
            FilledButton(
              onPressed: () => Navigator.pop(sheetContext),
              style: FilledButton.styleFrom(
                backgroundColor: _purple,
                foregroundColor: Colors.white,
                minimumSize: const Size.fromHeight(48),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: Text(
                buttonLabel,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  },
);

// ── Controls ─────────────────────────────────────────────────────────────────

/// The app's switch: iOS style on iPhone, Vivordo purple when on.
class AppSwitch extends StatelessWidget {
  const AppSwitch({super.key, required this.value, required this.onChanged});

  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => Switch.adaptive(
    value: value,
    onChanged: onChanged,
    activeTrackColor: VivordoTheme.brand,
  );
}

/// iOS segmented control with a card-coloured thumb.
class AppSegmented<T extends Object> extends StatelessWidget {
  const AppSegmented({
    super.key,
    required this.segments,
    required this.value,
    required this.onChanged,
  });

  /// Value → label, in display order.
  final Map<T, String> segments;

  /// Null shows nothing selected (e.g. a question not answered yet).
  final T? value;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = context.vivordoColors;
    return SizedBox(
      width: double.infinity,
      child: CupertinoSlidingSegmentedControl<T>(
        groupValue: value,
        backgroundColor: colors.input,
        // iOS keeps the thumb lighter than the track in dark mode too.
        thumbColor: Theme.of(context).brightness == Brightness.dark
            ? const Color(0xFF4A4952)
            : colors.card,
        onValueChanged: (selected) {
          if (selected == null) return;
          if (selected != value) HapticFeedback.selectionClick();
          onChanged(selected);
        },
        children: {
          for (final entry in segments.entries)
            entry.key: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Text(
                entry.value,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: entry.key == value
                      ? FontWeight.w600
                      : FontWeight.w400,
                  color: colors.textPrimary,
                ),
              ),
            ),
        },
      ),
    );
  }
}

/// A date as a form row's value, the same in every sheet: "Today",
/// "Mon, Nov 2", or with the year when it isn't this one.
String formDateLabel(DateTime date) {
  final now = DateTime.now();
  if (DateUtils.isSameDay(date, now)) return 'Today';
  return DateFormat(
    date.year == now.year ? 'EEE, MMM d' : 'MMM d, y',
  ).format(date);
}

/// A pull-to-refresh's [refresh] with the tap iOS gives as it lets go.
Future<void> Function() hapticRefresh(Future<void> Function() refresh) => () {
  HapticFeedback.mediumImpact();
  return refresh();
};

/// A round completion check (replaces Material's square checkbox).
class AppCheckCircle extends StatelessWidget {
  const AppCheckCircle({super.key, required this.checked, this.size = 22});

  final bool checked;
  final double size;

  @override
  Widget build(BuildContext context) => AnimatedContainer(
    duration: const Duration(milliseconds: 150),
    width: size,
    height: size,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: checked ? _purple : Colors.transparent,
      border: Border.all(
        color: checked
            ? _purple
            : context.vivordoColors.textSecondary.withValues(alpha: .6),
        width: 1.6,
      ),
    ),
    child: checked
        ? Icon(CupertinoIcons.checkmark, size: size * .68, color: Colors.white)
        : null,
  );
}

/// A choice row with a trailing purple checkmark when [selected]
/// (replaces radio buttons).
class AppleChoiceRow extends StatelessWidget {
  const AppleChoiceRow({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.detail,
  });

  final String label;
  final String? detail;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => AppleFormRow(
    label: label,
    onTap: onTap == null
        ? null
        : () {
            if (!selected) HapticFeedback.selectionClick();
            onTap!();
          },
    value: detail,
    trailing: SizedBox(
      width: 20,
      child: selected
          ? Icon(
              CupertinoIcons.checkmark_alt,
              size: 20,
              color: appleTint(context),
            )
          : null,
    ),
  );
}

// ── Large titles ─────────────────────────────────────────────────────────────

/// iOS large-title behaviour for a tab: once the page's own big title has
/// scrolled [threshold] points away, [title] shows small and centred in a
/// bar across the top, as in Apple's apps. Wraps the tab's whole body.
class CollapsingTitle extends StatefulWidget {
  const CollapsingTitle({
    super.key,
    required this.title,
    required this.child,
    this.threshold = 52,
  });

  final String title;
  final Widget child;

  /// How far the page scrolls before its big title is out of view.
  final double threshold;

  @override
  State<CollapsingTitle> createState() => _CollapsingTitleState();
}

class _CollapsingTitleState extends State<CollapsingTitle> {
  bool _shown = false;

  bool _onScroll(ScrollUpdateNotification notification) {
    // The page's own vertical scroll, not a sideways row inside it.
    if (notification.depth == 0 && notification.metrics.axis == Axis.vertical) {
      final shown = notification.metrics.pixels > widget.threshold;
      if (shown != _shown) setState(() => _shown = shown);
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.vivordoColors;
    return NotificationListener<ScrollUpdateNotification>(
      onNotification: _onScroll,
      child: Stack(
        children: [
          widget.child,
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: IgnorePointer(
              ignoring: !_shown,
              child: ExcludeSemantics(
                // VoiceOver reads the big title; this is only its echo.
                child: AnimatedOpacity(
                  opacity: _shown ? 1 : 0,
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 160),
                  child: Container(
                    padding: EdgeInsets.only(
                      top: MediaQuery.paddingOf(context).top,
                    ),
                    height: MediaQuery.paddingOf(context).top + 44,
                    decoration: BoxDecoration(
                      color: colors.page,
                      border: Border(
                        bottom: BorderSide(color: colors.border, width: .5),
                      ),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textScaler: MediaQuery.textScalerOf(
                        context,
                      ).clamp(maxScaleFactor: 1.3),
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                        color: colors.textPrimary,
                      ),
                    ),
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
