import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';
import 'package:review_core/review_core.dart';

import '../design/board_theme.dart';

enum EngineStrength {
  fast('Fast', 12),
  standard('Standard', 18),
  deep('Deep', 22),
  custom('Custom', null);

  const EngineStrength(this.label, this.depth);
  final String label;
  final int? depth;
}

/// Light is the app's own look; dark is there for those who want it.
enum Appearance {
  light('Light'),
  dark('Dark'),
  system('Same as the phone');

  const Appearance(this.label);
  final String label;
}

enum EvalFormat { pawns, winPercent }

enum BookSource { builtIn, polyglot }

/// Every option on the Advanced Settings screen.
class AppSettings {
  const AppSettings({
    this.strength = EngineStrength.standard,
    this.customUseTime = false,
    this.customDepth = 18,
    this.customSeconds = 1.0,
    this.threadsOverride,
    this.hashMb = 64,
    this.exploreLines = 3,
    this.ratingAware = true,
    this.manualRating,
    this.strictness = 'standard',
    this.showBrilliantAndGreat = true,
    this.bookSource = BookSource.builtIn,
    this.polyglotPath,
    this.evalFormat = EvalFormat.pawns,
    this.autoBestArrow = true,
    this.badgesOnBoard = true,
    this.boardTheme = BoardTheme.club,
    this.pieceSet = 0,
    this.coordinates = true,
    this.sound = true,
    this.vibration = true,
    this.appearance = Appearance.light,
    this.focusPlay = false,
    this.reviewEngine = false,
  });

  final EngineStrength strength;
  final bool customUseTime;
  final int customDepth;
  final double customSeconds;

  /// Threads chosen by the user; null uses the default.
  final int? threadsOverride;
  final int hashMb;
  final int exploreLines;
  final bool ratingAware;

  /// "Rate my moves as": null uses the PGN ratings.
  final int? manualRating;
  final String strictness;
  final bool showBrilliantAndGreat;
  final BookSource bookSource;
  final String? polyglotPath;
  final EvalFormat evalFormat;
  final bool autoBestArrow;
  final bool badgesOnBoard;
  final BoardTheme boardTheme;
  final int pieceSet;
  final bool coordinates;
  final bool sound;
  final bool vibration;
  final Appearance appearance;

  /// Games open in focus mode: the board, the clocks and nothing else.
  final bool focusPlay;

  /// The engine's lines stay open under the board while reviewing.
  final bool reviewEngine;

  static int get maxThreads => math.max(1, Platform.numberOfProcessors - 1);
  static int get defaultThreads => math.min(maxThreads, 4);
  static int get maxHashMb => (Platform.isAndroid || Platform.isIOS) ? 256 : 512;

  int get threads => (threadsOverride ?? defaultThreads).clamp(1, maxThreads);

  /// Depth of the full pass, or null when it runs on time per move.
  int? get depth => switch (strength) {
    EngineStrength.custom => customUseTime ? null : customDepth,
    _ => strength.depth,
  };

  int? get movetimeMs => strength == EngineStrength.custom && customUseTime ? (customSeconds * 1000).round() : null;

  /// Identifies the engine settings an analysis was made with. Changing it
  /// marks cached reviews as stale.
  String get engineKey => 'sf19|${depth != null ? 'd$depth' : 't$movetimeMs'}';

  /// Identifies the classification settings (reviews are recomputed from
  /// the cached analysis when this changes).
  String get classificationKey =>
      '${ratingAware ? 'ra' : 'flat'}|${manualRating ?? 'pgn'}|$strictness|${showBrilliantAndGreat ? 'bg' : 'nobg'}|'
      '${bookSource.name}${bookSource == BookSource.polyglot ? ':$polyglotPath' : ''}';

  String get strengthLabel => switch (strength) {
    EngineStrength.custom =>
      customUseTime ? 'Custom (${customSeconds.toStringAsFixed(1)} s/move)' : 'Custom (depth $customDepth)',
    _ => '${strength.label} (depth ${strength.depth})',
  };

  ClassificationOptions get classificationOptions =>
      ClassificationOptions(strictness: strictness, showBrilliantAndGreat: showBrilliantAndGreat);

  /// Review settings for a game reviewed from [side]'s point of view: a
  /// manual rating applies to the reviewed player.
  ReviewSettings reviewSettings(Side side) => ReviewSettings(
    ratingAware: ratingAware,
    whiteRating: side == Side.white ? manualRating : null,
    blackRating: side == Side.black ? manualRating : null,
    classification: classificationOptions,
  );

