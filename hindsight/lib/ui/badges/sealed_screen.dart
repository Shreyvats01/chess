import 'dart:async';

import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart' show parseUciMove;

import '../../audio/sounds.dart';
import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../design/design.dart';
import '../../settings/settings_controller.dart';
import '../review/open_saved.dart';
import '../widgets/board/chess_board.dart';
import '../widgets/board/mini_board.dart';
import 'badge_art.dart';

/// Opens the envelope that has waited longest.
Future<void> openSealed(BuildContext context, WidgetRef ref) async {
  await Navigator.push(context, MaterialPageRoute<void>(fullscreenDialog: true, builder: (_) => const SealedScreen()));
  ref
    ..invalidate(questsProvider)
    ..invalidate(trophiesProvider);
}

/// A sealed move: an envelope with a position in it, and one move to find.
/// It pays nothing; what is in it is the point.
class SealedScreen extends ConsumerStatefulWidget {
  const SealedScreen({super.key, this.move});

  /// One from the album, to look at again.
  final SealedMove? move;

  @override
  ConsumerState<SealedScreen> createState() => _SealedScreenState();
}

class _SealedScreenState extends ConsumerState<SealedScreen> {
  SealedMove? _move;
  bool _opening = false;
  Object? _error;

  late Position _position;
  NormalMove? _best, _last;

  /// The first try is over.
  bool _tried = false;
  bool _missed = false, _shown = false, _done = false;

  @override
  void initState() {
    super.initState();
    if (widget.move case final m?) _lay(m);
  }

  void _lay(SealedMove m) {
    _position = Chess.fromSetup(Setup.parseFen(m.fen));
    _best = parseUciMove(_position, m.best);
    _last = switch (m.lastMove) {
      null => null,
      final u => NormalMove.fromUci(u),
    };
    _move = m;
  }

  Future<void> _open() async {
    if (_opening) return;
    setState(() {
      _opening = true;
      _error = null;
    });
    if (ref.read(settingsProvider).sound) Sounds.instance.open();
    Haptics.step();
    try {
      // Long enough for the flap to lift.
      final lifted = Future<void>.delayed(HMotion.of(context, _Envelope.lift));
      final m = await ref.read(coachProvider).openEnvelope();
      await lifted;
      if (!mounted) return;
      if (m == null) {
        await Navigator.maybePop(context);
        return;
      }
      setState(() => _lay(m));
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e;
          _opening = false;
        });
      }
    }
  }

  /// Tells the coach about the first try, once, and not for one looked at
  /// again.
  void _first({required bool found}) {
    if (_tried) return;
    _tried = true;
    final m = _move!;
    if (widget.move != null || m.found != null) return;
    unawaited(
      ref
          .read(coachProvider)
          .answerEnvelope(m, found: found)
          .catchError((Object e) => debugPrint('The try at the sealed move was not kept: $e')),
    );
  }

  void _play(NormalMove move) {
    final right = move == _best || _position.normalizeMove(move) == _position.normalizeMove(_best!);
    final sound = ref.read(settingsProvider).sound;
    _first(found: right);
    if (!right) {
      Haptics.error();
      if (sound) Sounds.instance.wrong();
      setState(() => _missed = true);
      return;
    }
    Haptics.brilliant();
    if (sound) Sounds.instance.correct(2);
    _finish();
  }

  void _show() {
    _first(found: false);
    _shown = true;
    if (ref.read(settingsProvider).sound) Sounds.instance.move();
    _finish();
  }

  void _finish() => setState(() {
    _done = true;
    _last = _best;
    _position = _position.play(_best!);
  });

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      leading: HIconButton(HIcons.close, tooltip: 'Close', onPressed: () => Navigator.maybePop(context)),
      title: Text('Sealed move', style: HType.headline),
    ),
    body: SafeArea(child: _move == null || _best == null ? _closed() : _board(_move!)),
  );

  Widget _closed() {
    final margin = HSpace.margin(context);
    return Column(
      children: [
        Expanded(
          child: Center(
            child: SingleChildScrollView(
              padding: EdgeInsets.symmetric(horizontal: margin),
              child: Column(
                children: [
                  Semantics(
                    button: true,
                    label: 'Open the envelope',
                    excludeSemantics: true,
                    onTap: _open,
                    child: GestureDetector(
                      onTap: _open,
                      child: _Envelope(open: _opening),
                    ),
                  ),
                  const SizedBox(height: HSpace.x6),
                  Semantics(
                    header: true,
                    child: Text('One move, sealed', style: HType.title1, textAlign: TextAlign.center),
                  ),
                  const SizedBox(height: HSpace.x2),
                  Text(
                    _error == null
                        ? 'It is a famous one, or one of your own. See if you find it.'
                        : coachErrorText(_error!),
                    style: HType.body.copyWith(color: HColors.textSecondary),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.all(margin),
          child: HButton('Open it', expand: true, onPressed: _opening ? null : _open),
        ),
      ],
    );
  }

  Widget _board(SealedMove m) {
    final settings = ref.watch(settingsProvider);
    final margin = HSpace.margin(context);
    final side = Chess.fromSetup(Setup.parseFen(m.fen)).turn;
    final san = _done ? Chess.fromSetup(Setup.parseFen(m.fen)).makeSan(_best!).$2 : '';
    final own = m.kind == SealedKind.own;
    final (String title, String text) = switch (_done) {
      false when _missed => ('Not that one', 'There is something stronger. Try again.'),
      false => ('${side == Side.white ? 'White' : 'Black'} to move', 'Find the move that was played.'),
      true => (_shown ? 'It was $san' : (_missed ? '$san, in the end' : '$san, at first sight'), m.story),
    };
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x4),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ChessBoard(
                        position: _position,
                        orientation: side,
                        theme: settings.boardTheme,
                        pieceSet: settings.pieceSet,
                        coordinates: settings.coordinates,
                        lastMove: _last,
                        onMove: _done ? null : _play,
                        semanticLabel: 'Sealed move, ${side == Side.white ? 'White' : 'Black'} to move',
                      ),
                      const SizedBox(height: HSpace.x5),
                      Text(m.title, style: HType.overline),
                      Text(m.detail, style: HType.caption),
                      const SizedBox(height: HSpace.x4),
                      Semantics(
                        liveRegion: true,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(title, style: HType.title2),
                            const SizedBox(height: HSpace.x1),
                            Text(text, style: HType.body.copyWith(color: _done ? null : HColors.textSecondary)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(margin, 0, margin, margin),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_done && own && m.game != null) ...[
                HButton(
                  'Open the game',
                  kind: HButtonKind.ghost,
                  expand: true,
                  onPressed: () => openSavedReview(context, ref, m.game!, ply: m.ply ?? 0),
                ),
                const SizedBox(height: HSpace.x3),
              ],
              if (_done)
                HButton('Done', expand: true, onPressed: () => Navigator.maybePop(context))
              else
                HButton('Show the move', kind: HButtonKind.ghost, expand: true, onPressed: _show),
            ],
          ),
        ),
      ],
    );
  }
}

