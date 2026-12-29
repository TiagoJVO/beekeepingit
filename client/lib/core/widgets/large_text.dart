import 'package:material_ui/material_ui.dart';

/// Whether the text is enlarged so much that two pieces of it side by side
/// would cut each other, and go one below the other instead (FR-AX-1, D-18).
bool isLargeText(BuildContext context) =>
    MediaQuery.textScalerOf(context).scale(10) > 13;

/// The words of a [FloatingActionButton.extended], drawn smaller when they
/// would push the button off the screen: Flutter gives them no width limit.
class FabLabel extends StatelessWidget {
  const FabLabel(this.text, {super.key});

  final String text;

  /// The button's margins to the screen (16 each), its own padding (20 each),
  /// and its icon with the gap after it (24 + 8).
  static const _notLabel = 104.0;

  @override
  Widget build(BuildContext context) {
    final free =
        MediaQuery.sizeOf(context).width -
        MediaQuery.paddingOf(context).horizontal -
        _notLabel;
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: free),
      child: FittedBox(fit: BoxFit.scaleDown, child: Text(text)),
    );
  }
}
