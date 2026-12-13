import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';

import '../../theme/palette.dart';

/// Glyph shown inside a badge: always a symbol as well as a colour.
enum _GlyphKind { text, icon }

(_GlyphKind, String?, IconData?) _glyph(MoveClass c) => switch (c) {
  MoveClass.brilliant => (_GlyphKind.text, '!!', null),
  MoveClass.great => (_GlyphKind.text, '!', null),
  MoveClass.best => (_GlyphKind.icon, null, Icons.star_rounded),
  MoveClass.excellent => (_GlyphKind.icon, null, Icons.thumb_up_alt_rounded),
  MoveClass.good => (_GlyphKind.icon, null, Icons.check_rounded),
  MoveClass.book => (_GlyphKind.icon, null, Icons.menu_book_rounded),
  MoveClass.inaccuracy => (_GlyphKind.text, '?!', null),
  MoveClass.mistake => (_GlyphKind.text, '?', null),
  MoveClass.miss => (_GlyphKind.icon, null, Icons.close_rounded),
  MoveClass.blunder => (_GlyphKind.text, '??', null),
  MoveClass.forced => (_GlyphKind.icon, null, Icons.arrow_forward_rounded),
};

/// A round classification badge.
class ClassBadge extends StatelessWidget {
  const ClassBadge(this.moveClass, {super.key, this.size = 22, this.outline = false});

  final MoveClass moveClass;
  final double size;
  final bool outline;

  @override
  Widget build(BuildContext context) {
    final (kind, text, icon) = _glyph(moveClass);
    return Semantics(
      label: moveClass.label,
      excludeSemantics: true,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: Palette.of(moveClass),
          shape: BoxShape.circle,
          border: outline ? Border.all(color: Colors.white, width: size * 0.07) : null,
          boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 3, offset: Offset(0, 1))],
        ),
        alignment: Alignment.center,
        child: kind == _GlyphKind.icon
            ? Icon(icon, size: size * 0.66, color: Colors.white)
            : Text(
                text!,
                textScaler: TextScaler.noScaling,
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w900,
                  fontSize: size * (text.length > 1 ? 0.48 : 0.6),
                  height: 1,
                  letterSpacing: -0.5,
                ),
              ),
      ),
    );
  }
}

/// A phase verdict icon: a badge, or "—" when the phase has no grade.
class PhaseIcon extends StatelessWidget {
  const PhaseIcon(this.moveClass, {super.key, this.size = 30});
  final MoveClass? moveClass;
  final double size;

  @override
  Widget build(BuildContext context) => moveClass == null
      ? SizedBox(
          width: size,
          height: size,
          child: const Center(child: Text('—', style: TextStyle(color: Palette.textMuted, fontSize: 18))),
        )
      : ClassBadge(moveClass!, size: size);
}
