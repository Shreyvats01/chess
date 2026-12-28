import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';

/// One appearance: every colour the app uses, by what it is for.
class HPalette {
  const HPalette({
    required this.brightness,
    required this.bg,
    required this.surface,
    required this.raised,
    required this.overlay,
    required this.hairline,
    required this.hairlineStrong,
    required this.text,
    required this.textSecondary,
    required this.textTertiary,
    required this.primary,
    required this.onPrimary,
    required this.accent,
    required this.accentSoft,
    required this.brass,
    required this.felt,
    required this.win,
    required this.loss,
    required this.draw,
    required this.danger,
    required this.warning,
    required this.blackSide,
    required this.graphWhite,
    required this.graphBlack,
    required this.press,
  });

  final Brightness brightness;
  final Color bg, surface, raised, overlay, hairline, hairlineStrong;
  final Color text, textSecondary, textTertiary;
  final Color primary, onPrimary, accent, accentSoft, brass, felt;
  final Color win, loss, draw, danger, warning;
  final Color blackSide, graphWhite, graphBlack, press;

  /// Porcelain, ink and the deep green of a tournament board.
  static const light = HPalette(
    brightness: Brightness.light,
    bg: Color(0xFFF4F7F5),
    surface: Color(0xFFFFFFFF),
    raised: Color(0xFFEDF2EF),
    overlay: Color(0xFFDFE7E2),
    hairline: Color(0x1A0F2A1F),
    hairlineStrong: Color(0x330F2A1F),
    text: Color(0xFF0E1A15),
    textSecondary: Color(0xFF4C5B54),
    textTertiary: Color(0xFF65736C),
    primary: Color(0xFF0F4C3A),
    onPrimary: Color(0xFFFFFFFF),
    accent: Color(0xFF0F4C3A),
    accentSoft: Color(0xFFDCEBE4),
    brass: Color(0xFFB9852C),
    felt: Color(0xFF0F4C3A),
    win: Color(0xFF1F7A4D),
    loss: Color(0xFFC2352E),
    draw: Color(0xFF6B7672),
    danger: Color(0xFFBF3A32),
    warning: Color(0xFFB35A0C),
    blackSide: Color(0xFF26302B),
    graphWhite: Color(0xFFFFFFFF),
    graphBlack: Color(0xFF3A4741),
    press: Color(0x0F0F2A1F),
  );

  /// The same room with the lights down.
  static const dark = HPalette(
    brightness: Brightness.dark,
    bg: Color(0xFF0C1210),
    surface: Color(0xFF141C19),
    raised: Color(0xFF1C2622),
    overlay: Color(0xFF2A3731),
    hairline: Color(0x17FFFFFF),
    hairlineStrong: Color(0x2BFFFFFF),
    text: Color(0xFFECF2EE),
    textSecondary: Color(0xFFA6B5AE),
    textTertiary: Color(0xFF82918A),
    primary: Color(0xFFCDE9DC),
    onPrimary: Color(0xFF0B231A),
    accent: Color(0xFF8CCFB1),
    accentSoft: Color(0xFF1E3A2F),
    brass: Color(0xFFDDB267),
    felt: Color(0xFF123E31),
    win: Color(0xFF6CC795),
    loss: Color(0xFFE0605A),
    draw: Color(0xFF9AA8A1),
    danger: Color(0xFFEC7A73),
    warning: Color(0xFFF0A050),
    blackSide: Color(0xFF3A4741),
    graphWhite: Color(0xFFE6ECE8),
    graphBlack: Color(0xFF26302B),
    press: Color(0x12FFFFFF),
  );
}

/// The colours of the appearance in use. Strong colours are kept for the
/// classifications and results; the rest is ink, porcelain and one green.
abstract final class HColors {
  /// Set by the app before it builds; see `HindsightApp`.
  static HPalette palette = HPalette.light;

  static bool get isDark => palette.brightness == Brightness.dark;

  static Color get bg => palette.bg;
  static Color get surface => palette.surface;
  static Color get raised => palette.raised;
  static Color get overlay => palette.overlay;
  static Color get hairline => palette.hairline;
  static Color get hairlineStrong => palette.hairlineStrong;

  static Color get text => palette.text;
  static Color get textSecondary => palette.textSecondary;
  static Color get textTertiary => palette.textTertiary;

  static Color get primary => palette.primary;
  static Color get onPrimary => palette.onPrimary;

  /// What is chosen or under way: the active tab, a switch that is on.
  static Color get accent => palette.accent;
  static Color get accentSoft => palette.accentSoft;

  /// Streaks, goals and stars.
  static Color get brass => palette.brass;

  /// What stands on brass: white on the dark one, ink on the light one.
  static Color get onBrass => isDark ? const Color(0xFF26262A) : const Color(0xFFFFFFFF);

  /// The green panel, one on a screen, and the ink on it.
  static Color get felt => palette.felt;
  static const onFelt = Color(0xFFF4FAF7);
  static const onFeltSoft = Color(0xFFB9D6CA);
  static const onFeltFaint = Color(0x24FFFFFF);
  static const onFeltBrass = Color(0xFFE9BE6B);

