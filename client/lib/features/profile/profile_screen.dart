import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api/api_client.dart';
import '../../core/config/app_config.dart';
import '../../core/l10n/supported_locales.dart';
import '../../core/platform/external_link_platform.dart';
import '../../core/widgets/app_toast.dart';
import '../../core/widgets/character_limit.dart';
import '../../core/widgets/field_action_button.dart';
import '../../core/widgets/field_error.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../theming/brand_dimens.dart';
import '../../theming/brand_widgets.dart';
import '../members/member_display.dart';
import '../organization/organization_repository.dart';
import 'profile_repository.dart';

/// Create-or-edit profile screen (FR-ONB-1, #25). Serves both "first login,
/// complete your profile" (AC bullet 1/2) and "revisit and edit after
/// onboarding" (AC bullet 6) — one screen, since the form always reflects the
/// current profile state and lets the user submit changes. The router's
/// completion gate (see app_router.dart) is what forces an incomplete profile
/// back here; this screen itself doesn't need a separate "mode".
class ProfileScreen extends ConsumerStatefulWidget {
  const ProfileScreen({super.key});

  @override
  ConsumerState<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends ConsumerState<ProfileScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameLimit = CharacterLimitFormatter(200);
  final _nameController = TextEditingController();
  String _locale = kDefaultLocaleTag;
  bool _saving = false;
  bool _initialized = false;
  Map<String, String> _fieldErrors = {};

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  /// Drops the last save's server verdict for [field] once its value changes
  /// (#649) — the same rule apiary_form_screen.dart applies in its
  /// `Form.onChanged`. Server errors arrive as `FormField.forceErrorText`
  /// (#750), which the field holds onto until the property itself changes:
  /// autovalidation cannot clear it, because `forceErrorText` overrides the
  /// validator entirely. Without this the rejected-value message would sit
  /// under a value the user has already rewritten AND keep
  /// `Form.validate()` false, so the save button would stay dead. The client
  /// can't know the new value satisfies the server, so this clears on edit
  /// rather than on validity: the next save re-asks.
  void _clearFieldError(String field) {
    if (!_fieldErrors.containsKey(field)) return;
    setState(() => _fieldErrors = {..._fieldErrors}..remove(field));
  }

  void _syncFromProfile(Profile profile) {
    if (_initialized) return;
    _initialized = true;
    _nameController.text = profile.name;
    // See account_screen.dart — a legacy `pt`/`en` is mapped onto a
    // supported tag before it reaches the dropdown (#656/D-34).
    _locale = canonicalLocaleTag(profile.locale) ?? kDefaultLocaleTag;
  }

