import 'package:material_ui/material_ui.dart';

import 'icons.dart';
import 'tokens.dart';

/// A section's heading ("Key moves").
class HOverline extends StatelessWidget {
  const HOverline(this.text, {super.key, this.trailing});
  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: Row(
      children: [
        Expanded(child: Text(text, style: HType.overline)),
        ?trailing,
      ],
    ),
  );
}

/// A grouped list: rows on the surface tone, hairlines between them.
class HGroup extends StatelessWidget {
  const HGroup({super.key, required this.children, this.label, this.footer});

  final List<Widget> children;
  final String? label;
  final String? footer;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (label != null) Padding(padding: const EdgeInsets.fromLTRB(4, 0, 4, HSpace.x2), child: HOverline(label!)),
      DecoratedBox(
        decoration: BoxDecoration(
          color: HColors.surface,
          borderRadius: BorderRadius.circular(HRadius.card),
          border: Border.all(color: HColors.hairline),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(HRadius.card),
          // The rows' ink is painted here, inside the rounded corners.
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              children: [
                for (var i = 0; i < children.length; i++) ...[
                  if (i > 0) const Divider(height: 1, indent: HSpace.x4),
                  children[i],
                ],
              ],
            ),
          ),
        ),
      ),
      if (footer != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(4, HSpace.x2, 4, 0),
          child: Text(footer!, style: HType.caption.copyWith(color: HColors.textTertiary)),
        ),
    ],
  );
}

/// A plain row: optional leading, title and subtitle, a value and a
/// chevron when tappable.
class HRow extends StatelessWidget {
  const HRow({
    super.key,
    required this.title,
    this.subtitle,
    this.leading,
    this.value,
    this.trailing,
    this.onTap,
    this.chevron,
    this.destructive = false,
    this.semanticLabel,
  });

  final String title;
  final String? subtitle;
  final Widget? leading;
  final String? value;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool? chevron;
  final bool destructive;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final showChevron = chevron ?? onTap != null;
    return Semantics(
      button: onTap != null,
      label: semanticLabel,
      child: InkWell(
        onTap: onTap,
        highlightColor: HColors.press,
        splashColor: HColors.press,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: HSpace.x4, vertical: HSpace.x3),
            child: Row(
              children: [
                if (leading != null) ...[leading!, const SizedBox(width: HSpace.x3)],
                Expanded(
                  flex: 3,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(title, style: HType.body.copyWith(color: destructive ? HColors.danger : HColors.text)),
                      if (subtitle != null) ...[const SizedBox(height: 2), Text(subtitle!, style: HType.caption)],
                    ],
                  ),
                ),
                if (value != null) ...[
                  const SizedBox(width: HSpace.x3),
                  Flexible(
                    flex: 2,
                    child: Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: Text(
                        value!,
                        textAlign: TextAlign.end,
                        style: HType.callout.copyWith(color: HColors.textSecondary),
                      ),
                    ),
                  ),
                ],
                if (trailing != null) ...[const SizedBox(width: HSpace.x3), trailing!],
                if (showChevron) ...[
                  const SizedBox(width: HSpace.x2),
                  Icon(HIcons.chevron, size: 16, color: HColors.textTertiary),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A row with a switch.
class HSwitchRow extends StatelessWidget {
  const HSwitchRow({super.key, required this.title, this.subtitle, required this.value, required this.onChanged});

  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: HRow(
      title: title,
      subtitle: subtitle,
      chevron: false,
      onTap: onChanged == null ? null : () => onChanged!(!value),
      trailing: Switch(value: value, onChanged: onChanged),
    ),
  );
}

/// A choice in a sheet: title, optional subtitle, and a check when chosen.
class HChoiceRow extends StatelessWidget {
  const HChoiceRow({
    super.key,
    required this.title,
    this.subtitle,
    required this.selected,
    required this.onTap,
    this.leading,
  });

  final String title;
  final String? subtitle;
  final bool selected;
  final VoidCallback onTap;
  final Widget? leading;

  @override
  Widget build(BuildContext context) => Semantics(
    selected: selected,
    inMutuallyExclusiveGroup: true,
    child: HRow(
      title: title,
      subtitle: subtitle,
      leading: leading,
      chevron: false,
      onTap: onTap,
      trailing: AnimatedOpacity(
        duration: const Duration(milliseconds: 120),
        opacity: selected ? 1 : 0,
        child: Icon(HIcons.checkBold, size: 18, color: HColors.accent),
      ),
    ),
  );
}
