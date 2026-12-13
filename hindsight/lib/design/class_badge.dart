import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';

import 'icons.dart';
import 'tokens.dart';

/// The symbol inside a badge: always a glyph as well as a colour.
sealed class _Glyph {
  const _Glyph();
}

class _Text extends _Glyph {
  const _Text(this.text);
  final String text;
}

class _Icon extends _Glyph {
  const _Icon(this.icon, [this.scale = 0.62]);
  final IconData icon;
  final double scale;
}

_Glyph _glyph(MoveClass c) => switch (c) {
  MoveClass.brilliant => const _Text('!!'),
  MoveClass.great => const _Text('!'),
  MoveClass.best => const _Icon(HIcons.starFill),
  MoveClass.excellent => const _Icon(HIcons.checksBold, 0.6),
  MoveClass.good => const _Icon(HIcons.checkBold, 0.58),
  MoveClass.book => const _Icon(HIcons.bookFill, 0.6),
  MoveClass.inaccuracy => const _Text('?!'),
  MoveClass.mistake => const _Text('?'),
  MoveClass.miss => const _Icon(HIcons.xBold, 0.56),
  MoveClass.blunder => const _Text('??'),
  MoveClass.forced => const _Icon(HIcons.arrowRightBold, 0.56),
};

/// A round classification badge.
class ClassBadge extends StatelessWidget {
  const ClassBadge(this.moveClass, {super.key, this.size = 22, this.ring = false});

  final MoveClass moveClass;
  final double size;

  /// A graphite ring that separates the badge from the board.
  final bool ring;

  @override
  Widget build(BuildContext context) {
    final glyph = _glyph(moveClass);
    return Semantics(
      label: moveClass.label,
      excludeSemantics: true,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: HColors.ofClass(moveClass),
          shape: BoxShape.circle,
          border: ring ? Border.all(color: const Color(0xE6121110), width: size * 0.08) : null,
        ),
        alignment: Alignment.center,
        child: switch (glyph) {
          _Icon(:final icon, :final scale) => Icon(icon, size: size * scale * (ring ? 0.9 : 1), color: Colors.white),
          _Text(:final text) => Text(
            text,
            textScaler: TextScaler.noScaling,
            style: TextStyle(
              fontFamily: HType.family,
              color: Colors.white,
              fontWeight: FontWeight.w700,
              fontSize: size * (text.length > 1 ? 0.48 : 0.58) * (ring ? 0.9 : 1),
              height: 1,
              letterSpacing: text.length > 1 ? size * 0.02 : 0,
              // Geist joins "!!" into one glyph; keep the two marks.
              fontFeatures: const [FontFeature.disable('liga'), FontFeature.disable('calt')],
            ),
          ),
        },
      ),
    );
  }
}

/// A small coloured dot for dense places (move chips, graph legends).
class ClassDot extends StatelessWidget {
  const ClassDot(this.moveClass, {super.key, this.size = 8});
  final MoveClass moveClass;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(color: HColors.ofClass(moveClass), shape: BoxShape.circle),
  );
}
