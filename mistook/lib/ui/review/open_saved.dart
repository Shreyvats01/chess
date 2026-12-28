import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';

import '../../providers.dart';
import '../../session/review_session.dart';
import '../import/import_flow.dart';
import 'review_screen.dart';

/// Opens the saved review [id] at move [ply]. There is one review session,
/// so one already open is put back when the player returns to it.
Future<void> openSavedReview(BuildContext context, WidgetRef ref, String id, {int ply = 0}) async {
  void say(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  final row = await ref.read(reviewStoreProvider).load(id);
  if (!context.mounted) return;
  if (row == null) {
    say('The saved review of this game has been cleared.');
    return;
  }
  final ImportedGame game;
  try {
    game = importPgn(row.pgn);
  } on PgnImportException catch (e) {
    say(e.message);
    return;
  }
  final analysis = row.analysis;
  final looked =
      analysis != null &&
      analysis.length == game.plies.length + 1 &&
      [for (var i = 0; i < analysis.length; i++) analysis.quick[i] ?? analysis.full[i]].every((e) => e != null);
  if (!looked) {
    await startReview(context, ref, game, side: row.reviewSide);
    return;
  }
  final session = ref.read(reviewSessionProvider.notifier);
  final before = ref.read(reviewSessionProvider);
  final goesOn = before != null && before.id != id && (before.analysing || before.stage == SessionStage.done);
  session.cancel(); // Keeps what it has found so far.
  unawaited(session.open(game, reviewSide: row.reviewSide));
  await Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => ReviewScreen(gameId: id, initialPly: ply),
    ),
  );
  if (goesOn) unawaited(session.open(before.game, reviewSide: before.reviewSide));
}
