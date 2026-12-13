import 'package:material_ui/material_ui.dart';

/// The app's icons in one place: Phosphor (MIT licence), bundled as fonts
/// in assets/fonts. Regular weight for UI, Fill and Bold for badges.
abstract final class HIcons {
  static const _r = 'PhosphorRegular';
  static const _f = 'PhosphorFill';
  static const _b = 'PhosphorBold';

  static const IconData settings = IconData(0xe272, fontFamily: _r);
  static const IconData sliders = IconData(0xe434, fontFamily: _r);
  static const IconData back = IconData(0xe138, fontFamily: _r, matchTextDirection: true);
  static const IconData forward = IconData(0xe13a, fontFamily: _r, matchTextDirection: true);
  static const IconData first = IconData(0xe132, fontFamily: _r, matchTextDirection: true);
  static const IconData last = IconData(0xe130, fontFamily: _r, matchTextDirection: true);
  static const IconData chevron = IconData(0xe13a, fontFamily: _r, matchTextDirection: true);
  static const IconData down = IconData(0xe136, fontFamily: _r);
  static const IconData close = IconData(0xe4f6, fontFamily: _r);
  static const IconData plus = IconData(0xe3d4, fontFamily: _r);
  static const IconData paste = IconData(0xe198, fontFamily: _r);
  static const IconData file = IconData(0xe61e, fontFamily: _r);
  static const IconData globe = IconData(0xe288, fontFamily: _r);
  static const IconData search = IconData(0xe30c, fontFamily: _r);
  static const IconData flip = IconData(0xe098, fontFamily: _r);
  static const IconData more = IconData(0xe1fe, fontFamily: _r);
  static const IconData star = IconData(0xe46a, fontFamily: _r);
  static const IconData starFill = IconData(0xe46a, fontFamily: _f);
  static const IconData retry = IconData(0xe038, fontFamily: _r);
  static const IconData rerun = IconData(0xe094, fontFamily: _r);
  static const IconData lightbulb = IconData(0xe2dc, fontFamily: _r);
  static const IconData eye = IconData(0xe220, fontFamily: _r);
  static const IconData play = IconData(0xe3d0, fontFamily: _r);
  static const IconData undo = IconData(0xe08a, fontFamily: _r);
  static const IconData trash = IconData(0xe4a6, fontFamily: _r);
  static const IconData book = IconData(0xe8f2, fontFamily: _r);
  static const IconData clock = IconData(0xe19a, fontFamily: _r);
  static const IconData lightning = IconData(0xe2de, fontFamily: _r);
  static const IconData timer = IconData(0xe492, fontFamily: _r);
  static const IconData hourglass = IconData(0xe2b8, fontFamily: _r);
  static const IconData cpu = IconData(0xe610, fontFamily: _r);
  static const IconData info = IconData(0xe2ce, fontFamily: _r);
  static const IconData check = IconData(0xe182, fontFamily: _r);
  static const IconData warning = IconData(0xe4e0, fontFamily: _r);
  static const IconData compass = IconData(0xe1c8, fontFamily: _r);
  static const IconData list = IconData(0xe2f2, fontFamily: _r);
  static const IconData copy = IconData(0xe1ca, fontFamily: _r);
  static const IconData sound = IconData(0xe44a, fontFamily: _r);
  static const IconData database = IconData(0xe1de, fontFamily: _r);
  static const IconData target = IconData(0xe47c, fontFamily: _r);
  static const IconData flag = IconData(0xe244, fontFamily: _r);
  static const IconData horse = IconData(0xe2b0, fontFamily: _r);
  static const IconData crown = IconData(0xe616, fontFamily: _r);
  static const IconData user = IconData(0xe4c2, fontFamily: _r);

  // Badge glyphs.
  static const IconData bookFill = IconData(0xe0e6, fontFamily: _f);
  static const IconData checksBold = IconData(0xe53a, fontFamily: _b);
  static const IconData checkBold = IconData(0xe182, fontFamily: _b);
  static const IconData xBold = IconData(0xe4f6, fontFamily: _b);
  static const IconData arrowRightBold = IconData(0xe06c, fontFamily: _b);
}
