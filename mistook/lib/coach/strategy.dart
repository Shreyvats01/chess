import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'coach_providers.dart';

/// A short lesson on a strategic idea, played on the board.
class StrategyLesson {
  const StrategyLesson({required this.id, required this.title, required this.summary, required this.steps});
  final String id, title, summary;
  final List<StrategyStep> steps;
}

/// One step: something said about a position, a move to find, or a question
/// with choices.
class StrategyStep {
  const StrategyStep({
    required this.fen,
    required this.text,
    this.arrows = const [],
    this.marks = const [],
    this.accepted = const [],
    this.wrong = const {},
    this.choices = const [],
    this.answer = 0,
    this.why = '',
  });

  final String fen;

  /// What is said, or asked.
  final String text;
  final List<String> arrows, marks;

  /// Moves (UCI) that answer it, and a reply for moves that are wrong.
  final List<String> accepted;
  final Map<String, String> wrong;
  final List<String> choices;

  /// The right one of [choices], as they are written. They are shown in
  /// another order.
  final int answer;

  /// Said once it is answered.
  final String why;

  bool get asks => accepted.isNotEmpty || choices.isNotEmpty;
}

List<StrategyLesson> parseStrategy(String source) => [
  for (final l in ((jsonDecode(source) as Map)['lessons'] as List).cast<Map<String, Object?>>())
    StrategyLesson(
      id: l['id']! as String,
      title: l['title']! as String,
      summary: l['summary']! as String,
      steps: [
        for (final s in (l['steps']! as List).cast<Map<String, Object?>>())
          StrategyStep(
            fen: s['fen']! as String,
            text: (s['say'] ?? s['ask'])! as String,
            arrows: [...?(s['arrows'] as List?)?.cast<String>()],
            marks: [...?(s['marks'] as List?)?.cast<String>()],
            accepted: [...?(s['accepted'] as List?)?.cast<String>()],
            wrong: {...?(s['wrong'] as Map?)?.cast<String, String>()},
            choices: [...?(s['choices'] as List?)?.cast<String>()],
            answer: s['answer'] as int? ?? 0,
            why: s['why'] as String? ?? '',
          ),
      ],
    ),
];

final strategyProvider = FutureProvider<List<StrategyLesson>>(
  (ref) async => parseStrategy(await rootBundle.loadString('assets/lessons/strategy.json')),
);

/// The ids of the lessons that are finished.
final strategyDoneProvider = FutureProvider<Set<String>>(
  (ref) async => {...await ref.watch(coachProvider).strategyFinished()},
);
