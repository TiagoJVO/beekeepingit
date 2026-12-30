import 'dart:async';

import 'package:material_ui/material_ui.dart';

/// Scrolls [child] into view when it appears or its [text] changes: with large
/// text it lands below the fold.
class Revealed extends StatefulWidget {
  const Revealed({required this.text, required this.child, super.key});

  final String text;
  final Widget child;

  @override
  State<Revealed> createState() => _RevealedState();
}

class _RevealedState extends State<Revealed> {
  @override
  void initState() {
    super.initState();
    _reveal();
  }

  @override
  void didUpdateWidget(Revealed old) {
    super.didUpdateWidget(old);
    if (old.text != widget.text) _reveal();
  }

  void _reveal() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted) return;
    unawaited(
      Scrollable.ensureVisible(
        context,
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 200),
      ),
    );
  });

  @override
  Widget build(BuildContext context) => widget.child;
}
