import 'dart:async';
import 'dart:io';

import 'package:coach_bridge/coach_bridge.dart' as cb;
import 'package:dartchess/dartchess.dart' show Side;
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

export 'package:coach_bridge/coach_bridge.dart'
    show
        BadgeNews,
        BadgeStep,
        BadgeView,
        BlockKind,
        BlockView,
        Cause,
        CauseCount,
        Clock,
        Cost,
        Drill,
        DrillFeedback,
        DrillKind,
        DrillResult,
        Ending,
        EndgameGoal,
        EndgameJudge,
        EndgameView,
        PlayoutGoal,
        PlayoutView,
        CheckView,
        CheckRecord,
        Feel,
        Find,
        GameDigest,
        GameHabit,
        GamesSummary,
        GoalView,
        Habit,
        HabitCheck,
        HabitKind,
        HabitMoment,
        HabitStatus,
        HabitTaken,
        Habits,
        ImportUpdate,
        IngestReport,
        Intake,
        KnowledgeReport,
        LessonUnit,
        Level,
        LibrarySize,
        Lookalike,
        Moment,
        Moments,
        MonthView,
        MoveFact,
        OpeningGame,
        OpeningPly,
        OpeningRecord,
        OpeningVariation,
        OpeningVerdict,
        OpeningView,
        PackInfo,
        PastPlan,
        PathUnit,
        PlanNote,
        PlanOptions,
        PlanPreview,
        PlanReport,
        PlanStatus,
        PlanStep,
        PlanView,
        Progress,
        Strength,
        Proof,
        ProofItem,
        Purpose,
        RepertoireMove,
        Puzzle,
        Quest,
        QuestKind,
        Quests,
        Question,
        Rank,
        Record,
        Reminder,
        Repair,
        ReportLine,
        SessionView,
        SkillChange,
        SkillView,
        SlipPattern,
        SlipReport,
        Streak,
        TaskKind,
        TaskView,
        TbMove,
        TbOutcome,
        TbProbe,
        ThemeChoice,
        Today,
        TrainKind,
        Verdict,
        Want,
        WantView,
        WeekCheck,
        WeekView,
        Weekly;

/// The piece a badge has reached (dartchess has a `Piece` of its own).
typedef BadgePiece = cb.Piece;

/// Where the full Lichess puzzle export is published (CC0).
final lichessPuzzlesUrl = Uri.parse('https://database.lichess.org/lichess_db_puzzle.csv.zst');

/// The device's clock for the coach: now, and the offset that makes days
/// local days.
cb.Clock deviceClock([DateTime? at]) {
  final now = at ?? DateTime.now();
  return cb.Clock(nowMs: now.millisecondsSinceEpoch, utcOffsetMin: now.timeZoneOffset.inMinutes);
}

/// The on-device coach (Rust, through coach_bridge). One per app; every
/// call that depends on the day passes the device clock.
class CoachService {
  CoachService._(this._dir);

  final Directory _dir;

  String get corePath => p.join(_dir.path, 'puzzles_core.sqlite');
  String get fullPath => p.join(_dir.path, 'puzzles_full.sqlite');
  String get _downloadPath => p.join(_dir.path, 'lichess_db_puzzle.csv.zst');

  /// Loads the library, installs the bundled puzzle pack if this build has
  /// one, and opens coach.sqlite in [support].
  static Future<CoachService> open(Directory support) async {
    await cb.initCoachBridge();
    final dir = Directory(p.join(support.path, 'coach'));
    await dir.create(recursive: true);
    final service = CoachService._(dir);
    await service._installBundledPack();
    await cb.openCoach(
      dbPath: p.join(dir.path, 'coach.sqlite'),
      corePack: File(service.corePath).existsSync() ? service.corePath : null,
      fullPack: File(service.fullPath).existsSync() ? service.fullPath : null,
      seed: DateTime.now().microsecondsSinceEpoch,
    );
    return service;
  }

  /// Closes the coach, if one is open.
  static Future<void> close() => cb.closeCoach();

  /// SQLite needs a real file: copy the pack out of the app bundle once per
  /// build of it (core.json stamps each build).
  Future<void> _installBundledPack() async {
    String stamp;
    try {
      stamp = await rootBundle.loadString('assets/puzzles/core.json', cache: false);
    } catch (_) {
      return; // This build has no pack; Settings › Puzzle library can import one.
    }
    final marker = File('$corePath.json');
    if (File(corePath).existsSync() && marker.existsSync() && marker.readAsStringSync() == stamp) return;
    final data = await rootBundle.load('assets/puzzles/core.sqlite');
    final tmp = File('$corePath.part');
    await tmp.writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
    await tmp.rename(corePath);
    await marker.writeAsString(stamp);
  }

