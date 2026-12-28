import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';

import '../../design/design.dart';
import 'import_flow.dart';

/// Paste PGN, validated as you type: the error names the move and line.
class PastePgnScreen extends ConsumerStatefulWidget {
  const PastePgnScreen({super.key});

  @override
  ConsumerState<PastePgnScreen> createState() => _PastePgnScreenState();
}

class _PastePgnScreenState extends ConsumerState<PastePgnScreen> {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  Timer? _debounce;
  PgnImportException? _error;
  ImportedGame? _game;
  int _gameCount = 0;

  @override
  void initState() {
    super.initState();
    _controller.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text == null || text.trim().isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('The clipboard has no text.')));
      }
      return;
    }
    _controller.text = text;
    _validate();
  }

  void _onChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), _validate);
  }

  void _validate() {
    final text = _controller.text;
    if (text.trim().isEmpty) {
      setState(() {
        _error = null;
        _game = null;
        _gameCount = 0;
      });
      return;
    }
    try {
      final games = listPgnGames(text);
      final game = importPgn(games.length > 1 ? games.first.pgn : text);
      setState(() {
        _error = null;
        _game = game;
        _gameCount = games.length;
      });
    } on PgnImportException catch (e) {
      setState(() {
        _error = e;
        _game = null;
      });
    } catch (e) {
      setState(() {
        _error = PgnImportException('This does not look like PGN.');
        _game = null;
      });
    }
  }

  Future<void> _review() async {
    _debounce?.cancel();
    _validate();
    final game = _game;
    if (game == null) return;
    if (_gameCount > 1) {
      await openPgnText(context, ref, _controller.text);
      return;
    }
    await startReview(context, ref, game);
  }

  @override
  Widget build(BuildContext context) {
    final margin = HSpace.margin(context);
    final empty = _controller.text.isEmpty;
    final game = _game;
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.back, tooltip: 'Back', onPressed: () => Navigator.maybePop(context)),
        title: const Text('Paste PGN'),
        actions: [
          if (!empty)
            HButton(
              'Clear',
              kind: HButtonKind.text,
              compact: true,
              onPressed: () {
                _controller.clear();
                _validate();
              },
            ),
          SizedBox(width: margin - 12),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x3),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: TextField(
                        controller: _controller,
                        focusNode: _focus,
                        expands: true,
                        maxLines: null,
                        textAlignVertical: TextAlignVertical.top,
                        keyboardType: TextInputType.multiline,
                        autocorrect: false,
                        enableSuggestions: false,
                        style: HType.monoBody.copyWith(fontSize: 13.5),
                        onChanged: _onChanged,
                        decoration: const InputDecoration(contentPadding: EdgeInsets.all(HSpace.x4)),
                      ),
                    ),
                    if (empty)
                      Positioned.fill(
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              HButton(
                                'Paste from clipboard',
                                icon: HIcons.paste,
                                kind: HButtonKind.ghost,
                                onPressed: _paste,
                              ),
                              const SizedBox(height: HSpace.x3),
                              GestureDetector(
                                onTap: () => _focus.requestFocus(),
                                child: Text(
                                  'or tap to type',
                                  style: HType.caption.copyWith(color: HColors.textTertiary),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: HSpace.x3),
              AnimatedSize(
                duration: HMotion.of(context, const Duration(milliseconds: 160)),
                alignment: Alignment.topCenter,
                child: _error != null
                    ? Semantics(
                        liveRegion: true,
                        child: _ErrorText(error: _error!, source: _controller.text),
                      )
                    : game != null
                    ? Semantics(
                        liveRegion: true,
                        child: Row(
                          children: [
                            Icon(HIcons.check, size: 18, color: HColors.win),
                            const SizedBox(width: HSpace.x2),
                            Expanded(
                              child: Text(
                                _gameCount > 1
                                    ? '$_gameCount games found. You\'ll pick one next.'
                                    : '${game.white.name} vs ${game.black.name} · ${(game.plies.length + 1) ~/ 2} moves',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: HType.callout.copyWith(color: HColors.textSecondary),
                              ),
                            ),
                          ],
                        ),
                      )
                    : const SizedBox(width: double.infinity),
              ),
              const SizedBox(height: HSpace.x3),
              HButton('Review game', expand: true, onPressed: game == null ? null : _review),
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
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.only(top: 1),
          child: Icon(HIcons.warning, size: 18, color: HColors.danger),
        ),
        const SizedBox(width: HSpace.x2),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(error.message, style: HType.callout),
              if (line != null) ...[
                const SizedBox(height: 2),
                Text('Line $line', style: HType.caption),
                if (text != null && text.isNotEmpty)
                  Text(
                    text,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: HType.monoBody.copyWith(fontSize: 12.5, color: HColors.textSecondary),
                  ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
