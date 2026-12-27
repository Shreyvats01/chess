import 'package:material_ui/material_ui.dart';

import 'buttons.dart';
import 'icons.dart';
import 'tokens.dart';

/// Opens a bottom sheet in the app style: a grabber, an optional title
/// and close button, and content that scrolls when tall.
Future<T?> showHSheet<T>(
  BuildContext context, {
  String? title,
  String? subtitle,
  required WidgetBuilder builder,
  bool scrollable = true,
}) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    sheetAnimationStyle: AnimationStyle(
      duration: HMotion.of(context, HMotion.sheet),
      reverseDuration: HMotion.of(context, const Duration(milliseconds: 200)),
      curve: HMotion.emphasized,
    ),
    builder: (context) => HSheetBody(
      title: title,
      subtitle: subtitle,
      scrollable: scrollable,
      child: Builder(builder: builder),
    ),
  );
}

class HSheetBody extends StatelessWidget {
  const HSheetBody({super.key, this.title, this.subtitle, required this.child, this.scrollable = true});

  final String? title, subtitle;
  final Widget child;
  final bool scrollable;

  @override
  Widget build(BuildContext context) {
    final margin = HSpace.margin(context);
    final bottom = MediaQuery.paddingOf(context).bottom + MediaQuery.viewInsetsOf(context).bottom;
    final body = Padding(padding: EdgeInsets.fromLTRB(margin, 0, margin, HSpace.x6 + bottom), child: child);
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.88, maxWidth: 640),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              margin: const EdgeInsets.only(top: 8, bottom: 4),
              width: 36,
              height: 4,
              decoration: BoxDecoration(color: HColors.hairlineStrong, borderRadius: BorderRadius.circular(2)),
            ),
          ),
          if (title != null)
            Padding(
              padding: EdgeInsets.fromLTRB(margin, HSpace.x2, 8, HSpace.x3),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Semantics(header: true, child: Text(title!, style: HType.title2)),
                        ),
                        if (subtitle != null) ...[
                          const SizedBox(height: 2),
                          Text(subtitle!, style: HType.callout.copyWith(color: HColors.textSecondary)),
                        ],
                      ],
                    ),
                  ),
                  HIconButton(
                    HIcons.close,
                    tooltip: 'Close',
                    color: HColors.textSecondary,
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            )
          else
            const SizedBox(height: HSpace.x3),
          if (scrollable) Flexible(child: SingleChildScrollView(child: body)) else Flexible(child: body),
        ],
      ),
    );
  }
}