  static Color get win => palette.win;
  static Color get loss => palette.loss;
  static Color get draw => palette.draw;
  static Color get danger => palette.danger;
  static Color get warning => palette.warning;

  /// Side swatches (player chips, the eval bar).
  static const whiteSide = Color(0xFFFFFFFF);
  static Color get blackSide => palette.blackSide;

  /// Eval graph fills.
  static Color get graphWhite => palette.graphWhite;
  static Color get graphBlack => palette.graphBlack;

  /// Under a finger.
  static Color get press => palette.press;

  static const arrow = Color(0xE05AA83A);
  static const exploreArrow = Color(0xB33E82CC);

  /// Classification colours, the same in both appearances: white glyphs
  /// read on every one of them.
  static Color ofClass(MoveClass c) => switch (c) {
    MoveClass.best => const Color(0xFF5AA83A),
    MoveClass.excellent => const Color(0xFF78AE48),
    MoveClass.good => const Color(0xFF7F9C70),
    MoveClass.inaccuracy => const Color(0xFFE3A91C),
    MoveClass.mistake => const Color(0xFFE67A1E),
    MoveClass.blunder => const Color(0xFFD23B36),
    MoveClass.brilliant => const Color(0xFF17A38A),
    MoveClass.great => const Color(0xFF3E82CC),
    MoveClass.book => const Color(0xFF9C7B57),
    MoveClass.miss => const Color(0xFFE0605A),
    MoveClass.forced => const Color(0xFF86918C),
  };

  /// A classification colour for text: darker on light, lighter on dark.
  static Color ofClassText(MoveClass c) =>
      Color.lerp(ofClass(c), isDark ? const Color(0xFFFFFFFF) : const Color(0xFF000000), isDark ? 0.3 : 0.32)!;
}

/// The fields of the badges, muted like the enamel of an old pin, and the
/// same in both appearances. Only a badge uses them: the colour says what kind
/// of training it is about, which the page also says in words, and never how
/// good something was.
abstract final class HEnamel {
  static const green = Color(0xFF1F5B47);
  static const blue = Color(0xFF2B4C77);
  static const plum = Color(0xFF5E3D66);
  static const umber = Color(0xFF7D4B26);
  static const slate = Color(0xFF2E3B42);
}

/// Type scale (Geist, tabular numerals everywhere).
abstract final class HType {
  static const family = 'Geist';
  static const mono = 'GeistMono';
  static const _tnum = [FontFeature.tabularFigures()];

  static TextStyle _s(double size, double line, FontWeight w, double tracking, [Color? color]) => TextStyle(
    fontFamily: family,
    fontSize: size,
    height: line / size,
    fontWeight: w,
    letterSpacing: tracking,
    color: color ?? HColors.text,
    fontFeatures: _tnum,
    leadingDistribution: TextLeadingDistribution.even,
  );

  static TextStyle get display => _s(52, 56, FontWeight.w600, -2);
  static TextStyle get title1 => _s(30, 36, FontWeight.w600, -0.9);
  static TextStyle get title2 => _s(21, 28, FontWeight.w600, -0.4);
  static TextStyle get headline => _s(17, 24, FontWeight.w600, -0.2);
  static TextStyle get body => _s(15, 22, FontWeight.w400, 0);
  static TextStyle get callout => _s(14, 20, FontWeight.w500, 0);
  static TextStyle get caption => _s(12.5, 17, FontWeight.w500, 0, HColors.textSecondary);

  /// Section labels: a small heading in sentence case.
  static TextStyle get overline => _s(14, 20, FontWeight.w600, -0.1, HColors.textSecondary);
  static TextStyle get monoBody => TextStyle(fontFamily: mono, fontSize: 14, height: 1.5, color: HColors.text);
}

/// 4-pt spacing grid.
abstract final class HSpace {
  static const x1 = 4.0;
  static const x2 = 8.0;
  static const x3 = 12.0;
  static const x4 = 16.0;
  static const x5 = 20.0;
  static const x6 = 24.0;
  static const x8 = 32.0;
  static const x12 = 48.0;

  /// Screen side margin: 20 on phones, 32 on tablets.
  static double margin(BuildContext context) => MediaQuery.sizeOf(context).shortestSide >= 600 ? x8 : x5;
}

abstract final class HRadius {
  static const button = 14.0;
  static const sheet = 28.0;
  static const chip = 10.0;
  static const board = 8.0;
  static const card = 20.0;
  static const panel = 24.0;
}

/// Motion: durations collapse to zero when the system asks for reduced
/// motion.
abstract final class HMotion {
  static const pieceSlide = Duration(milliseconds: 160);
  static const badgePop = Duration(milliseconds: 150);
  static const evalBar = Duration(milliseconds: 220);
  static const coach = Duration(milliseconds: 180);
  static const countUp = Duration(milliseconds: 700);
  static const sheet = Duration(milliseconds: 260);
  static const page = Duration(milliseconds: 300);

  static const emphasized = Cubic(0.05, 0.7, 0.1, 1.0);

  static bool reduced(BuildContext context) => MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  static Duration of(BuildContext context, Duration d) => reduced(context) ? Duration.zero : d;
}
