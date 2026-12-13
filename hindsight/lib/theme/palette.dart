import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';

/// Hindsight's colours. Charcoal surfaces, white text, a violet accent and
/// the classification badge colours from the brief.
abstract final class Palette {
  static const background = Color(0xFF1E1F22);
  static const surface = Color(0xFF292A2E);
  static const surfaceHigh = Color(0xFF333439);
  static const outline = Color(0xFF45464C);
  static const text = Color(0xFFF2F2F3);
  static const textMuted = Color(0xFFA9ABB1);
  static const accent = Color(0xFF7C6CF2);
  static const accentDark = Color(0xFF5B4BD6);
  static const graphWhite = Color(0xFFECECEC);
  static const graphBlack = Color(0xFF3B3C41);
  static const arrow = Color(0xCC5FB443);

  static Color of(MoveClass c) => switch (c) {
    MoveClass.best => const Color(0xFF6DBE45),
    MoveClass.excellent => const Color(0xFF8FCB5A),
    MoveClass.good => const Color(0xFF9DB58A),
    MoveClass.inaccuracy => const Color(0xFFF2C230),
    MoveClass.mistake => const Color(0xFFF08A24),
    MoveClass.blunder => const Color(0xFFD93838),
    MoveClass.brilliant => const Color(0xFF26C2A3),
    MoveClass.great => const Color(0xFF4A90D9),
    MoveClass.book => const Color(0xFFA88865),
    MoveClass.miss => const Color(0xFFE5605A),
    MoveClass.forced => const Color(0xFF9AA0A6),
  };
}

/// Board colour schemes (Advanced Settings → Board theme).
enum BoardTheme {
  green('Green', Color(0xFFE8ECCB), Color(0xFF6F9553)),
  brown('Brown', Color(0xFFEBD8B8), Color(0xFFAA815B)),
  blue('Blue', Color(0xFFDDE5EB), Color(0xFF7E9AAF));

  const BoardTheme(this.label, this.light, this.dark);
  final String label;
  final Color light, dark;
}
