import 'dart:convert';

import 'package:dartchess/dartchess.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';

import '../../session/review_session.dart';
import '../analyzing/analyzing_screen.dart';
import 'game_picker_screen.dart';

/// "Review as": the player whose name matches [username], else White.
Side sideFor(ImportedGame game, String? username) {
  final u = username?.trim().toLowerCase();
  if (u == null || u.isEmpty) return Side.white;
  if (game.black.name.toLowerCase() == u) return Side.black;
  return Side.white;
}

/// Decodes PGN file bytes, preferring UTF-8 and falling back to Latin-1.
String decodePgnBytes(List<int> bytes) {
  if (bytes.isEmpty) return '';

  try {
    final text = utf8.decode(bytes);

    // Remove UTF-8 BOM if present.
    return text.startsWith('\uFEFF') ? text.substring(1) : text;
  } on FormatException {
    return latin1.decode(bytes);
  }
}

/// Starts reviewing [game] and shows the Analyzing screen.
Future<void> startReview(BuildContext context, WidgetRef ref, ImportedGame game, {Side? side, String? username}) async {
  final s = side ?? sideFor(game, username);
  final open = ref.read(reviewSessionProvider.notifier).open(game, reviewSide: s);
  if (!context.mounted) return;
  await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const AnalyzingScreen()));
  await open;
}

/// Imports PGN text (one game or several) and opens it.
Future<void> openPgnText(BuildContext context, WidgetRef ref, String text, {String? username}) async {
  List<PgnGameSummary> games;
  try {
    games = listPgnGames(text);
  } catch (_) {
    games = const [];
  }
  if (games.isEmpty) {
    _error(context, 'No game found in this file.');
    return;
  }
  if (games.length > 1) {
    final picked = await Navigator.of(
      context,
    ).push<PgnGameSummary>(MaterialPageRoute(builder: (_) => GamePickerScreen(games: games)));
    if (picked == null || !context.mounted) return;
    games = [picked];
  }
  try {
    final game = importPgn(games.single.pgn);
    if (!context.mounted) return;
    await startReview(context, ref, game, username: username);
  } on PgnImportException catch (e) {
    if (context.mounted) {
      _error(
        context,
        e.moveText == null ? e.message : '${e.message}\n${e.moveText}${e.line == null ? '' : ' (line ${e.line})'}',
      );
    }
  }
}

/// File picker → PGN text → game picker when the file holds several games.
Future<void> openPgnFile(BuildContext context, WidgetRef ref) async {
  final file = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: const ['pgn', 'txt']);
  if (file == null || !context.mounted) return;
  final bytes = await file.readAsBytes();
  final text = decodePgnBytes(bytes);
  if (!context.mounted) return;
  await openPgnText(context, ref, text);
}

void _error(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}
