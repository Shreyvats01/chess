import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart' show importPgn;

import '../../design/design.dart';
import '../../play/game_record.dart';
import '../../settings/settings_controller.dart';
import '../widgets/board/chess_board.dart';
import 'import_flow.dart';

/// A game played over the board: enter its moves, say who won and which
/// side was yours, and it is reviewed like any other.
class EnterGameScreen extends ConsumerStatefulWidget {
  const EnterGameScreen({super.key});

  @override
  ConsumerState<EnterGameScreen> createState() => _EnterGameScreenState();
}

class _EnterGameScreenState extends ConsumerState<EnterGameScreen> {
  final _record = GameRecord(Chess.initial);
  final _opponent = TextEditingController();
  Side _side = Side.white;
  String _result = '*';

  @override
  void dispose() {
    _opponent.dispose();
    super.dispose();
  }

  void _play(NormalMove m) => setState(() {
    _record.play(m);
    // A game that is over by itself has its result.
    _result = _record.automaticOutcome()?.result ?? _result;
  });

  void _undo() => setState(() {
    if (_record.automaticOutcome() != null) _result = '*';
    _record.undo(1);
  });

  Future<void> _review() async {
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final other = _opponent.text.trim().isEmpty ? 'Opponent' : _opponent.text.trim();
    final pgn = _record
        .toPgn(
          headers: {
            'Event': 'Entered by hand',
            'Date': '${now.year}.${two(now.month)}.${two(now.day)}',
            'White': _side == Side.white ? 'You' : other,
            'Black': _side == Side.black ? 'You' : other,
          },
        )
        .replaceFirst('[Result "*"]', '[Result "$_result"]')
        .replaceFirst(RegExp(r'\*\s*$'), '$_result\n');
    await startReview(context, ref, importPgn(pgn), side: _side);
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final margin = HSpace.margin(context);
    final p = _record.position;
    final n = _record.length;
    final last = n == 0 ? null : '${(n + 1) ~/ 2}.${n.isOdd ? '' : '..'}${_record.moves.last.san}';
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.close, tooltip: 'Close', onPressed: () => Navigator.maybePop(context)),
        title: Text('Enter a game', style: HType.headline),
        actions: [HIconButton(HIcons.undo, tooltip: 'Undo', onPressed: n == 0 ? null : _undo)],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ListView(
                padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x4),
                children: [
                  Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 480),
                      child: ChessBoard(
                        position: p,
                        orientation: _side,
                        theme: settings.boardTheme,
                        pieceSet: settings.pieceSet,
                        coordinates: settings.coordinates,
                        lastMove: _record.lastMove,
                        onMove: p.isGameOver ? null : _play,
                        semanticLabel: 'Board, ${p.turn == Side.white ? 'White' : 'Black'} to move',
                      ),
                    ),
                  ),
                  const SizedBox(height: HSpace.x3),
                  Text(
                    last == null
                        ? 'Play both sides\' moves.'
                        : 'Last move $last  ·  ${p.turn == Side.white ? 'White' : 'Black'} to move',
                    style: HType.callout,
                  ),
                  const SizedBox(height: HSpace.x4),
                  _Choice(
                    label: 'You played',
                    options: const {'White': Side.white, 'Black': Side.black},
                    value: _side,
                    onChanged: (v) => setState(() => _side = v),
                  ),
                  const SizedBox(height: HSpace.x3),
                  _Choice(
                    label: 'Result',
                    options: const {'White won': '1-0', 'Black won': '0-1', 'Draw': '1/2-1/2', 'Unfinished': '*'},
                    value: _result,
                    onChanged: (v) => setState(() => _result = v),
                  ),
                  const SizedBox(height: HSpace.x3),
                  TextField(
                    controller: _opponent,
                    textCapitalization: TextCapitalization.words,
                    decoration: const InputDecoration(labelText: 'Opponent (optional)'),
                  ),
                ],
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(margin, 0, margin, HSpace.x3),
              child: HButton('Review this game', expand: true, onPressed: n < 2 ? null : _review),
            ),
          ],
        ),
      ),
    );
  }
}

class _Choice<T> extends StatelessWidget {
  const _Choice({required this.label, required this.options, required this.value, required this.onChanged});
  final String label;
  final Map<String, T> options;
  final T value;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label, style: HType.caption),
      const SizedBox(height: HSpace.x1),
      Wrap(
        spacing: HSpace.x2,
        runSpacing: HSpace.x2,
        children: [
          for (final MapEntry(key: name, value: v) in options.entries)
            ChoiceChip(label: Text(name), selected: v == value, onSelected: (_) => onChanged(v)),
        ],
      ),
    ],
  );
}
