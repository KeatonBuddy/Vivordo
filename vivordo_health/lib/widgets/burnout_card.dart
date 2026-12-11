import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:vivordo_health/theme/vivordo_theme.dart';

import '../src/utils/burnout_view.dart';
import 'contextual_insight_bar.dart';

const _teal = Color(0xFF1D9E75);
const _amber = Color(0xFFEF9F27);
const _coral = Color(0xFFE24B4A);
const _purple = Color(0xFF7F77DD);

/// [_levelColor] for text, dark enough to read in light mode.
Color _levelTextColor(VivordoColors colors, String level) => switch (level) {
  'warning' => colors.danger,
  'watch' => colors.warning,
  'steady' => colors.success,
  _ => _purple,
};

Color _levelColor(String level) => switch (level) {
  'warning' => _coral,
  'watch' => _amber,
  'steady' => _teal,
  _ => _purple,
};

String _levelLabel(String level) => switch (level) {
  'warning' => 'Burnout check · warning',
  'watch' => 'Burnout check · worth watching',
  _ => 'Burnout check',
};

/// The nightly burnout check on My Day (docs/scores.md §6): a full card at
/// Watch or Warning, otherwise a one-line row. Tapping either opens the last
/// 2 weeks against the person's normal. [compact] keeps an alert to the
/// one-line row too, until it's tapped ([onExpand]).
class BurnoutCard extends StatelessWidget {
  const BurnoutCard({
    super.key,
    required this.view,
    this.compact = false,
    this.onExpand,
    this.onCollapse,
  });

  final BurnoutView view;
  final bool compact;

  /// Tapping the one-line row: open out to the full card.
  final VoidCallback? onExpand;

  /// Folds the full card back to its row; shows a chevron for it.
  final VoidCallback? onCollapse;

