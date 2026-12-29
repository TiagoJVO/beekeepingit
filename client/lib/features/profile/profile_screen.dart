import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api/api_client.dart';
import '../../core/config/app_config.dart';
import '../../core/diagnostics/log.dart';
import '../../core/l10n/error_messages.dart';
import '../../core/l10n/supported_locales.dart';
import '../../core/platform/external_link_platform.dart';
import '../../core/sync/retry_load.dart';
import '../../core/widgets/app_toast.dart';
import '../../core/widgets/character_limit.dart';
import '../../core/widgets/email_text.dart';
import '../../core/widgets/field_action_button.dart';
import '../../core/widgets/field_error.dart';
import '../../core/widgets/load_error_view.dart';
import '../../core/widgets/pinned_action_bar.dart';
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
    final locale = _locale;
    try {
      await ref
          .read(profileProvider.notifier)
          .submit(name: _nameController.text.trim(), locale: locale);
      if (!mounted) return;
      showAppToast(
        ScaffoldMessenger.of(context),
        localizationsFor(locale, orElse: l10n).profileSaveSuccess,
      );
      final complete = ref.read(profileCompleteProvider);
      if (complete) {
        // Re-fetch the organization before moving on (#366): the answer given
        // while the profile was still incomplete may be out of date (FR-ONB-3
        // accept-on-login). The router treats the resulting loading state as
        // "wait, don't bounce" (app_router.dart).
        ref.invalidate(organizationProvider);
        // Next onboarding step: the router's own redirect (app_router.dart)
        // sends a profile-complete, no-organization user to
        // /organization/new (FR-ONB-2, #26) and everyone else to the app home
        // (/home, #658/D-35, amending D-29's Tasks landing), so a plain
        // '/home' navigation here always lands wherever the router's gates
        // currently require.
        context.go('/home');
      }
    } on ApiException catch (e, st) {
      appLog('profile save failed', name: 'profile', error: e, stackTrace: st);
      if (!mounted) return;
      setState(() {
        _fieldErrors = {
          for (final fe in e.fieldErrors)
            fe.field: serverFieldErrorMessage(l10n, fe),
        };
      });
      // Only `name` has a field on this form that renders its own error
      // below. A field the server rejects without one (e.g. `locale`) would
      // otherwise be silently dropped, so the toast reports those.
      final unrendered = _fieldErrors.keys.where((k) => k != 'name');
      if (_fieldErrors.isEmpty || unrendered.isNotEmpty) {
        final reasons = {for (final k in unrendered) _fieldErrors[k]};
        showAppToast(
          ScaffoldMessenger.of(context),
          reasons.isEmpty
              ? actionErrorMessage(l10n, l10n.profileSaveError, e)
              : '${l10n.profileSaveError} ${reasons.join(' ')}',
        );
      }
    } on Exception catch (e, st) {
      // Narrowed to `Exception` (not a bare `catch`, which also matches
      // `Error` subtypes): a programming bug surfacing as an `Error` should
      // propagate rather than be rendered as an expected failure.
      appLog('profile save failed', name: 'profile', error: e, stackTrace: st);
      if (!mounted) return;
      showAppToast(
        ScaffoldMessenger.of(context),
        actionErrorMessage(l10n, l10n.profileSaveError, e),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final profileAsync = ref.watch(profileProvider);
    // The loading and error states have no form to save.
    final showsForm = profileAsync.when(
      skipLoadingOnRefresh: !profileAsync.hasError,
      loading: () => false,
      error: (_, _) => false,
      data: (_) => true,
    );

    return Scaffold(
      appBar: AppBar(title: ScreenTitle(l10n.profileTitle)),
      body: profileAsync.when(
        skipLoadingOnRefresh: !profileAsync.hasError,
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => LoadErrorView(
          message: l10n.profileLoadError,
          error: err,
          onRetry: () => retryLoad(ref, [profileProvider]),
        ),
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
                child: AnnouncedForm(
                  formKey: _formKey,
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
                    showOnboardingIntro: !profile.profileComplete,
                    onLocaleChanged: (v) => setState(() => _locale = v),
                  ),
                ),
              ),
            ),
          );
        },
      ),
      bottomNavigationBar: showsForm
          ? PinnedActionBar(
              child: PrimaryActionButton(
                key: const Key('profile-save-button'),
                label: l10n.profileSaveButton,
                busy: _saving,
                onPressed: () => _save(l10n),
              ),
            )
          : null,
    );
  }
}

/// The form's own column of fields (name/email/locale),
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
    required this.showOnboardingIntro,
    required this.onLocaleChanged,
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
  final bool showOnboardingIntro;
  final ValueChanged<String> onLocaleChanged;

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
            // The server's verdict; editing the field releases it.
            forceErrorText: fieldErrors['name'],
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
              child: EmailText(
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
            isExpanded: true,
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
      ],
    );
  }
}
