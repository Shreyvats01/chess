import 'package:dartchess/dartchess.dart';

import 'time_control.dart';

/// How much the coach helps during a game.
enum Guidance {
  off('Off', 'A real game: no help, no takebacks.'),
  blunderCheck('Blunder check', 'Warns you before a move that loses material or the game.'),
  hints('Hints', 'Blunder check, and hints when you ask.'),
  coach('Coach', 'Hints, and a word from the coach after each move.');

  const Guidance(this.label, this.about);
  final String label;
  final String about;

  bool get takebacks => this != Guidance.off;
}

/// A new game: the opponent, your colour, the clock and the help you get.
class PlaySetup {
  const PlaySetup({
    required this.botRating,
    required this.side,
    required this.control,
    this.guidance = Guidance.blunderCheck,
  });

  final int botRating;

  /// The side you play.
  final Side side;
  final TimeControl control;
  final Guidance guidance;

  PlaySetup copyWith({int? botRating, Side? side, TimeControl? control, Guidance? guidance}) => PlaySetup(
    botRating: botRating ?? this.botRating,
    side: side ?? this.side,
    control: control ?? this.control,
    guidance: guidance ?? this.guidance,
  );

  Map<String, Object?> toJson() => {
    'bot': botRating,
    'side': side.name,
    'control': control.toJson(),
    'guidance': guidance.name,
  };

  static PlaySetup fromJson(Map<String, Object?> json) => PlaySetup(
    botRating: json['bot']! as int,
    side: json['side'] == 'black' ? Side.black : Side.white,
    control: TimeControl.fromJson((json['control']! as Map).cast<String, Object?>()),
    guidance: Guidance.values.asNameMap()[json['guidance']] ?? Guidance.blunderCheck,
  );

  /// Ratings the bot can be set to.
  static const minRating = 400;
  static const maxRating = 2800;
}
