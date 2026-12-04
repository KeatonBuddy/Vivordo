import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../screens/circle_screen.dart';
import '../screens/invites_screen.dart';
import '../src/services/circle_profile_service.dart';
import '../src/services/event_invite_service.dart';
import '../theme/vivordo_theme.dart';
import 'apple_ui.dart';

/// "Today", "Yesterday" or the weekday for a post from the last week.
String circleDayLabel(DateTime day, DateTime now) {
  final days = DateUtils.dateOnly(
    now,
  ).difference(DateUtils.dateOnly(day)).inDays;
  return days <= 0
      ? 'Today'
      : days == 1
      ? 'Yesterday'
      : days < 7
      ? DateFormat('EEEE').format(day)
      : DateFormat('MMM d').format(day);
}

/// Home's Circle card: a header with your friends and today's likes and
/// comments, the next invite waiting on your answer, then your friends' two
/// latest posts from the last week, each with a like. With no friends it's
/// one row that invites someone. Everything else opens Circle.
class HomeCirclePreview extends StatefulWidget {
  const HomeCirclePreview({
    super.key,
    required this.friends,
    required this.onOpenCircle,
    this.invites,
    this.activities,
    this.engagement,
    this.uid,
  });

  final List<CircleProfile> friends;
  bool get hasFriends => friends.isNotEmpty;
  final VoidCallback onOpenCircle;

  /// For tests; the Circle services otherwise.
  final Stream<List<EventInvite>>? invites;
  final Stream<List<CircleActivity>>? activities;
  final Stream<CircleDailyEngagement>? engagement;
  final String? uid;

  @override
  State<HomeCirclePreview> createState() => _HomeCirclePreviewState();
}

class _HomeCirclePreviewState extends State<HomeCirclePreview> {
  late final _invites = widget.invites ?? EventInviteService.watchReceived();
  late final _activities =
      widget.activities ?? CircleProfileService.watchLatestFriendActivities();

  late final _engagement =
      widget.engagement ?? CircleProfileService.watchTodayEngagement();

  String? get _uid => widget.uid ?? FirebaseAuth.instance.currentUser?.uid;

  @override
  Widget build(BuildContext context) => StreamBuilder<List<EventInvite>>(
    stream: _invites,
    builder: (context, invites) => StreamBuilder<List<CircleActivity>>(
      stream: _activities,
      builder: (context, activities) {
        final now = DateTime.now();
        final uid = _uid;
        final invite = uid == null
            ? null
            : (invites.data ?? const <EventInvite>[])
                  .where((i) => i.pendingFor(uid, now))
                  .firstOrNull;
        // The last week's only: older posts aren't news.
        final posts = [
          for (final a in activities.data ?? const <CircleActivity>[])
            if (DateUtils.dateOnly(
                  now,
                ).difference(DateUtils.dateOnly(a.day)).inDays <
                7)
              a,
        ].take(2).toList();
        final divider = Divider(height: 1, color: context.vivordoColors.border);
        return Column(
          children: [
            if (widget.hasFriends) ...[_header(), divider],
            if (invite != null) _invite(invite),
            for (final (i, post) in posts.indexed) ...[
              if (i > 0) divider,
              _Post(post, now: now, onTap: widget.onOpenCircle),
            ],
            if (activities.connectionState == ConnectionState.waiting &&
                invite == null)
              const SizedBox(height: 68)
            else if (invite == null && posts.isEmpty)
              _row(
                icon: widget.hasFriends
                    ? CupertinoIcons.person_2
                    : CupertinoIcons.person_badge_plus,
                title: widget.hasFriends
                    ? 'Nothing new yet'
                    : 'Invite a friend',
                subtitle: widget.hasFriends
                    ? 'Your friends’ workouts and wins show up here.'
                    : 'Share workouts and plan things together.',
              ),
          ],
        );
      },
    ),
  );