class _Envelope extends StatelessWidget {
  const _Envelope({required this.open});
  final bool open;

  static const lift = Duration(milliseconds: 420);

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: open ? 1 : 0),
    duration: HMotion.of(context, lift),
    curve: Curves.easeInOutCubic,
    builder: (context, v, _) => CustomPaint(
      size: const Size.square(220),
      painter: EnvelopePainter(open: v),
    ),
  );
}

/// The sealed moves that were opened, as small boards.
class AlbumGroup extends StatelessWidget {
  const AlbumGroup(this.album, {super.key, this.all = false});
  final Album album;

  /// Every one of them, not only the last few.
  final bool all;

  static const _few = 6;

  @override
  Widget build(BuildContext context) {
    final a = album;
    final shown = all ? a.moves : a.moves.take(_few).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!all) const Padding(padding: EdgeInsets.symmetric(horizontal: 4), child: HOverline('Sealed moves')),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 2, 4, HSpace.x3),
          child: Text('${a.classics} of ${a.total} famous moves met', style: HType.caption),
        ),
        LayoutBuilder(
          builder: (context, c) {
            final columns = MediaQuery.textScalerOf(context).scale(1) > 1.4 ? 2 : 3;
            final width = (c.maxWidth - HSpace.x3 * (columns - 1)) / columns;
            return Wrap(
              spacing: HSpace.x3,
              runSpacing: HSpace.x4,
              children: [for (final m in shown) SizedBox(width: width, child: _AlbumTile(m, width))],
            );
          },
        ),
        if (!all && a.moves.length > _few) ...[
          const SizedBox(height: HSpace.x4),
          HGroup(
            children: [
              HRow(
                title: 'The whole album',
                value: '${a.moves.length}',
                onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => AlbumScreen(a))),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

class _AlbumTile extends ConsumerWidget {
  const _AlbumTile(this.move, this.size);
  final SealedMove move;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final board = ref.watch(settingsProvider.select((s) => (theme: s.boardTheme, set: s.pieceSet)));
    final m = move;
    final setup = m.fen.split(' ');
    void open() => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => SealedScreen(move: m)));
    return Semantics(
      button: true,
      label: '${m.title}. ${m.detail}.${(m.found ?? false) ? ' Found at the first try.' : ''}',
      excludeSemantics: true,
      onTap: open,
      child: InkWell(
        onTap: open,
        borderRadius: BorderRadius.circular(HRadius.board),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            MiniBoard.fen(
              m.fen,
              orientation: setup.length > 1 && setup[1] == 'b' ? Side.black : Side.white,
              theme: board.theme,
              pieceSet: board.set,
              size: size,
            ),
            const SizedBox(height: HSpace.x2),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(m.title, style: HType.caption, maxLines: 2, overflow: TextOverflow.ellipsis),
                ),
                if (m.found ?? false) Icon(HIcons.checkCircleFill, size: 16, color: HColors.win),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class AlbumScreen extends StatelessWidget {
  const AlbumScreen(this.album, {super.key});
  final Album album;

  @override
  Widget build(BuildContext context) {
    final margin = HSpace.margin(context);
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.back, tooltip: 'Back', onPressed: () => Navigator.maybePop(context)),
        title: Text('Sealed moves', style: HType.headline),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x12),
            child: AlbumGroup(album, all: true),
          ),
        ),
      ),
    );
  }
}