  cb.Clock get clock => deviceClock();

  // ---------------------------------------------------------------- views

  Future<cb.Today> today() => cb.today(clock: clock);
  Future<cb.Progress> progress() => cb.progress(clock: clock);
  Future<List<cb.PathUnit>> path() => cb.path(clock: clock);
  Future<List<cb.ThemeChoice>> themes() => cb.trainThemes();
  Future<List<cb.PackInfo>> packs() => cb.packs();
  List<cb.ThemeChoice> themeTexts(List<String> keys) => cb.themeTexts(keys: keys);

  // ------------------------------------------------------------- settings

  Future<int> goalXp() async => (await cb.goalXp()).toInt();
  Future<void> setGoalXp(int xp) => cb.setGoalXp(xp: xp);
  Future<int> budgetMin() => cb.budgetMin();
  Future<void> setBudgetMin(int minutes) => cb.setBudgetMin(minutes: minutes);
  Future<String?> profile(String key) => cb.profileValue(key: key);
  Future<void> setProfile(String key, String value) => cb.setProfileValue(key: key, value: value);
  Future<void> setLevel(cb.Level level) => cb.setLevel(level: level, clock: clock);
  Future<void> setKnowledgeEnabled(bool enabled) => cb.setKnowledgeEnabled(enabled: enabled);
  Future<void> resetKnowledge() => cb.resetKnowledge();

  // --------------------------------------------------------------- habits

  /// The player's repeated mistakes, the most costly first.
  Future<cb.Habits> habits() => cb.habits();

  /// What one learned game did to them.
  Future<List<cb.GameHabit>> gameHabits(String gameId) => cb.gameHabits(game: gameId);

  /// The player's earlier mistakes with the same idea that look most like
  /// the one at [ply] of a learned game.
  Future<List<cb.Lookalike>> lookalikes(String gameId, int ply) => cb.lookalikes(game: gameId, ply: ply);

  /// Whether a position in a game holds a chance of a kind the player has
  /// missed before; its key, or null. [gap] is what the second-best move
  /// gives up.
  Future<String?> knownChance({
    required String fen,
    String? prevFen,
    String? prevMove,
    required List<String> bestLine,
    required double epBefore,
    required double gap,
  }) =>
      cb.knownChance(fen: fen, prevFen: prevFen, prevMove: prevMove, bestLine: bestLine, epBefore: epBefore, gap: gap);

  /// A short session on one habit.
  Future<cb.SessionView> startHabit(String key) => cb.startHabit(key: key, clock: clock);
  Future<void> forgetHabit(String key) => cb.forgetHabit(key: key, clock: clock);

  /// Whether habits are trained; they are followed either way.
  Future<bool> habitsEnabled() => cb.habitsEnabled();
  Future<void> setHabitsEnabled(bool enabled) => cb.setHabitsEnabled(enabled: enabled);
  Future<void> resetHabits() => cb.resetHabits();

  // ------------------------------------------------------------- training

  Future<cb.Drill?> next(cb.TrainKind kind, {String? key, int rushIndex = 0}) =>
      cb.nextDrill(kind: kind, key: key, rushIndex: rushIndex, clock: clock);

  Future<cb.DrillFeedback> record(cb.Drill drill, {required bool success, required int ms, required int hints}) =>
      cb.recordDrill(
        drillId: drill.id,
        result: cb.DrillResult(success: success, ms: ms.clamp(0, 0x7fffffff), hints: hints),
        clock: clock,
      );

  Future<cb.SessionView> startSession({int? budgetMin}) => cb.startSession(budgetMin: budgetMin, clock: clock);
  Future<cb.SessionView> startLesson(String skill) => cb.startLesson(skill: skill, clock: clock);
  Future<cb.SessionView> session(int id) => cb.session(id: id);
  Future<cb.Drill?> sessionNext(int id) => cb.sessionNext(id: id, clock: clock);

  /// "Not today": drops the session's endgame, play-out, openings or game.
  Future<cb.SessionView> putOff(int id) => cb.putOff(id: id, clock: clock);

  /// A game against the coach has ended. Null when it was too short to count.
  Future<cb.DrillFeedback?> gamePlayed({required int plies, required int ms}) =>
      cb.gamePlayed(plies: plies, ms: ms.clamp(0, 0x7fffffff), clock: clock);