  /// Who's in your Circle and what they did with your posts today.
  Widget _header() {
    final colors = context.vivordoColors;
    final friends = widget.friends;
    const size = 32.0, step = 22.0;
    final shown = friends.take(3).toList();
    return InkWell(
      onTap: widget.onOpenCircle,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
        child: StreamBuilder<CircleDailyEngagement>(
          stream: _engagement,
          builder: (context, snapshot) {
            final likes = snapshot.data?.likes ?? 0;
            final comments = snapshot.data?.comments ?? 0;
            return Row(
              children: [
                SizedBox(
                  width: size + (shown.length - 1) * step,
                  height: size,
                  child: Stack(
                    children: [
                      for (final (i, friend) in shown.indexed)
                        Positioned(
                          left: i * step,
                          child: DecoratedBox(
                            position: DecorationPosition.foreground,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(color: colors.card, width: 2),
                            ),
                            child: CirclePersonAvatar(
                              name: friend.username.trim(),
                              uid: friend.uid,
                              size: size,
                              photoUrl: friend.photoUrl,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    '$comments ${comments == 1 ? 'update' : 'updates'} today',
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (likes > 0)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: VivordoTheme.brand.withValues(alpha: .12),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          CupertinoIcons.heart,
                          color: VivordoTheme.brand,
                          size: 15,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '$likes new',
                          style: const TextStyle(
                            color: VivordoTheme.brand,
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(width: 4),
                Icon(CupertinoIcons.chevron_right, color: colors.textSecondary),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _row({
    required IconData icon,
    required String title,
    required String subtitle,
  }) {
    final colors = context.vivordoColors;
    return InkWell(
      onTap: widget.onOpenCircle,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 10, 14),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: VivordoTheme.brand.withValues(alpha: .12),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, color: VivordoTheme.brand, size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: TextStyle(color: colors.textSecondary, fontSize: 13),
                  ),
                ],
              ),
            ),
            Icon(CupertinoIcons.chevron_right, color: colors.textSecondary),
          ],
        ),
      ),
    );
  }

  /// Answering happens on the invites screen, where the day's fit and the
  /// calendar write are handled.
  Widget _invite(EventInvite invite) {
    final colors = context.vivordoColors;
    void open() => Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const InvitesScreen()));
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 0),
      child: Material(
        color: VivordoTheme.brand.withValues(alpha: .10),
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: open,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: colors.card,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        DateFormat('EEE').format(invite.start).toUpperCase(),
                        style: const TextStyle(
                          color: VivordoTheme.brand,
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      Text(
                        '${invite.start.day}',
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 16,
                          height: 1.1,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        invite.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${invite.allDay ? 'All day' : DateFormat.jm().format(invite.start)}'
                        ' · ${invite.fromName} invited you',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: open,
                  style: FilledButton.styleFrom(
                    backgroundColor: VivordoTheme.brand,
                    foregroundColor: Colors.white,
                    minimumSize: const Size(0, 36),
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    textStyle: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  child: const Text('View'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One friend's post: who, what and when, with a like.
class _Post extends StatefulWidget {
  const _Post(this.activity, {required this.now, required this.onTap});

  final CircleActivity activity;
  final DateTime now;
  final VoidCallback onTap;

  @override
  State<_Post> createState() => _PostState();
}

class _PostState extends State<_Post> {
  late Stream<List<CircleActivityLike>> _likes =
      CircleProfileService.watchActivityLikes(widget.activity);
  var _saving = false;

  @override
  void didUpdateWidget(_Post old) {
    super.didUpdateWidget(old);
    if (old.activity.id != widget.activity.id) {
      _likes = CircleProfileService.watchActivityLikes(widget.activity);
    }
  }

  Future<void> _toggle(bool liked) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await CircleProfileService.setActivityLiked(
        widget.activity,
        liked: !liked,
      );
    } catch (error) {
      debugPrint('Home like failed: $error');
      if (mounted) {
        showToast(
          context,
          "Couldn't update your like. Try again.",
          kind: ToastKind.error,
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.vivordoColors;
    final activity = widget.activity;
    final name = activity.profile.username.trim();
    return InkWell(
      onTap: widget.onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 4, 10),
        child: Row(
          children: [
            CirclePersonAvatar(
              name: name,
              uid: activity.profile.uid,
              size: 40,
              photoUrl: activity.profile.photoUrl,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name.isEmpty ? 'A friend' : name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    [
                      activity.name,
                      if (activity.minutes > 0) '${activity.minutes} min',
                      circleDayLabel(activity.day, widget.now),
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: colors.textSecondary, fontSize: 13),
                  ),
                ],
              ),
            ),
            StreamBuilder<List<CircleActivityLike>>(
              stream: _likes,
              builder: (context, snapshot) {
                final likes = snapshot.data ?? const <CircleActivityLike>[];
                final uid = FirebaseAuth.instance.currentUser?.uid;
                final liked = likes.any((like) => like.userUid == uid);
                return Semantics(
                  button: true,
                  label: liked ? 'Unlike' : 'Like',
                  value: '${likes.length}',
                  excludeSemantics: true,
                  child: InkResponse(
                    onTap: _saving ? null : () => _toggle(liked),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minWidth: 48,
                        minHeight: 44,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            liked
                                ? CupertinoIcons.heart_fill
                                : CupertinoIcons.heart,
                            color: liked
                                ? const Color(0xFFE5484D)
                                : colors.textSecondary,
                            size: 20,
                          ),
                          if (likes.isNotEmpty) ...[
                            const SizedBox(width: 4),
                            Text(
                              '${likes.length}',
                              style: TextStyle(
                                color: colors.textSecondary,
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
