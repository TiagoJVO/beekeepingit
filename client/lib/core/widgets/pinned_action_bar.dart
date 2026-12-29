import 'package:material_ui/material_ui.dart';

import '../../theming/brand_dimens.dart';

/// The save button of a form outside the app shell, kept in sight while the
/// fields scroll (FR-UX-1, FR-AX-1, #1042). For `Scaffold.bottomNavigationBar`:
/// the body then ends above it, and so does a toast.
class PinnedActionBar extends StatelessWidget {
  const PinnedActionBar({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    // A Scaffold leaves this slot under the keyboard, so the bar lifts itself.
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: keyboard),
      child: SafeArea(
        top: false,
        child: Align(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: BrandDimens.maxWidthContent,
              // Never most of a short screen: very large text scrolls here.
              maxHeight: (MediaQuery.sizeOf(context).height - keyboard) / 2,
            ),
            // A list, not a `SingleChildScrollView`, so that the screen keeps
            // one of those for its fields.
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
              children: [child],
            ),
          ),
        ),
      ),
    );
  }
}