  /// The row opens out when it can; the card (or a row with nothing to
  /// open into) shows the details.
  void _open(BuildContext context) {
    if (compact && onExpand != null) return onExpand!();
    showBurnoutDetails(context, view);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.vivordoColors;
    final color = _levelColor(view.level);
    final alert = view.level == 'warning' || view.level == 'watch';
    if (!alert || compact) return _row(context);
    return Material(
      color: alert
          ? Color.alphaBlend(color.withValues(alpha: .10), colors.card)
          : colors.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: alert
              ? color.withValues(alpha: .45)
              : Colors.black.withValues(alpha: .07),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _open(context),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // The whole top line folds the card back, from the card's
              // edge down: the chevron alone was too small to hit, and a
              // near miss opened the details instead.
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onCollapse,
                child: Padding(
                  padding: const EdgeInsets.only(top: 16, bottom: 6),
                  child: Row(
                    children: [
                      if (view.level == 'steady') ...[
                        Container(
                          width: 9,
                          height: 9,
                          decoration: const BoxDecoration(
                            color: _teal,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Expanded(
                        child: Text(
                          _levelLabel(view.level),
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: alert
                                ? _levelTextColor(colors, view.level)
                                : colors.textSecondary,
                          ),
                        ),
                      ),
                      if (onCollapse != null)
                        Semantics(
                          container: true,
                          button: true,
                          label: 'Show less',
                          child: Icon(
                            CupertinoIcons.chevron_up,
                            color: colors.textSecondary,
                            size: 20,
                          ),
                        )
                      else
                        Icon(
                          CupertinoIcons.chevron_right,
                          color: colors.textSecondary,
                          size: 20,
                        ),
                    ],
                  ),
                ),
              ),
              Text(
                view.title,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: colors.textPrimary,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                view.body,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.45,
                  color: colors.textSecondary,
                ),
              ),
              if (view.learningProgress case final progress?) ...[
                const SizedBox(height: 12),
                ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 6,
                    color: _purple,
                    backgroundColor: colors.cardMuted,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Learning or Steady: "Burnout check · Steady ›" in one line.
  Widget _row(BuildContext context) {
    final colors = context.vivordoColors;
    // No day count: "14 of 42 days" reads as a long wait.
    final status = view.level == 'warning' || view.level == 'watch'
        ? view.title
        : view.level == 'learning'
        ? 'Learning your normal'
        : view.early
        ? 'Steady · early check'
        : 'Steady';
    return Material(
      color: colors.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: Colors.black.withValues(alpha: .07)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _open(context),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 10, 12),
          child: Row(
            children: [
              Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  color: _levelColor(view.level),
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 10),
              Text(
                'Burnout check',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: colors.textPrimary,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  status,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: TextStyle(fontSize: 13, color: colors.textSecondary),
                ),
              ),
              Icon(
                // Down: it opens out here rather than going somewhere.
                compact && onExpand != null
                    ? CupertinoIcons.chevron_down
                    : CupertinoIcons.chevron_right,
                color: colors.textSecondary,
                size: 20,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Future<void> showBurnoutDetails(BuildContext context, BurnoutView view) {
  // Looked up here: the sheet below sits outside the tabs.
  final ask = vivordoAiAsker(context);
  final alert = view.level == 'warning' || view.level == 'watch';
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: context.vivordoColors.card,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (context) => _BurnoutDetails(
      view: view,
      onTalk: ask == null || !alert
          ? null
          : () => ask(
              ScreenInsight(
                'burnout',
                'Burnout check',
                '${view.title}. ${view.body}',
                context: view.chatContext,
              ),
            ),
    ),
  );
}

class _BurnoutDetails extends StatelessWidget {
  const _BurnoutDetails({required this.view, this.onTalk});

  final BurnoutView view;

  /// Opens Vivordo AI with this check loaded; Watch and Warning only.
  final VoidCallback? onTalk;

  @override
  Widget build(BuildContext context) {
    final colors = context.vivordoColors;
    final color = _levelColor(view.level);
    TextStyle secondary([double size = 13]) =>
        TextStyle(fontSize: size, height: 1.45, color: colors.textSecondary);
    Widget section(String title) => Padding(
      padding: const EdgeInsets.only(top: 18, bottom: 6),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: colors.textSecondary,
        ),
      ),
    );
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .85,
        ),
        child: SingleChildScrollView(
          // Clears the floating Vivordo AI button.
          padding: const EdgeInsets.fromLTRB(22, 18, 22, 96),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: colors.border,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                _levelLabel(view.level),
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: view.level == 'learning'
                      ? colors.textSecondary
                      : color,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                view.level == 'learning'
                    ? 'How this works'
                    : view.early
                    ? 'Last week vs your first few'
                    : 'Last 2 weeks vs your normal',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                  color: colors.textPrimary,
                ),
              ),
              if (view.level == 'learning') ...[
                const SizedBox(height: 10),
                Text(
                  'Each night Vivordo compares your last 2 weeks with your '
                  'own normal (the 8 weeks before that), across three things:\n\n'
                  '• Capacity: the energy you start each day with\n'
                  '• Effort: how much your days take\n'
                  '• Mood: your check-ins\n\n'
                  'One area drifting is worth watching. It only warns you when '
                  'two agree for more than a week, so one bad day never sets '
                  'it off.\n\n'
                  'The first check comes after about 3 weeks, comparing your '
                  'last week with the weeks before. It gets sharper as it '
                  'learns your normal, and only warns from about 6 weeks.',
                  style: secondary(14),
                ),
              ] else ...[
                const SizedBox(height: 6),
                for (final area in view.areas)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Row(
                      children: [
                        Container(
                          width: 9,
                          height: 9,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: switch (area.state) {
                              'worse' =>
                                view.level == 'warning' ? _coral : _amber,
                              'slightly' => _amber,
                              'none' => colors.border,
                              _ => _teal,
                            },
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            area.name,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: colors.textPrimary,
                            ),
                          ),
                        ),
                        Text(area.word, style: secondary()),
                      ],
                    ),
                  ),
                if (view.level == 'watch' ||
                    view.level == 'warning' ||
                    view.drivers.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.only(top: 18, bottom: 8),
                    child: Text(
                      view.level == 'warning'
                          ? 'What\'s driving it'
                          : 'Behind it',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: colors.textPrimary,
                      ),
                    ),
                  ),
                  if (view.drivers.isNotEmpty)
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: .12),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: color.withValues(alpha: .35)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (final (i, driver) in view.drivers.indexed) ...[
                            if (i > 0) const SizedBox(height: 10),
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.only(top: 2),
                                  child: Icon(
                                    driver.rising
                                        ? CupertinoIcons.arrow_up_right
                                        : CupertinoIcons.arrow_down_right,
                                    color: _levelTextColor(colors, view.level),
                                    size: 18,
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        driver.now,
                                        style: TextStyle(
                                          fontSize: 16,
                                          fontWeight: FontWeight.w700,
                                          color: colors.textPrimary,
                                        ),
                                      ),
                                      if (driver.usual case final usual?)
                                        Text(
                                          'Usual $usual',
                                          style: secondary(13),
                                        ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  // Watch or Warning with nothing measured behind it: say so
                  // rather than leave the reader guessing.
                  if (view.drivers.isEmpty)
                    Text(
                      'Your sleep, resting heart rate, HRV and schedule are '
                      'all close to usual, so there isn\'t one clear cause.',
                      style: secondary(14),
                    ),
                ],
                if (view.level == 'watch')
                  Padding(
                    padding: const EdgeInsets.only(top: 14),
                    child: Text(
                      'Best dealt with now, while it\'s one area. If a '
                      'second starts drifting too, this becomes a warning.',
                      style: secondary(),
                    ),
                  ),
                if (view.suggestions.isNotEmpty) ...[
                  section('Small things that help'),
                  for (final suggestion in view.suggestions)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Text('• $suggestion', style: secondary(14)),
                    ),
                ],
              ],
              if (onTalk != null) ...[
                const SizedBox(height: 22),
                FilledButton.icon(
                  onPressed: () {
                    Navigator.pop(context);
                    onTalk!();
                  },
                  icon: const Icon(CupertinoIcons.chat_bubble, size: 18),
                  label: const Text('Talk it through with Vivordo AI'),
                  style: FilledButton.styleFrom(
                    backgroundColor: _purple.withValues(alpha: .14),
                    foregroundColor: _purple,
                    minimumSize: const Size.fromHeight(48),
                    textStyle: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 20),
              Text(
                'A wellness signal, not a diagnosis. If you\'re struggling, '
                'talk to someone you trust or a professional.',
                style: secondary(11),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
