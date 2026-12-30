import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api/api_client.dart';
import '../../core/diagnostics/log.dart';
import '../../core/l10n/error_messages.dart';
import '../../core/widgets/app_toast.dart';
import '../../core/widgets/character_limit.dart';
import '../../core/widgets/field_action_button.dart';
import '../../core/widgets/field_error.dart';
import '../../core/widgets/pinned_action_bar.dart';
import '../../core/widgets/revealed.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../theming/brand_dimens.dart';
import '../../theming/brand_widgets.dart';
import 'invitation_cards.dart';
import 'organization_repository.dart';

/// Organization creation screen (FR-ONB-2, FR-TEN-2, NFR-ROL-1, #26). Reached
/// after profile completion (profile_screen.dart's save handler routes here)
/// and enforced by the router's org-completion gate (app_router.dart) for any
/// authenticated, profile-complete user with no organization yet — until
/// then, apiaries/main features stay blocked (AC bullet 3). An invitation
/// already waiting is offered above the form (D-3: creator becomes admin;
/// others join via email invite).
class OrganizationScreen extends ConsumerStatefulWidget {
  const OrganizationScreen({super.key});

  @override
  ConsumerState<OrganizationScreen> createState() => _OrganizationScreenState();
}

class _OrganizationScreenState extends ConsumerState<OrganizationScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameLimit = CharacterLimitFormatter(200);
  final _nameController = TextEditingController();
  final _addressLimit = CharacterLimitFormatter(500);
  final _addressController = TextEditingController();
  bool _saving = false;
  Map<String, String> _fieldErrors = {};

  /// Refused while deleted organizations wait to be erased (#506).
  bool _tooManyDeletions = false;

  @override
  void dispose() {
    _nameController.dispose();
    _addressController.dispose();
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

  Future<void> _save(AppLocalizations l10n) async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _fieldErrors = {};
      _tooManyDeletions = false;
    });
    try {
      await ref
          .read(organizationProvider.notifier)
          .submit(
            name: _nameController.text.trim(),
            address: _addressController.text.trim(),
          );
      if (!mounted) return;
      showAppToast(ScaffoldMessenger.of(context), l10n.organizationSaveSuccess);
      // Onboarding complete → the app's home, which is the Home tab now
      // (#658, D-35, amending D-29's Tasks landing) — and a brand-new
      // organization is exactly the case a task list can't answer: it has no
      // tasks yet, so Home's first-run state greets it instead.
      context.go('/home');
    } on ApiException catch (e, st) {
      appLog(
        'organisation create failed',
        name: 'organization',
        error: e,
        stackTrace: st,
      );
      if (!mounted) return;
      // Too long for a toast, and it lasts until tomorrow.
      if (e.code == 'organization.too_many_deletions') {
        setState(() => _tooManyDeletions = true);
        return;
      }
      setState(() {
        _fieldErrors = {
          for (final fe in e.fieldErrors)
            fe.field: serverFieldErrorMessage(l10n, fe),
        };
      });
      if (_fieldErrors.isEmpty) {
        final failed = l10n.organizationSaveError;
        showAppToast(ScaffoldMessenger.of(context), switch (e.statusCode) {
          403 => '$failed ${l10n.organizationEmailUnconfirmed}',
          409 => '$failed ${l10n.organizationAlreadyMember}',
          _ => actionErrorMessage(l10n, failed, e),
        });
      }
    } catch (e, st) {
      appLog(
        'organisation create failed',
        name: 'organization',
        error: e,
        stackTrace: st,
      );
      if (!mounted) return;
      showAppToast(
        ScaffoldMessenger.of(context),
        actionErrorMessage(l10n, l10n.organizationSaveError, e),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    return Scaffold(
      appBar: AppBar(title: ScreenTitle(l10n.organizationTitle)),
      // Horizontally centred (so the 480px column stays middle-of-page on a
      // wide window) but TOP-aligned: a plain `Center` split the leftover
      // height into equal bands and left dead space under the header on a
      // phone (#630, FR-UX-1). Sibling screens still on the old `Center`
      // shape are tracked in #769, not fixed here.
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: BrandDimens.maxWidthContent,
          ),
          child: SingleChildScrollView(
            // The bottom gutter is the chrome band, not a gutter (#789): this
            // form scrolls on a field phone even at 1x, and the
            // "Organization created." toast it raises landed on the
            // join-instead row below its create action — the one escape
            // hatch out of a screen the user is stuck on until they choose.
            // No FAB and no bottom navigation here — the route is declared
            // outside the shell — so the band is the toast's own height,
            // which out here includes the home-indicator inset the toast's
            // bar carries; `scrollBottomInsetOf` adds it.
            padding: EdgeInsets.fromLTRB(
              24,
              24,
              24,
              BrandDimens.scrollBottomInsetOf(context),
            ),
            child: AnnouncedForm(
              formKey: _formKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const InvitationCards(member: false),
                  Text(
                    l10n.organizationOnboardingIntro,
                    style: Theme.of(context).textTheme.bodyLarge,
                  ),
                  const SizedBox(height: 16),
                  // One label pattern throughout (#629, FR-UX-1): every label
                  // sits ABOVE its field, never animated into the box border.
                  LabeledField(
                    label: l10n.organizationNameLabel,
                    child: TextFormField(
                      key: const Key('organization-name-field'),
                      controller: _nameController,
                      maxLength: 200,
                      maxLengthEnforcement: MaxLengthEnforcement.none,
                      inputFormatters: [_nameLimit],
                      buildCounter: characterCounter(_nameController),
                      autofocus: true,
                      // Per-field, so a blocked save's "enter a name" error
                      // clears the moment the field holds one instead of
                      // waiting for the next save (#649, FR-UX-1) — matching
                      // journey/todo. Field-level rather than on the Form: a
                      // Form-level onUserInteraction validates every field as
                      // soon as ANY of them is touched, which would flag this
                      // still-untouched name the instant the user types an
                      // address.
                      autovalidateMode: AutovalidateMode.onUserInteraction,
                      onChanged: (_) => _clearFieldError('name'),
                      // The server's verdict; editing the field releases it.
                      forceErrorText: _fieldErrors['name'],
                      validator: (v) => (v == null || v.trim().isEmpty)
                          ? l10n.organizationNameRequired
                          : characterLimitValidator(
                              200,
                              l10n.activityFieldTooLong,
                            )(v),
                    ),
                  ),
                  const SizedBox(height: 16),
                  LabeledField(
                    label: l10n.organizationAddressLabel,
                    child: TextFormField(
                      key: const Key('organization-address-field'),
                      controller: _addressController,
                      autovalidateMode: AutovalidateMode.onUserInteraction,
                      maxLength: 500,
                      maxLengthEnforcement: MaxLengthEnforcement.none,
                      inputFormatters: [_addressLimit],
                      buildCounter: characterCounter(_addressController),
                      onChanged: (_) => _clearFieldError('address'),
                      // The server's verdict; editing the field releases it.
                      forceErrorText: _fieldErrors['address'],
                      validator: characterLimitValidator(
                        500,
                        l10n.activityFieldTooLong,
                      ),
                    ),
                  ),
                  if (_tooManyDeletions) ...[
                    const SizedBox(height: 16),
                    Revealed(
                      text: l10n.organizationTooManyDeletions,
                      child: Semantics(
                        key: const Key('organization-create-refused'),
                        container: true,
                        liveRegion: true,
                        child: Text(
                          l10n.organizationTooManyDeletions,
                          style: Theme.of(context).textTheme.bodyLarge
                              ?.copyWith(
                                color: Theme.of(context).colorScheme.error,
                              ),
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 24),
                  SecondaryActionButton(
                    key: const Key('organization-join-instead-button'),
                    label: l10n.organizationJoinInsteadButton,
                    icon: Icons.mail_outline,
                    onPressed: () => context.go('/organization/waiting'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      bottomNavigationBar: PinnedActionBar(
        child: PrimaryActionButton(
          key: const Key('organization-save-button'),
          label: l10n.organizationSaveButton,
          busy: _saving,
          onPressed: () => _save(l10n),
        ),
      ),
    );
  }
}
