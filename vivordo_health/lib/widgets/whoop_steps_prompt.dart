import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/cupertino.dart' show CupertinoActivityIndicator;
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:vivordo_health/theme/vivordo_theme.dart';

import '../src/services/whoop_service.dart';
import 'apple_ui.dart';

/// Shows when WHOOP is connected without the permission its step count
/// needs (accounts connected before WHOOP steps): reconnecting grants it.
/// Nothing otherwise.
class WhoopStepsPrompt extends StatefulWidget {
  const WhoopStepsPrompt({super.key});

  @override
  State<WhoopStepsPrompt> createState() => _WhoopStepsPromptState();
}

class _WhoopStepsPromptState extends State<WhoopStepsPrompt> {
  late final _user = switch (FirebaseAuth.instance.currentUser?.uid) {
    final uid? =>
      FirebaseFirestore.instance.collection('users').doc(uid).snapshots(),
    null => const Stream<DocumentSnapshot<Map<String, dynamic>>>.empty(),
  };
  bool _busy = false;

  Future<void> _reconnect() async {
    setState(() => _busy = true);
    try {
      await WhoopService.instance.connect();
      if (mounted) {
        showToast(
          context,
          'WHOOP reconnected. Its steps are on the way.',
          kind: ToastKind.success,
        );
      }
    } catch (error) {
      debugPrint('WHOOP reconnect failed: $error');
      if (mounted) {
        showToast(
          context,
          'Couldn’t reconnect WHOOP. Try again shortly.',
          kind: ToastKind.error,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) =>
      StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
        stream: _user,
        builder: (context, snapshot) {
          final user = snapshot.data?.data();
          if (user?['whoopConnected'] != true ||
              user?['whoopStepsAuthorized'] == true) {
            return const SizedBox.shrink();
          }
          final colors = context.vivordoColors;
          final dark = Theme.of(context).brightness == Brightness.dark;
          return Padding(
            padding: const EdgeInsets.only(bottom: 18),
            child: Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: colors.card,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: colors.border),
              ),
              child: Row(
                children: [
                  SvgPicture.asset(
                    dark
                        ? 'assets/whoop_puck_white.svg'
                        : 'assets/whoop_puck_black.svg',
                    width: 28,
                    height: 28,
                    excludeFromSemantics: true,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Get your steps from WHOOP',
                          style: TextStyle(fontWeight: FontWeight.w800),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Reconnect WHOOP to add its step count, updated '
                          'through the day. Each day uses whichever counted '
                          'more.',
                          style: TextStyle(
                            fontSize: 13,
                            height: 1.35,
                            color: colors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  _busy
                      ? const CupertinoActivityIndicator()
                      : TextButton(
                          onPressed: _reconnect,
                          child: const Text(
                            'Reconnect',
                            style: TextStyle(fontWeight: FontWeight.w800),
                          ),
                        ),
                ],
              ),
            ),
          );
        },
      );
}