  // --------------------------------------------------------------- badges

  Future<List<cb.BadgeView>> badges() => cb.badges();

  /// What was earned and has not been seen yet. The first time, that is what
  /// the history had already earned.
  Future<cb.Moments> moments() => cb.moments(clock: clock);

  /// The player has seen all that [moments] told.
  Future<void> seeMoments() => cb.seeMoments(clock: clock);

  /// Whether quests, badges and streaks are shown at all.
  Future<bool> badgesShown() => cb.badgesShown();
  Future<void> showBadges(bool on) => cb.showBadges(shown: on);

  Future<cb.Quests> quests() => cb.quests(clock: clock);

  /// Swaps one of today's quests for another, once a day.
  Future<cb.Quests> swapQuest(int slot) => cb.swapQuest(slot: slot, clock: clock);

  /// Months whose badge was earned, oldest first.
  Future<List<cb.MonthView>> earnedMonths() => cb.earnedMonths();
  Future<List<cb.Record>> records() => cb.records(clock: clock);

  /// Rare things found in the player's games, newest first.
  Future<List<cb.Find>> finds() => cb.finds();

  /// The player's own mistakes that are due, or their opening moves.
  Future<List<cb.Drill>> dueDrills({bool openings = false}) => cb.dueDrills(openings: openings, clock: clock);

  /// The games, puzzles or positions that earned a step.
  Future<List<cb.ProofItem>> badgeProof(String id, int step) => cb.badgeProof(id: id, step: step);

  /// The player went through a game's review to the end.
  Future<bool> markReviewed(String game) => cb.markReviewed(game: game, clock: clock);

  /// A game that would count once it is reviewed to the end.
  Future<bool> reviewOpen(String game) => cb.reviewOpen(game: game);

  // ----------------------------------------------------------------- plan

  /// What a plan can be about, the coach's own pick first.
  Future<cb.PlanOptions> planOptions() => cb.planOptions(clock: clock);

  /// The whole plan as it would be. Nothing is kept.
  Future<cb.PlanPreview> previewPlan(cb.Intake intake) => cb.previewPlan(intake: intake, clock: clock);
  Future<cb.PlanView> startPlan(cb.Intake intake) => cb.startPlan(intake: intake, clock: clock);

  /// The plan that runs or is paused, or a finished one whose report has
  /// something new to say.
  Future<cb.PlanView?> plan() => cb.currentPlan(clock: clock);

  /// Closes the week. Null when it cannot be looked back on yet.
  Future<cb.WeekCheck?> checkWeek(cb.Feel feel) => cb.checkWeek(feel: feel, clock: clock);
  Future<cb.PlanView?> setPlanDays(int days) => cb.setPlanDays(days: days, clock: clock);
  Future<cb.PlanView?> setPlanMinutes(int minutes) => cb.setPlanMinutes(minutes: minutes, clock: clock);

  /// What the session follows, and the minute of the day to be reminded at.
  Future<cb.PlanView?> setPlanTime(String cue, int? remindAt) =>
      cb.setPlanTime(cue: cue, remindAt: remindAt, clock: clock);
  Future<cb.PlanView?> movePlan(cb.PlanStep step) => cb.movePlan(step: step, clock: clock);
  Future<cb.PlanReport> planReport(int id) => cb.planReport(id: id, clock: clock);

  /// Plans that came to their end, the latest first.
  Future<List<cb.PastPlan>> finishedPlans() => cb.finishedPlans();

  /// The reminders to hold from now on.
  Future<List<cb.Reminder>> reminders() => cb.reminders(clock: clock);

  // ------------------------------------------------------------- endgames

  Future<List<cb.EndgameView>> endgames() => cb.endgames(clock: clock);
  Future<cb.Drill> endgameDrill(String id) => cb.endgameDrill(id: id, clock: clock);

  /// Positions from your games to play on from: due ones, new ones, the rest.
  Future<List<cb.PlayoutView>> playouts() => cb.playouts(clock: clock);
  Future<cb.Drill> playoutDrill(String id) => cb.playoutDrill(id: id, clock: clock);

  /// Questions about moves: safe or not, or which of two.
  Future<List<cb.CheckView>> checks(int n) => cb.checks(n: n, clock: clock);
  Future<cb.CheckRecord> checkRecord() => cb.checkRecord();
  Future<cb.DrillFeedback> checksDone(int right, int total, int ms, {required bool timed}) =>
      cb.checksDone(right: right, total: total, ms: ms, timed: timed, clock: clock);

