import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';

import '../../theme/palette.dart';
import 'import_flow.dart';

/// Paste PGN, with validation that names the line and the illegal move.
class PastePgnScreen extends ConsumerStatefulWidget {
  const PastePgnScreen({super.key});

  @override
  ConsumerState<PastePgnScreen> createState() => _PastePgnScreenState();
}

class _PastePgnScreenState extends ConsumerState<PastePgnScreen> {
  final _controller = TextEditingController();
  PgnImportException? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (data?.text != null) {
      _controller.text = data!.text!;
      _validate();
    }
  }

  ImportedGame? _validate() {
    final text = _controller.text;
    if (text.trim().isEmpty) {
      setState(() => _error = null);
      return null;
    }
    try {
      final games = listPgnGames(text);
      final game = importPgn(games.length > 1 ? games.first.pgn : text);
      setState(() => _error = null);
      return game;
    } on PgnImportException catch (e) {
      setState(() => _error = e);
    } catch (e) {
      setState(() => _error = PgnImportException('This does not look like PGN: $e'));
    }
    return null;
  }

  Future<void> _review() async {
    final text = _controller.text;
    final games = listPgnGames(text);
    if (games.length > 1) {
      await openPgnText(context, ref, text);
      return;
    }
    final game = _validate();
    if (game == null) return;
    await startReview(context, ref, game);
  }

  @override
  Widget build(BuildContext context) {
    final e = _error;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Paste PGN'),
        actions: [IconButton(tooltip: 'Paste from clipboard', icon: const Icon(Icons.content_paste_rounded), onPressed: _paste)],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: TextField(
                  controller: _controller,
                  expands: true,
                  maxLines: null,
                  textAlignVertical: TextAlignVertical.top,
                  keyboardType: TextInputType.multiline,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 14),
                  onChanged: (_) => _error == null ? null : _validate(),
                  decoration: InputDecoration(
                    hintText: '[Event "..."]\n\n1. e4 e5 2. Nf3 Nc6 ...',
                    filled: true,
                    fillColor: Palette.surface,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                  ),
                ),
              ),
              if (e != null) ...[
                const SizedBox(height: 12),
                Semantics(
                  liveRegion: true,
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0x33D93838),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFFD93838)),
                    ),
                    child: Row(children: [
                      const Icon(Icons.error_outline_rounded, color: Color(0xFFFF8080)),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _ErrorText(error: e, source: _controller.text),
                      ),
                    ]),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              FilledButton(onPressed: _review, child: const Text('Review game')),
            ],
          ),
        ),
      ),
    );
  }
}

/// "Illegal move 5.Bxe8", then the PGN line it is on, so it can be found
/// in a long paste.
class _ErrorText extends StatelessWidget {
  const _ErrorText({required this.error, required this.source});

  final PgnImportException error;
  final String source;

  @override
  Widget build(BuildContext context) {
    final line = error.line;
    final lines = source.split('\n');
    final text = line != null && line >= 1 && line <= lines.length ? lines[line - 1].trim() : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(error.message, style: const TextStyle(fontWeight: FontWeight.w600)),
        if (line != null) ...[
          const SizedBox(height: 4),
          Text('Line $line', style: const TextStyle(color: Palette.textMuted, fontSize: 12)),
          if (text != null && text.isNotEmpty)
            Text(
              text,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
            ),
        ],
      ],
    );
  }
}
