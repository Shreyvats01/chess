import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';

/// Hindsight's colours: ivory on warm graphite. Chroma is reserved for
/// classifications and results; everything else is neutral.
abstract final class HColors {
  static const bg = Color(0xFF121110);
  static const surface = Color(0xFF1A1917);
  static const raised = Color(0xFF23221F);
  static const overlay = Color(0xFF2E2C29);
  static const hairline = Color(0x14FFFFFF);
  static const hairlineStrong = Color(0x24FFFFFF);

  static const text = Color(0xFFF4F1EA);
  static const textSecondary = Color(0xFFABA59C);
  static const textTertiary = Color(0xFF77716A);

  /// Primary buttons are ivory with graphite text.
  static const primary = text;
  static const onPrimary = bg;

  static const win = Color(0xFF6DBE45);
  static const loss = Color(0xFFD93838);
  static const draw = Color(0xFF9AA0A6);
  static const danger = Color(0xFFE5605A);

  /// Side swatches (player chips, the eval bar).
  static const whiteSide = Color(0xFFF4F1EA);
  static const blackSide = Color(0xFF3A3835);

  /// Eval graph fills.
  static const graphWhite = Color(0xFFE9E4DA);
  static const graphBlack = Color(0xFF1F1E1C);

  static const arrow = Color(0xD96DBE45);
  static const exploreArrow = Color(0xB3F4F1EA);

  /// Classification colours from the brief.
  static Color ofClass(MoveClass c) => switch (c) {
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

/// Type scale (Geist, tabular numerals everywhere).
abstract final class HType {
  static const family = 'Geist';
  static const mono = 'GeistMono';
  static const _tnum = [FontFeature.tabularFigures()];

  static TextStyle _s(double size, double line, FontWeight w, double tracking, [Color color = HColors.text]) => TextStyle(
    fontFamily: family,
    fontSize: size,
    height: line / size,
    fontWeight: w,
    letterSpacing: tracking,
    color: color,
    fontFeatures: _tnum,
    leadingDistribution: TextLeadingDistribution.even,
  );

  static final display = _s(48, 52, FontWeight.w600, -1.5);
  static final title1 = _s(28, 34, FontWeight.w600, -0.6);
  static final title2 = _s(21, 28, FontWeight.w600, -0.3);
  static final headline = _s(17, 24, FontWeight.w600, -0.1);
  static final body = _s(15, 22, FontWeight.w400, 0);
  static final callout = _s(14, 20, FontWeight.w500, 0);
  static final caption = _s(12, 16, FontWeight.w500, 0.1, HColors.textSecondary);
  static final overline = _s(11, 14, FontWeight.w600, 0.8, HColors.textTertiary);
  static final monoBody = const TextStyle(fontFamily: mono, fontSize: 14, height: 1.5, color: HColors.text);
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
  static const button = 12.0;
  static const sheet = 20.0;
  static const chip = 8.0;
  static const board = 6.0;
  static const card = 16.0;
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
