import 'package:material_ui/material_ui.dart';

import 'tokens.dart';

enum HButtonKind {
  /// Ivory fill, graphite text: one per screen.
  primary,

  /// Hairline outline on a raised tone.
  ghost,

  /// Text only.
  text,
}

/// The app's button. Primary is ivory; ghost and text are neutral.
class HButton extends StatelessWidget {
  const HButton(
    this.label, {
    super.key,
    required this.onPressed,
    this.icon,
    this.kind = HButtonKind.primary,
    this.expand = false,
    this.compact = false,
    this.loading = false,
    this.semanticLabel,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final HButtonKind kind;
  final bool expand, compact, loading;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null && !loading;
    final (bg, fg, border) = switch (kind) {
      HButtonKind.primary => (HColors.primary, HColors.onPrimary, null),
      HButtonKind.ghost => (HColors.raised, HColors.text, HColors.hairline),
      HButtonKind.text => (Colors.transparent, HColors.text, null),
    };
    final height = compact ? 44.0 : 52.0;
    final style = HType.headline.copyWith(fontSize: compact ? 15 : 16, color: fg);
    final content = loading
        ? SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2, color: fg))
        : Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (icon != null) Icon(icon, size: 19, color: fg),
              if (icon != null && label.isNotEmpty) const SizedBox(width: 8),
              if (label.isNotEmpty) Flexible(child: Text(label, style: style, maxLines: 1, overflow: TextOverflow.ellipsis)),
            ],
          );
    return Semantics(
      button: true,
      enabled: enabled,
      label: semanticLabel,
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 120),
        opacity: enabled || loading ? 1 : 0.38,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: height, minWidth: expand ? double.infinity : 44),
          child: Material(
            color: bg,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(HRadius.button),
              side: border == null ? BorderSide.none : BorderSide(color: border),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: enabled ? onPressed : null,
              splashColor: kind == HButtonKind.primary ? const Color(0x22000000) : const Color(0x14FFFFFF),
              highlightColor: kind == HButtonKind.primary ? const Color(0x14000000) : const Color(0x0AFFFFFF),
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: label.isEmpty ? 8 : (kind == HButtonKind.text || compact ? 12 : 14), vertical: 10),
                child: Center(widthFactor: expand ? null : 1, child: content),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A 44 × 44 icon button in the neutral style.
class HIconButton extends StatelessWidget {
  const HIconButton(this.icon, {super.key, required this.onPressed, required this.tooltip, this.color, this.size = 22});

  final IconData icon;
  final VoidCallback? onPressed;
  final String tooltip;
  final Color? color;
  final double size;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    onPressed: onPressed,
    icon: Icon(icon, size: size),
    color: color ?? HColors.text,
    disabledColor: HColors.textTertiary.withValues(alpha: 0.5),
    style: IconButton.styleFrom(minimumSize: const Size(44, 44), padding: EdgeInsets.zero),
  );
}
