import 'package:flutter/material.dart';

import '../src/utils/server_capacity.dart';
import 'daily_brief_card.dart' show CapacityRingPainter;
import 'home_capacity_card.dart' show capacityGradient;

/// What onboarding's last step shows.
enum FirstCapacityState {
  /// Today's Capacity.
  score,

  /// It's on its way: the history is still being scored, or the check-in
  /// was just answered.
  working,

  /// Nothing to score from yet: the two check-in questions.
  ask,

  /// Before the check-in opens (5 AM): tomorrow morning.
  later,
}

FirstCapacityState firstCapacityState({
  required bool hasScore,
  required bool importing,
  required bool answered,
  required bool checkInOpen,
}) => hasScore
    ? FirstCapacityState.score
    : importing || answered
    ? FirstCapacityState.working
    : checkInOpen
    ? FirstCapacityState.ask
    : FirstCapacityState.later;

/// Someone's first Capacity, counted up in the ring Home's card then shows.
class FirstCapacityCard extends StatelessWidget {
  const FirstCapacityCard({
    super.key,
    required this.capacity,
    this.showNumbers = true,
  });

  final ServerCapacity capacity;

  /// Off in words mode: the level without the number.
  final bool showNumbers;

  @override
  Widget build(BuildContext context) {
    final light = Theme.of(context).brightness == Brightness.light;
    final level = capacity.label[0].toUpperCase() + capacity.label.substring(1);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 20),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: capacityGradient(light),
          stops: const [0, 0.58, 1],
        ),
        borderRadius: BorderRadius.circular(24),
      ),
      child: Column(
        children: [
          TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: capacity.score.toDouble()),
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 1100),
            curve: Curves.easeOutCubic,
            builder: (context, value, _) => SizedBox.square(
              dimension: 150,
              child: CustomPaint(
                painter: CapacityRingPainter(
                  morning: 100,
                  left: value,
                  booked: 0,
                  stroke: 12,
                ),
                child: Center(
                  child: Text(
                    showNumbers ? '${value.round()}' : level,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: showNumbers ? 48 : 24,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -1,
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 16),
          if (showNumbers)
            Text(
              level,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 22,
                fontWeight: FontWeight.w800,
              ),
            ),
          const SizedBox(height: 4),
          Text(
            capacity.note,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Color(0xFFE4DEFF), fontSize: 14),
          ),
        ],
      ),
    );
  }
}
