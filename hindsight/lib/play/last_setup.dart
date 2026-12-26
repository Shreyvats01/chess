import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'play_setup.dart';
import 'time_control.dart';

enum SideChoice {
  white,
  random,
  black;

  Side pick() => switch (this) {
    SideChoice.white => Side.white,
    SideChoice.black => Side.black,
    SideChoice.random => math.Random().nextBool() ? Side.white : Side.black,
  };
}

/// How the last game was set up, kept for the next one.
@immutable
class LastSetup {
  const LastSetup({
    this.rating,
    this.side = SideChoice.white,
    this.control = const TimeControl(Duration(minutes: 10), Duration(seconds: 5)),
    this.guidance = Guidance.blunderCheck,
    this.fade = true,
    this.opponent = Opponent.coach,
  });

  /// Null before the first game: then the bot plays at about your level.
  final int? rating;
  final SideChoice side;
  final TimeControl control;
  final Guidance guidance;
  final bool fade;
  final Opponent opponent;

  static const _key = 'play.setup';

  static LastSetup load(SharedPreferences prefs) {
    final raw = prefs.getString(_key);
    if (raw == null) return const LastSetup();
    try {
      final parts = raw.split('|');
      return LastSetup(
        rating: int.parse(parts[0]),
        side: SideChoice.values.byName(parts[1]),
        control: TimeControl.fromJson({'base': int.tryParse(parts[2]), 'inc': int.parse(parts[3])}),
        guidance: Guidance.values.byName(parts[4]),
        fade: parts.length <= 5 || parts[5] != '0',
        opponent: parts.length <= 6 ? Opponent.coach : Opponent.values.asNameMap()[parts[6]] ?? Opponent.coach,
      );
    } catch (_) {
      return const LastSetup(); // An old or damaged one.
    }
  }

  Future<void> save(SharedPreferences prefs) => prefs.setString(
    _key,
    '$rating|${side.name}|${control.base?.inMilliseconds ?? ''}|${control.increment.inMilliseconds}'
    '|${guidance.name}|${fade ? 1 : 0}|${opponent.name}',
  );
}

/// A bot of about the player's level: the coach's idea of it
/// (`Progress.suggestedBot`), to the nearest 50.
int suggestedBotRating(int? rating) =>
    rating == null ? 1200 : ((rating / 50).round() * 50).clamp(PlaySetup.minRating, PlaySetup.maxRating);