  /// The ids of the strategy lessons that were finished.
  Future<List<String>> strategyFinished() => cb.strategyFinished();

  /// A strategy lesson is finished, [right] of [total] at the first try.
  Future<cb.DrillFeedback> strategyDone(String id, int right, int total, int ms) =>
      cb.strategyDone(id: id, right: right, total: total, ms: ms, clock: clock);

  /// The exact verdict for a king and queen, rook or pawn against king.
  Future<cb.TbProbe?> probe(String fen) => cb.tablebaseProbe(fen: fen);

  // ------------------------------------------------------------- openings

  Future<List<cb.RepertoireMove>> openingTree(Side side) => cb.openingTree(side: side.name);

  /// How the player does with each opening as [side], the most played first.
  Future<List<cb.OpeningRecord>> openingRecords(Side side) => cb.openingRecords(side: side.name, clock: clock);

  /// The card for a move of [side]'s at [fen]: a costly one from the games,
  /// or with [line] one that was missed in a chosen line.
  Future<cb.Drill?> openingDrill(Side side, String fen, {bool line = false}) =>
      cb.openingDrill(side: line ? '${side.name}-line' : side.name, fen: fen);

  /// Makes a card of a move missed in a chosen line: after [previous] at
  /// [fen], one of [moves], the main one first.
  Future<void> lineMissed(Side side, {required String fen, required String previous, required List<String> moves}) =>
      cb.lineMissed(side: side.name, fen: fen, previous: previous, moves: moves, clock: clock);
  Future<int> backfillGame(cb.GameDigest game) async => (await cb.backfillGame(game: game, clock: clock));

  // ---------------------------------------------------------------- games

  Future<cb.IngestReport> learn(cb.GameDigest game) => cb.ingestGame(game: game, clock: clock);
  Future<List<cb.Drill>> gameDrills(String gameId) => cb.gameDrills(gameId: gameId);

  // ------------------------------------------------------- puzzle library

  bool get hasFullLibrary => File(fullPath).existsSync();

  /// Downloads the Lichess export, reporting (received, total) bytes; total
  /// is 0 when the server does not say. Resumes nothing: a cancelled
  /// download starts over.
  Stream<(int, int)> download({http.Client? client, Uri? from}) {
    final controller = StreamController<(int, int)>();
    final c = client ?? http.Client();
    var cancelled = false;
    controller.onCancel = () => cancelled = true;
    unawaited(() async {
      final part = File('$_downloadPath.part');
      IOSink? sink;
      try {
        final response = await c.send(http.Request('GET', from ?? lichessPuzzlesUrl));
        if (response.statusCode != 200) {
          throw HttpException('The server answered ${response.statusCode}.');
        }
        final total = response.contentLength ?? 0;
        var received = 0;
        sink = part.openWrite();
        await for (final chunk in response.stream) {
          if (cancelled) break;
          sink.add(chunk);
          received += chunk.length;
          controller.add((received, total));
        }
        await sink.close();
        sink = null;
        if (cancelled) {
          await part.delete();
        } else {
          await part.rename(_downloadPath);
        }
      } catch (e, st) {
        await sink?.close();
        if (part.existsSync()) await part.delete();
        if (!cancelled) controller.addError(e, st);
      } finally {
        if (client == null) c.close();
        await controller.close();
      }
    }());
    return controller.stream;
  }

  /// Builds the full library from the downloaded export (or [input]), then
  /// opens it. The download is deleted afterwards to save space.
  Stream<cb.ImportUpdate> importLibrary(cb.LibrarySize size, {String? input}) async* {
    final source = input ?? _downloadPath;
    final today = DateTime.now().toIso8601String().substring(0, 10);
    yield* cb.importLibrary(
      input: source,
      output: fullPath,
      size: size,
      sourceName: p.basename(source),
      builtAt: today,
    );
    await cb.setPacks(corePack: File(corePath).existsSync() ? corePath : null, fullPack: fullPath);
    if (input == null && File(_downloadPath).existsSync()) await File(_downloadPath).delete();
  }

  void cancelImport() => cb.cancelImport();

  Future<void> removeFullLibrary() async {
    await cb.setPacks(corePack: File(corePath).existsSync() ? corePath : null, fullPack: null);
    final f = File(fullPath);
    if (f.existsSync()) await f.delete();
  }
}

/// A Rust error as one readable line.
String coachErrorText(Object e) {
  final s = e.toString();
  final i = s.indexOf(':');
  return s.startsWith('AnyhowException') && i >= 0 ? s.substring(i + 1).trim() : s;
}