  Future<void> _save(AppLocalizations l10n) async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _fieldErrors = {};
    });
    try {
      await ref
          .read(profileProvider.notifier)
          .submit(name: _nameController.text.trim(), locale: _locale);
      if (!mounted) return;
      showAppToast(ScaffoldMessenger.of(context), l10n.profileSaveSuccess);
      final complete = ref.read(profileCompleteProvider);
      if (complete) {
        // Re-fetch the organization state before moving on (#366): for a
        // BRAND-NEW user the router's boot-time `GET /v1/organizations/me`
        // races the identity-row-creating first `GET /v1/profile` — the
        // organizations service then can't resolve the caller yet, answers
        // the same 404 as "no org", and that resolved answer stays cached,
        // permanently routing a user with a pending invitation to
        // /organization/new instead of auto-joining (FR-ONB-3
        // accept-on-login; caught live by the registration e2e's trace).
        // Profile completion is the first moment the identity row is
        // GUARANTEED to exist server-side, so refreshing here makes the org
        // gate's answer — join via invitation, or genuinely create — always
        // computed from a resolvable caller. The router treats the resulting
        // loading state as "wait, don't bounce" (app_router.dart).
        ref.invalidate(organizationProvider);
        // Next onboarding step: the router's own redirect (app_router.dart)
        // sends a profile-complete, no-organization user to
        // /organization/new (FR-ONB-2, #26) and everyone else to the app home
        // (/home, #658/D-35, amending D-29's Tasks landing), so a plain
        // '/home' navigation here always lands wherever the router's gates
        // currently require.
        context.go('/home');
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _fieldErrors = {for (final fe in e.fieldErrors) fe.field: fe.message};
      });
      // Only `name` has a field on this form that renders its own error
      // below. Any other field the server rejects (e.g.
      // `locale`, which has no dedicated error slot) would otherwise be
      // silently dropped entirely once `_fieldErrors` is non-empty (the
      // generic snackbar below used to be suppressed whenever *any* field
      // error came back) — surface those unrendered field errors via the
      // snackbar too.
      final unrendered = _fieldErrors.keys.where((k) => k != 'name');
      if (_fieldErrors.isEmpty || unrendered.isNotEmpty) {
        final msg = unrendered.isNotEmpty
            ? unrendered.map((k) => _fieldErrors[k]).join('\n')
            : e.detail;
        showAppToast(ScaffoldMessenger.of(context), l10n.profileSaveError(msg));
      }
    } on Exception catch (_) {
      // Narrowed to `Exception` (not a bare `catch`, which also matches
      // `Error` subtypes): a programming bug surfacing as an `Error` (e.g. a
      // null-check/type failure) should propagate — visible as a crash/error
      // report — rather than being swallowed and rendered as if it were a
      // normal, expected failure. And even for a genuine `Exception`, show a
      // fixed, localized message instead of its raw `toString()`: only
      // `ApiException.detail`/field messages above are structured enough to
      // show to the user verbatim.
      if (!mounted) return;
      // Fixed copy rather than server text, but bounded all the same: at 200%
      // text on a 375x812 phone this one measured 188 logical pixels in EN and
      // 148 in PT, over the 136 band `BrandDimens.scrollBottomInset` reserves
      // (#813). Every toast routes through the bounded content since #640, so
      // the cap covers this one without a special case.
      showAppToast(ScaffoldMessenger.of(context), l10n.profileGenericError);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final profileAsync = ref.watch(profileProvider);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.profileTitle)),
      body: profileAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        // A fixed, localized message — never the raw error object. This is
        // a rendering callback rather than a `catch`, so it can't be
        // narrowed the way `_save`'s error handling above is, but an
        // unexpected profile-load failure (e.g. a decode bug) is the same
        // shape of leak and gets the same fix.
        error: (_, _) => Center(child: Text(l10n.profileGenericError)),
        data: (profile) {
          _syncFromProfile(profile);
          // Horizontally centred (so the 480px column stays middle-of-page on
          // a wide window) but TOP-aligned: a plain `Center` split the
          // leftover height into equal bands and left ~150px of dead space
          // under the header on a 375x812 phone (#630, FR-UX-1). The
          // loading/error branches above stay centred — a lone spinner or
          // message belongs in the middle.
          //
          // Sibling screens still on the old `Center` shape (account,
          // organization details, and the form screens whose content
          // normally overflows anyway) are tracked in #769, not fixed here.
          return Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: BrandDimens.maxWidthContent,
              ),
              child: SingleChildScrollView(
                // The bottom gutter is the chrome band, not a gutter (#789):
                // at the 200% text scale FR-AX-1 supports this form scrolls,
                // and the "Profile saved." toast it raises then landed on the
                // Save button it was reporting on. No FAB and no bottom
                // navigation here — the route is declared outside the shell —
                // so the band is the toast's own height, which out here
                // includes the home-indicator inset the toast's bar carries;
                // `scrollBottomInsetOf` adds it.
                padding: EdgeInsets.fromLTRB(
                  24,
                  24,
                  24,
                  BrandDimens.scrollBottomInsetOf(context),
                ),
                child: Form(
                  key: _formKey,
                  child: _ProfileFormFields(
                    l10n: l10n,
                    nameController: _nameController,
                    nameLimit: _nameLimit,
                    accountEmail: profile.email,
                    onManageAccount: () => ref
                        .read(externalLinkPlatformProvider)
                        .openInNewTab(AppConfig.oidcAccountUrl),
                    locale: _locale,
                    fieldErrors: _fieldErrors,
                    onFieldEdited: _clearFieldError,
                    saving: _saving,
                    showOnboardingIntro: !profile.profileComplete,
                    onLocaleChanged: (v) => setState(() => _locale = v),
                    onSave: () => _save(l10n),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// The form's own column of fields (name/email/locale + save button),
/// extracted out of [_ProfileScreenState.build] so that method stays focused
/// on the async/error-branch wiring rather than also laying out ~95 lines of
/// form UI.
class _ProfileFormFields extends StatelessWidget {
  const _ProfileFormFields({
    required this.l10n,
    required this.nameController,
    required this.nameLimit,
    required this.accountEmail,
    required this.onManageAccount,
    required this.locale,
    required this.fieldErrors,
    required this.onFieldEdited,
    required this.saving,
    required this.showOnboardingIntro,
    required this.onLocaleChanged,
    required this.onSave,
  });

  final AppLocalizations l10n;
  final TextEditingController nameController;
  final CharacterLimitFormatter nameLimit;

  /// The IdP-verified account address, rendered read-only: the provider owns
  /// it and the API refuses to set it (D-7, FR-ONB-1).
  final String accountEmail;
  final VoidCallback onManageAccount;
  final String locale;
  final Map<String, String> fieldErrors;

  /// Notifies the owning state that the named field's value changed, so a
  /// server verdict on it can be dropped (#649).
  final ValueChanged<String> onFieldEdited;
  final bool saving;
  final bool showOnboardingIntro;
  final ValueChanged<String> onLocaleChanged;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showOnboardingIntro) ...[
          Text(
            l10n.profileOnboardingIntro,
            style: Theme.of(context).textTheme.bodyLarge,
          ),
          const SizedBox(height: 16),
        ],
        // One label pattern throughout (#629, FR-UX-1): the label sits ABOVE
        // the field, like the account email below it and every other form in
        // the app — never animated into the box border.
        LabeledField(
          label: l10n.profileNameLabel,
          child: TextFormField(
            key: const Key('profile-name-field'),
            controller: nameController,
            maxLength: 200,
            maxLengthEnforcement: MaxLengthEnforcement.none,
            inputFormatters: [nameLimit],
            buildCounter: characterCounter(nameController),
            autofocus: showOnboardingIntro,
            // Per-field, so a blocked save's "enter your name" error clears
            // the moment the field holds one instead of waiting for the next
            // save (#649, FR-UX-1) — matching journey/todo. Field-level
            // rather than on the Form, which would validate every field as
            // soon as any one of them is touched.
            autovalidateMode: AutovalidateMode.onUserInteraction,
            onChanged: (_) => onFieldEdited('name'),
            // Both messages — the local validator's and the server's 422 —
            // are announced, not just painted (#750, FR-AX-1, D-18). The
            // server one travels as `forceErrorText:` so it also sets
            // `FormFieldState.hasError`, which is what marks the field
            // `validationResult: invalid`; a decoration-only `error:`/
            // `errorText:` would leave it reading as VALID under a visibly
            // red message. It overrides the validator and blocks the next
            // save until the value changes — see field_error.dart, and
            // `onChanged` above, which is what releases it.
            forceErrorText: fieldErrors['name'],
            errorBuilder: announcedFieldError,
            // The server counts the name after cleaning it.
            validator: (v) {
              final name = sanitizedMemberName(v);
              return name == null
                  ? l10n.profileNameRequired
                  : characterLimitValidator(200, l10n.activityFieldTooLong)(
                      name,
                    );
            },
          ),
        ),
        const SizedBox(height: 16),
        // Read-only: the account address comes from the verified token and is
        // changed at the identity provider, never here. A disabled
        // TextFormField would still announce as an editable input to a screen
        // reader, so this is a labelled value with its own semantics.
        LabeledField(
          label: l10n.profileAccountEmailLabel,
          // Supplies its own combined label below ("Account email: <address>")
          // so the address is announced once, with its name — layering the
          // field label on top would say it twice (#629).
          labelsChild: false,
          child: Semantics(
            readOnly: true,
            label: l10n.profileAccountEmailSemantics(accountEmail),
            child: ExcludeSemantics(
              child: Text(
                accountEmail,
                key: const Key('profile-account-email-value'),
                style: Theme.of(context).textTheme.bodyLarge,
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          l10n.profileAccountEmailHint,
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 12),
        SecondaryActionButton(
          key: const Key('profile-manage-account-button'),
          label: l10n.profileManageAccountButton,
          icon: Icons.open_in_new,
          onPressed: onManageAccount,
        ),
        const SizedBox(height: 16),
        LabeledField(
          label: l10n.profileLocaleLabel,
          child: DropdownButtonFormField<String>(
            key: const Key('profile-locale-field'),
            initialValue: locale,
            // Endonyms with the supported BCP 47 tags as values (D-34) —
            // `en-GB`/`pt-PT`, never the generic `en`/`pt`.
            items: const [
              DropdownMenuItem(
                value: kDefaultLocaleTag,
                child: Text('English'),
              ),
              DropdownMenuItem(
                value: kPortugueseLocaleTag,
                child: Text('Português'),
              ),
            ],
            onChanged: (v) {
              if (v != null) onLocaleChanged(v);
            },
          ),
        ),
        const SizedBox(height: 24),
        PrimaryActionButton(
          key: const Key('profile-save-button'),
          label: l10n.profileSaveButton,
          busy: saving,
          onPressed: onSave,
        ),
      ],
    );
  }
}