  AppSettings copyWith({
    EngineStrength? strength,
    bool? customUseTime,
    int? customDepth,
    double? customSeconds,
    int? threads,
    int? hashMb,
    int? exploreLines,
    bool? ratingAware,
    int? Function()? manualRating,
    String? strictness,
    bool? showBrilliantAndGreat,
    BookSource? bookSource,
    String? Function()? polyglotPath,
    EvalFormat? evalFormat,
    bool? autoBestArrow,
    bool? badgesOnBoard,
    BoardTheme? boardTheme,
    int? pieceSet,
    bool? coordinates,
    bool? sound,
    bool? vibration,
    Appearance? appearance,
    bool? focusPlay,
    bool? reviewEngine,
  }) => AppSettings(
    strength: strength ?? this.strength,
    customUseTime: customUseTime ?? this.customUseTime,
    customDepth: customDepth ?? this.customDepth,
    customSeconds: customSeconds ?? this.customSeconds,
    threadsOverride: threads ?? threadsOverride,
    hashMb: hashMb ?? this.hashMb,
    exploreLines: exploreLines ?? this.exploreLines,
    ratingAware: ratingAware ?? this.ratingAware,
    manualRating: manualRating != null ? manualRating() : this.manualRating,
    strictness: strictness ?? this.strictness,
    showBrilliantAndGreat: showBrilliantAndGreat ?? this.showBrilliantAndGreat,
    bookSource: bookSource ?? this.bookSource,
    polyglotPath: polyglotPath != null ? polyglotPath() : this.polyglotPath,
    evalFormat: evalFormat ?? this.evalFormat,
    autoBestArrow: autoBestArrow ?? this.autoBestArrow,
    badgesOnBoard: badgesOnBoard ?? this.badgesOnBoard,
    boardTheme: boardTheme ?? this.boardTheme,
    pieceSet: pieceSet ?? this.pieceSet,
    coordinates: coordinates ?? this.coordinates,
    sound: sound ?? this.sound,
    vibration: vibration ?? this.vibration,
    appearance: appearance ?? this.appearance,
    focusPlay: focusPlay ?? this.focusPlay,
    reviewEngine: reviewEngine ?? this.reviewEngine,
  );

  Map<String, Object?> toJson() => {
    'strength': strength.name,
    'customUseTime': customUseTime,
    'customDepth': customDepth,
    'customSeconds': customSeconds,
    'threads': threadsOverride,
    'hashMb': hashMb,
    'exploreLines': exploreLines,
    'ratingAware': ratingAware,
    'manualRating': manualRating,
    'strictness': strictness,
    'showBrilliantAndGreat': showBrilliantAndGreat,
    'bookSource': bookSource.name,
    'polyglotPath': polyglotPath,
    'evalFormat': evalFormat.name,
    'autoBestArrow': autoBestArrow,
    'badgesOnBoard': badgesOnBoard,
    'boardTheme': boardTheme.name,
    'pieceSet': pieceSet,
    'coordinates': coordinates,
    'sound': sound,
    'vibration': vibration,
    'appearance': appearance.name,
    'focusPlay': focusPlay,
    'reviewEngine': reviewEngine,
  };

  static AppSettings fromJson(Map<String, Object?> j) {
    T pick<T extends Enum>(List<T> values, Object? name, T fallback) =>
        values.where((v) => v.name == name).firstOrNull ?? fallback;
    const d = AppSettings();
    return AppSettings(
      strength: pick(EngineStrength.values, j['strength'], d.strength),
      customUseTime: j['customUseTime'] as bool? ?? d.customUseTime,
      customDepth: (j['customDepth'] as int? ?? d.customDepth).clamp(8, 30),
      customSeconds: ((j['customSeconds'] as num?)?.toDouble() ?? d.customSeconds).clamp(0.1, 10.0),
      threadsOverride: j['threads'] as int?,
      hashMb: (j['hashMb'] as int? ?? d.hashMb).clamp(16, maxHashMb),
      exploreLines: (j['exploreLines'] as int? ?? d.exploreLines).clamp(1, 5),
      ratingAware: j['ratingAware'] as bool? ?? d.ratingAware,
      manualRating: j['manualRating'] as int?,
      strictness: j['strictness'] as String? ?? d.strictness,
      showBrilliantAndGreat: j['showBrilliantAndGreat'] as bool? ?? d.showBrilliantAndGreat,
      bookSource: pick(BookSource.values, j['bookSource'], d.bookSource),
      polyglotPath: j['polyglotPath'] as String?,
      evalFormat: pick(EvalFormat.values, j['evalFormat'], d.evalFormat),
      autoBestArrow: j['autoBestArrow'] as bool? ?? d.autoBestArrow,
      badgesOnBoard: j['badgesOnBoard'] as bool? ?? d.badgesOnBoard,
      boardTheme: pick(BoardTheme.values, j['boardTheme'], d.boardTheme),
      pieceSet: (j['pieceSet'] as int? ?? d.pieceSet).clamp(0, 1),
      coordinates: j['coordinates'] as bool? ?? d.coordinates,
      sound: j['sound'] as bool? ?? d.sound,
      vibration: j['vibration'] as bool? ?? d.vibration,
      appearance: pick(Appearance.values, j['appearance'], d.appearance),
      focusPlay: j['focusPlay'] as bool? ?? d.focusPlay,
      reviewEngine: j['reviewEngine'] as bool? ?? d.reviewEngine,
    );
  }
}
