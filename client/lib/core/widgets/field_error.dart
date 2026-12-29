import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../../theming/brand_widgets.dart';

/// The app's [Form] (#801, #802, FR-AX-1, D-18). Fields keep the SDK's own
/// error text, which puts the message on the field's node as its `hint`; this
/// speaks the errors, ONE message per event:
///
///  - [FormState.validate]: every current error, in screen order;
///  - otherwise (a server error through `forceErrorText`, or validation while
///    typing): only the errors that are new or changed.
///
/// Each message is spoken as "label: message", after the [LabeledField] around
/// its field.
///
/// One message and no live regions because on web they all share one element,
/// where the last one in a frame wins. Where the platform has no
/// announcements, `InputDecorator`'s live region speaks instead. On iOS it is
/// sent a second late, as the SDK does, or it would be interrupted.
///
/// A server error goes through `forceErrorText`, never the decoration, so the
/// field reads as invalid. It also keeps `validate()` false, so the screen
/// must drop it when the user edits the field (#649).
class AnnouncedForm extends StatelessWidget {
  const AnnouncedForm({
    super.key,
    required this.formKey,
    this.onChanged,
    required this.child,
  });

  final GlobalKey<FormState> formKey;
  final VoidCallback? onChanged;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    // `FormState` sends its own announcement of the first error, and only an
    // override around the Form stops it. The fields get the real value back.
    return MediaQuery(
      data: media.copyWith(supportsAnnounce: false),
      child: _Form(
        key: formKey,
        onChanged: onChanged,
        supportsAnnounce: media.supportsAnnounce,
        child: MediaQuery(data: media, child: child),
      ),
    );
  }
}

class _Form extends Form {
  const _Form({
    super.key,
    super.onChanged,
    required this.supportsAnnounce,
    required super.child,
  });

  final bool supportsAnnounce;

  @override
  FormState createState() => _FormState();
}

class _FormState extends FormState {
  Map<FormFieldState<Object?>, String> _announced = {};

  /// The message waiting to be sent on iOS.
  Timer? _pending;

  @override
  void dispose() {
    _pending?.cancel();
    super.dispose();
  }

  @override
  bool validate() {
    final valid = super.validate();
    _announce(all: true);
    return valid;
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _announce(all: false);
    });
    return super.build(context);
  }

  void _announce({required bool all}) {
    final failing = [
      for (final field in fields)
        if (field.errorText != null) (field: field, at: _position(field)),
    ];
    // `fields` is in registration order; a field can appear above older ones.
    failing.sort((a, b) {
      final byRow = a.at.dy.compareTo(b.at.dy);
      return byRow != 0 ? byRow : a.at.dx.compareTo(b.at.dx);
    });
    final current = {
      for (final (:field, at: _) in failing) field: field.errorText!,
    };
    // A message still waiting is replaced, so the new one repeats it all.
    final replaces =
        (_pending?.isActive ?? false) && !mapEquals(current, _announced);
    final messages = [
      for (final (:field, at: _) in failing)
        if (all || replaces || _announced[field] != field.errorText)
          _spoken(field),
    ];
    _announced = current;
    if (current.isEmpty) _pending?.cancel();
    if (messages.isEmpty || !(widget as _Form).supportsAnnounce) return;
    _send(messages.join(' '));
  }

  void _send(String message) {
    final view = View.of(context);
    final direction = Directionality.of(context);
    // Assertive, so that a toast's polite live region cannot overwrite it.
    void send() => SemanticsService.sendAnnouncement(
      view,
      message,
      direction,
      assertiveness: Assertiveness.assertive,
    );
    _pending?.cancel();
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      _pending = Timer(const Duration(seconds: 1), send);
    } else {
      send();
    }
  }

  /// The message with its field's label, since it is heard away from the field.
  String _spoken(FormFieldState<Object?> field) {
    final label = field.context
        .findAncestorWidgetOfExactType<LabeledField>()
        ?.label;
    return label == null ? field.errorText! : '$label: ${field.errorText!}';
  }

  Offset _position(FormFieldState<Object?> field) {
    final box = field.context.findRenderObject();
    return box is RenderBox && box.hasSize
        ? box.localToGlobal(Offset.zero)
        : Offset.zero;
  }
}

/// The `n/max` counter for a field with `maxLength`, used through
/// `characterCounter`, which counts what the limit counts:
///
/// ```dart
/// TextFormField(
///   maxLength: 200,
///   buildCounter: characterCounter(controller),
/// )
/// ```
///
/// It skips the SDK's over-limit styling: a value over the limit (loaded from
/// storage, since typing is capped) with no other error turns only the counter
/// red, not the field's border (#803).
Widget? fieldCounter(
  BuildContext context, {
  required int currentLength,
  required int? maxLength,
  required bool isFocused,
}) {
  if (maxLength == null) return null;
  final theme = Theme.of(context);
  return Text(
    '$currentLength/$maxLength',
    style: theme.textTheme.bodySmall?.copyWith(
      color: currentLength > maxLength
          ? theme.colorScheme.error
          : theme.colorScheme.onSurfaceVariant,
    ),
    semanticsLabel: MaterialLocalizations.of(context)
        .remainingTextFieldCharacterCount(
          (maxLength - currentLength).clamp(0, maxLength),
        ),
  );
}
