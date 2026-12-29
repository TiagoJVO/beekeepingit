import 'package:material_ui/material_ui.dart';

/// An email address, in as many lines as it needs. It breaks before an "@" or a
/// dot, and inside a part only when that part alone is wider than the line: as
/// one text it broke at any letter (FR-AX-1, D-18).
class EmailText extends StatelessWidget {
  const EmailText(this.email, {this.style, super.key});

  final String email;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: email,
      excludeSemantics: true,
      child: Wrap(
        children: [
          for (final part in email.split(RegExp('(?=[@.])')))
            Text(part, style: style),
        ],
      ),
    );
  }
}
