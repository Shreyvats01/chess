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
  bool get checksMoves => this != Guidance.off;
  bool get givesHints => this == Guidance.hints || this == Guidance.coach;
  bool get comments => this == Guidance.coach;
}

/// Who you play.
enum Opponent {
  coach('Coach bot', 'Stockfish held to the rating: sharp ideas, odd mistakes.'),
  human('Human', 'The coach brain playing like a person of that rating: their openings, their mistakes.'),
  shadow(
    'Your shadow',
    'The coach brain playing like you: each phase at the rating you play it at, and your openings.',
  ),
  nextLevel(
    'Next-level you',
    'Your shadow 200 points stronger in every phase, with your openings and style: the player you are becoming.',
  ),
  nemesis(
    'Nemesis',
    'The coach brain at that rating, steering into the positions where you slip, as long as its move stays sound.',
  ),
  rival(
    'Rival',
    'A named player, studied from their public games: each phase at the rating they play it at, their style and their openings.',
  );

  const Opponent(this.label, this.about);
  final String label;
  final String about;
}

/// A new game: the opponent, your colour, the clock and the help you get.
class PlaySetup {
  const PlaySetup({
    required this.botRating,
    required this.side,
    required this.control,
    this.guidance = Guidance.blunderCheck,
    this.fade = true,
    this.opponent = Opponent.coach,
  });

  final int botRating;
  final Opponent opponent;

  /// The side you play.
  final Side side;
  final TimeControl control;
  final Guidance guidance;

  /// Whether the blunder check eases off as the player's blunder checking
  /// improves. Off: it stops every clear mistake.
  final bool fade;

  PlaySetup copyWith({
    int? botRating,
    Side? side,
    TimeControl? control,
    Guidance? guidance,
    bool? fade,
    Opponent? opponent,
  }) => PlaySetup(
    botRating: botRating ?? this.botRating,
    side: side ?? this.side,
    control: control ?? this.control,
    guidance: guidance ?? this.guidance,
    fade: fade ?? this.fade,
    opponent: opponent ?? this.opponent,
  );

  Map<String, Object?> toJson() => {
    'bot': botRating,
    'side': side.name,
    'control': control.toJson(),
    'guidance': guidance.name,
    'fade': fade,
    'opponent': opponent.name,
  };

  static PlaySetup fromJson(Map<String, Object?> json) => PlaySetup(
    botRating: json['bot']! as int,
    side: json['side'] == 'black' ? Side.black : Side.white,
    control: TimeControl.fromJson((json['control']! as Map).cast<String, Object?>()),
    guidance: Guidance.values.asNameMap()[json['guidance']] ?? Guidance.blunderCheck,
    fade: json['fade'] as bool? ?? true,
    opponent: Opponent.values.asNameMap()[json['opponent']] ?? Opponent.coach,
  );

  /// Ratings the bot can be set to.
  static const minRating = 400;
  static const maxRating = 2800;
}
