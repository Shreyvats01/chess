import 'package:material_ui/material_ui.dart';

/// Board colour schemes (Settings → Board). Club is the app's own: the
/// green and cream of a tournament board.
enum BoardTheme {
  club('Club', Color(0xFFEDF0E4), Color(0xFF6E9A83), Color(0x85EBCB5B)),
  stone('Stone', Color(0xFFE9E2D4), Color(0xFFAE9F8A), Color(0x80E8C770)),
  sage('Sage', Color(0xFFE3E6D3), Color(0xFF8C9C76), Color(0x80E3CF6A)),
  walnut('Walnut', Color(0xFFEBD9BE), Color(0xFFA97E5A), Color(0x80EBC35C)),
  slate('Slate', Color(0xFFDDE2E4), Color(0xFF7F8E98), Color(0x80D9C878));

  const BoardTheme(this.label, this.light, this.dark, this.highlight);
  final String label;
  final Color light, dark;

  /// Last-move and selection tint.
  final Color highlight;
}
