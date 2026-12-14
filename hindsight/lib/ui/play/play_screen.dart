import 'package:material_ui/material_ui.dart';

import '../../design/design.dart';

/// Play: games against the engine with the coach beside you. Coming next.
class PlayScreen extends StatelessWidget {
  const PlayScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final margin = HSpace.margin(context);
    return Scaffold(
      appBar: AppBar(centerTitle: false, titleSpacing: margin, title: Text('Play', style: HType.title2)),
      body: Center(
        child: Padding(
          padding: EdgeInsets.all(margin + HSpace.x4),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(HIcons.sword, size: 48, color: HColors.textSecondary),
              const SizedBox(height: HSpace.x4),
              Text('Play with your coach', style: HType.title1, textAlign: TextAlign.center),
              const SizedBox(height: HSpace.x2),
              Text(
                'Coming next: games against the engine at your level, with a blunder check before you move, '
                'hints when you ask, and a review that feeds your training.',
                style: HType.body.copyWith(color: HColors.textSecondary),
                textAlign: TextAlign.center,
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
