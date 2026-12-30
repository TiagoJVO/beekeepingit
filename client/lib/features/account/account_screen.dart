import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api/api_client.dart';
import '../../core/auth/auth_controller.dart';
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
import '../../core/widgets/large_text.dart';
import '../../core/widgets/load_error_view.dart';
import '../../core/widgets/pinned_action_bar.dart';
import '../../core/widgets/unsaved_changes.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../shell/sync_status.dart';
import '../../theming/app_theme.dart';
import '../../theming/brand_dimens.dart';
import '../../theming/brand_icons.dart';
import '../../theming/brand_tokens.dart';
import '../../theming/brand_widgets.dart';
import '../members/member_display.dart';
import '../organization/organization_departure_section.dart';
import '../organization/organization_repository.dart';
import '../profile/profile_repository.dart';
import '../settings/notification_event_toggles_list.dart';
import '../settings/notification_settings_section.dart';
import '../settings/sync_settings_repository.dart';
import '../sync/sync_rejected_repository.dart';

/// Account settings screen (FR-AU-1, #29): update profile information
/// in-app, and change password by delegating to the identity provider's own
/// self-service account page (auth.md §7 — "use the provider's built-ins, no
/// custom auth build"; the provider's page already requires re-entering +
/// confirming the new password and surfaces policy-violation/wrong-current-
/// password errors itself, so those ACs are satisfied by that built-in flow,
/// not a form built here — opened via `AppConfig.oidcAccountUrl`, a config
/// value so the app stays provider-agnostic). Reuses `features/profile`'s
/// `profileProvider`/
/// `ProfileController` directly rather than duplicating profile state —
/// this screen is a second **place** to edit the same profile, not a
/// second **model** of it.
///
/// Subscription management is intentionally absent (D-4, "no billing UI
/// in v1 — everything free") — there is no such section on this screen.
///
/// History recording (FR-HIS-1) for profile updates made from here is the
/// same deferred seam as `features/profile` (#165) — no separate handling
/// needed, since both paths go through the same `PATCH /v1/profile`.
///
/// Also the settings screen (FR-ST-1, #81): there is only one settings/
/// account destination in the app today (the shell's sync pill and account
/// icon both route here), so sync settings and notification preferences
/// extend this screen rather than forking a new `/settings` route — see the
/// Sync section's auto-sync toggle and [NotificationSettingsSection] below.
class AccountScreen extends ConsumerStatefulWidget {
  const AccountScreen({super.key});

  @override
  ConsumerState<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends ConsumerState<AccountScreen>
    with UnsavedChangesMixin {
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
  /// (#649) — the same rule profile/organization apply. Server errors arrive
  /// as `FormField.forceErrorText` (#750), which the field holds onto until
  /// the property itself changes and which makes `Form.validate()` false
  /// while it stands, so without this the save button would stay dead for
  /// the rest of the session. The client can't know the new value satisfies
  /// the server, so this clears on edit rather than on validity: the next
  /// save re-asks.
  void _clearFieldError(String field) {
    if (!_fieldErrors.containsKey(field)) return;
    setState(() => _fieldErrors = {..._fieldErrors}..remove(field));
  }

  void _syncFromProfile(Profile profile) {
    if (_initialized) return;
    _initialized = true;
    _nameController.text = profile.name;
    // A stored `pt`/`en` (or anything else the picker doesn't offer) is
    // mapped onto a supported tag before it reaches the dropdown — #656/D-34.
    // Without this the field's value wouldn't match any item, which is a
    // Flutter assertion failure, not a graceful fallback.
    _locale = canonicalLocaleTag(profile.locale) ?? kDefaultLocaleTag;
  }

  Future<void> _save(AppLocalizations l10n) async {
    if (!_formKey.currentState!.validate()) return;
    // Leaving mid-save must not ask to discard what is being sent.
    clearUnsavedChanges();
    var saved = false;
    // Its toasts are shown even if the person left: they are the only news.
    final messenger = ScaffoldMessenger.of(context);
    setState(() {
      _saving = true;
      _fieldErrors = {};
    });
    final locale = _locale;
    try {
      await ref
          .read(profileProvider.notifier)
          .submit(name: _nameController.text.trim(), locale: locale);
      saved = true;
      showAppToast(
        messenger,
        localizationsFor(locale, orElse: l10n).profileSaveSuccess,
      );
    } on ApiException catch (e, st) {
      appLog('profile save failed', name: 'account', error: e, stackTrace: st);
      if (!mounted) {
        showAppToast(
          messenger,
          actionErrorMessage(l10n, l10n.profileSaveError, e),
        );
        return;
      }
      setState(() {
        _fieldErrors = {
          for (final fe in e.fieldErrors)
            fe.field: serverFieldErrorMessage(l10n, fe),
        };
      });
      if (_fieldErrors.isEmpty) {
        showAppToast(
          messenger,
          actionErrorMessage(l10n, l10n.profileSaveError, e),
        );
      }
    } catch (e, st) {
      appLog('profile save failed', name: 'account', error: e, stackTrace: st);
      showAppToast(
        messenger,
        actionErrorMessage(l10n, l10n.profileSaveError, e),
      );
    } finally {
      if (mounted) {
        if (!saved) markUnsavedChanges();
        setState(() => _saving = false);
      }
    }
  }

  void _openChangePassword() {
    ref
        .read(externalLinkPlatformProvider)
        .openInNewTab(AppConfig.oidcAccountUrl);
  }

  void _openTwoStep() {
    ref
        .read(externalLinkPlatformProvider)
        .openInNewTab(AppConfig.oidcTwoStepUrl);
  }

  bool _syncing = false;

  // Manual "sync now" (prototype's "Sincronizar agora", sync.md §7.1's
  // user-triggered override — attempts once regardless of the
  // connection-quality gate). This only *requests* the attempt: the actual
  // upload/download and any retry/backoff on failure is PowerSync's own
  // connect lifecycle (syncNowProvider docs), so success here means
  // "reconnected", not "fully synced" — the header pill / this screen's own
  // status line reflect the real outcome once it lands.
  Future<void> _syncNow(AppLocalizations l10n) async {
    setState(() => _syncing = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(syncNowProvider)();
      if (!mounted) return;
      showAppToast(messenger, l10n.accountSyncNowTriggered);
    } catch (e, st) {
      appLog('sync now failed', name: 'account', error: e, stackTrace: st);
      if (!mounted) return;
      showAppToast(messenger, l10n.accountSyncNowError);
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final profileAsync = ref.watch(profileProvider);

    // A blocked pop goes through [_leave] so that the route's `onExit` asks.
    return PopScope(
      canPop: !hasUnsavedChanges,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _leave();
      },
      child: _buildScaffold(l10n, profileAsync),
    );
  }

  // Back to the app home, which is the Home tab now (#658, D-35, amending
  // D-29's Tasks landing).
  void _leave() => context.go('/home');

  Widget _buildScaffold(
    AppLocalizations l10n,
    AsyncValue<Profile> profileAsync,
  ) {
    // Most of this screen saves by itself, so the form's button shows only
    // from the first unsaved edit until the save ends.
    final showsSave = profileAsync.when(
      skipLoadingOnRefresh: !profileAsync.hasError,
      loading: () => false,
      error: (_, _) => false,
      data: (_) => hasUnsavedChanges || _saving,
    );

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          key: const Key('account-back-button'),
          icon: const Icon(Icons.arrow_back),
          tooltip: MaterialLocalizations.of(context).backButtonTooltip,
          onPressed: _leave,
        ),
        title: ScreenTitle(l10n.accountTitle),
      ),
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
          // a wide window) but TOP-aligned, the shape #630 settled on for
          // profile and new-organization (#769, FR-UX-1). A plain `Center`
          // splits the leftover height into equal bands above and below the
          // content, so the screen starts mid-page the moment it is shorter
          // than its viewport. This screen's stacked sections happen to run
          // ~2285px, so the band was never visible in practice — the wrapper
          // was simply the wrong idiom, and the one every new section here
          // would have inherited.
          //
          // The loading/error branches above stay centred: a lone spinner or
          // message belongs in the middle, which is why the `.when` sits
          // outside this wrapper rather than around it.
          return Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: BrandDimens.maxWidthContent,
              ),
              child: SingleChildScrollView(
                // The bottom gutter is the chrome band, not a gutter (#789):
                // ~2285px of stacked sections means this screen is always
                // scrolled to its end at some point, and the five toasts it
                // raises ("Profile saved.", "Sync requested.", …) landed on
                // the Log out row that ends it. No FAB and no bottom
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
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _AccountAvatarCard(profile: profile),
                    const SizedBox(height: 24),
                    SectionHeader(l10n.accountProfileSectionTitle),
                    const SizedBox(height: 16),
                    AnnouncedForm(
                      formKey: _formKey,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // One label pattern throughout (#629, FR-UX-1):
                          // every label sits ABOVE its field, never animated
                          // into the box border.
                          LabeledField(
                            label: l10n.profileNameLabel,
                            child: TextFormField(
                              key: const Key('account-name-field'),
                              controller: _nameController,
                              autovalidateMode:
                                  AutovalidateMode.onUserInteraction,
                              maxLength: 200,
                              maxLengthEnforcement: MaxLengthEnforcement.none,
                              inputFormatters: [_nameLimit],
                              buildCounter: characterCounter(_nameController),
                              onChanged: (_) {
                                _clearFieldError('name');
                                markUnsavedChanges();
                              },
                              // The server's verdict; editing the field releases it.
                              forceErrorText: _fieldErrors['name'],
                              // The server counts the name after cleaning it.
                              validator: (v) {
                                final name = sanitizedMemberName(v);
                                return name == null
                                    ? l10n.profileNameRequired
                                    : characterLimitValidator(
                                        200,
                                        l10n.activityFieldTooLong,
                                      )(name);
                              },
                            ),
                          ),
                          const SizedBox(height: 16),
                          LabeledField(
                            label: l10n.profileLocaleLabel,
                            child: DropdownButtonFormField<String>(
                              key: const Key('account-locale-field'),
                              isExpanded: true,
                              initialValue: _locale,
                              // Endonyms, deliberately untranslated: each
                              // option must read correctly to a speaker of
                              // the language it selects. The values are the
                              // supported BCP 47 tags (D-34) —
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
                                if (v == null || v == _locale) return;
                                setState(() => _locale = v);
                                markUnsavedChanges();
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 32),
                    const Divider(),
                    const SizedBox(height: 16),
                    _SyncSection(
                      syncing: _syncing,
                      onSyncNow: () => _syncNow(l10n),
                    ),
                    const SizedBox(height: 32),
                    const Divider(),
                    const SizedBox(height: 16),
                    // Notification preferences (FR-ST-1, D-24, #81/#288):
                    // the master-switch container from #81
                    // (notification_settings_section.dart), with #288's
                    // per-event toggle list (notification_event_toggles_
                    // list.dart, backed by #82's preference contract) filling
                    // the eventTogglesSlot it left for this story.
                    const NotificationSettingsSection(
                      eventTogglesSlot: NotificationEventTogglesList(),
                    ),
                    const SizedBox(height: 32),
                    const Divider(),
                    const SizedBox(height: 16),
                    SectionHeader(l10n.accountSecuritySectionTitle),
                    const SizedBox(height: 8),
                    Text(
                      l10n.accountChangePasswordHint,
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 16),
                    SecondaryActionButton(
                      key: const Key('account-change-password-button'),
                      label: l10n.accountChangePasswordButton,
                      icon: Icons.lock_outline,
                      onPressed: _openChangePassword,
                    ),
                    // Two-step verification (#896) is set up, and a lost phone
                    // removed, on the provider's account page too (D-7).
                    const SizedBox(height: 24),
                    Text(
                      l10n.accountTwoStepHint,
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 16),
                    SecondaryActionButton(
                      key: const Key('account-two-step-button'),
                      label: l10n.accountTwoStepButton,
                      icon: BrandIcons.twoStep,
                      onPressed: _openTwoStep,
                    ),
                    // The Organization section (#197): relocated here from the
                    // apiaries list app bar — now that the app shell
                    // (FR-UX-2) owns that screen's header, org/session actions
                    // live on the account screen, matching the prototype's
                    // "Conta" screen (docs/design/melargil-prototype).
                    const SizedBox(height: 32),
                    const Divider(),
                    const SizedBox(height: 16),
                    SectionHeader(l10n.accountOrganizationSectionTitle),
                    const SizedBox(height: 16),
                    // Organization details (#296, FR-ONB-2/FR-AP-9): name,
                    // address and the beekeeper registration-number default.
                    // NOT admin-gated like the members row below — a
                    // non-admin may READ their organization's details; only
                    // EDITING them is admin-only, which the destination
                    // screen enforces on the fields themselves (and the
                    // server enforces regardless).
                    SecondaryActionButton(
                      key: const Key('account-organization-details-button'),
                      label: l10n.organizationDetailsTitle,
                      icon: Icons.badge_outlined,
                      onPressed: () => context.go('/organization/details'),
                    ),
                    // The export (#69, FR-IE-1), every member's.
                    const SizedBox(height: 16),
                    SecondaryActionButton(
                      key: const Key('account-export-button'),
                      label: l10n.exportTitle,
                      icon: BrandIcons.exportData,
                      onPressed: () => context.go('/organization/export'),
                    ),
                    // Members (#172) IS admin-only: the destination screen's
                    // endpoints are admin-only server-side (auth.md §5.3), so
                    // a non-admin would only hit a dead-end 403 — hide the
                    // entry point rather than show one that never works.
                    if (ref.watch(isOrgAdminProvider)) ...[
                      const SizedBox(height: 16),
                      SecondaryActionButton(
                        key: const Key('account-manage-members-button'),
                        label: l10n.manageMembers,
                        icon: BrandIcons.member,
                        onPressed: () => context.go('/organization/members'),
                      ),
                    ],
                    const OrganizationDepartureSection(),
                    // The stock-declaration log (#298, FR-AP-10). Its own
                    // section, and available to EVERY member: a non-admin can
                    // record declarations against a number they can only read.
                    const SizedBox(height: 32),
                    const Divider(),
                    const SizedBox(height: 16),
                    SecondaryActionButton(
                      key: const Key('account-stock-declarations-button'),
                      label: l10n.stockDeclarationsTitle,
                      icon: BrandIcons.stockDeclaration,
                      onPressed: () => context.go('/stock-declarations'),
                    ),
                    const SizedBox(height: 32),
                    const Divider(),
                    const SizedBox(height: 16),
                    SecondaryActionButton(
                      key: const Key('account-licences-button'),
                      label: l10n.accountLicencesButton,
                      onPressed: () => context.go('/account/licences'),
                    ),
                    const SizedBox(height: 16),
                    SecondaryActionButton(
                      key: const Key('account-logout-button'),
                      label: l10n.logout,
                      icon: Icons.logout,
                      destructive: true,
                      onPressed: () =>
                          ref.read(authControllerProvider.notifier).logout(),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
      bottomNavigationBar: showsSave
          ? PinnedActionBar(
              child: PrimaryActionButton(
                key: const Key('account-save-button'),
                label: l10n.profileSaveButton,
                busy: _saving,
                onPressed: () => _save(l10n),
              ),
            )
          : null,
    );
  }
}

/// The account screen's "Sync" section (prototype's "Definições / Sync"):
/// current status (mirrors the header pill's state, sync.md §8's vocabulary
/// generalized to the connection), the pending-change count (AC: "see that
/// there are queued/unsynced local changes and roughly how many"), and the
/// manual "Sincronizar agora" override (AC: "a failed sync can be retried";
/// sync.md §7.1). A proper widget class (not a private `_build*()` helper on
/// [_AccountScreenState]) so it reads its own providers directly and keeps
/// [_AccountScreenState.build] from growing further — [_syncing] and the
/// [_syncNow] handler stay on the state (they need `setState`/`mounted`/
/// `ScaffoldMessenger`), passed down as plain data + a callback.
class _SyncSection extends ConsumerWidget {
  const _SyncSection({required this.syncing, required this.onSyncNow});

  /// Whether a manual "sync now" request is currently in flight.
  final bool syncing;

  final VoidCallback onSyncNow;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final syncStatus = ref.watch(syncStatusProvider);
    final needsFixCount = ref.watch(syncNeedsFixCountProvider).value ?? 0;
    final statusLabel = syncStatus.syncing
        ? l10n.syncStatusSyncing
        : syncStatus.isOnline
        ? l10n.syncStatusOnline
        : syncStatus.isWaitingForSignal
        ? l10n.syncStatusWaitingForSignal
        : l10n.syncStatusOffline;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(l10n.accountSyncSectionTitle),
        const SizedBox(height: 8),
        Text(
          l10n.accountSyncStatusLabel(statusLabel),
          key: const Key('account-sync-status-text'),
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        const SizedBox(height: 4),
        // #379: "Everything is synced." is a lie while the dead-letter queue
        // is non-empty — PowerSync's own upload queue has already completed()
        // a rejected op (handleUploadResponse retains it locally but still
        // lets the transaction complete, so it doesn't wedge the queue), so
        // pendingCount reads 0 even though there's a rejected write sitting
        // right below needing the user's attention. Show the needs-fix count
        // instead whenever there is one; the plain pending-count line only
        // when there truly is nothing outstanding.
        Text(
          needsFixCount > 0
              ? l10n.accountSyncNeedsFixStatus(needsFixCount)
              : l10n.accountSyncPendingCount(syncStatus.pendingCount),
          key: const Key('account-sync-pending-text'),
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        // Rejected offline writes awaiting a fix (D-12 notify-and-fix): a
        // call-to-action into the needs-fix list, shown only when there are
        // any.
        if (needsFixCount > 0) ...[
          const SizedBox(height: 12),
          SecondaryActionButton(
            key: const Key('account-needs-fix-button'),
            label: l10n.syncNeedsFixCount(needsFixCount),
            icon: BrandIcons.rejected,
            onPressed: () => context.go('/sync-needs-fix'),
          ),
        ],
        const SizedBox(height: 16),
        SecondaryActionButton(
          key: const Key('account-sync-now-button'),
          label: l10n.accountSyncNowButton,
          icon: BrandIcons.syncing,
          busy: syncing,
          onPressed: onSyncNow,
        ),
        const SizedBox(height: 8),
        // Auto-sync setting (FR-ST-1, FR-OF-3, #81): honored by the EPIC-06
        // sync layer's connection-quality gate (`core/sync/powersync_service
        // .dart`'s `applySyncPreconditions`). Turning it off never disables
        // "Sync now" above — the manual override works regardless of this
        // setting (sync.md §7.1) — so there is no invalid combination to
        // prevent between these two controls. (The override's one
        // precondition, a membership, is not reachable from this screen: a
        // caller without one is held in onboarding and never sees it, #622.)
        SwitchListTile(
          key: const Key('settings-auto-sync-toggle'),
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.settingsAutoSyncLabel),
          subtitle: Text(l10n.settingsAutoSyncHint),
          value: ref.watch(autoSyncEnabledProvider),
          onChanged: (value) =>
              ref.read(autoSyncEnabledProvider.notifier).setEnabled(value),
        ),
      ],
    );
  }
}

/// The prototype's account header: a plum avatar circle with the member's
/// Playfair honey initials next to their name and email. Purely presentational
/// (derives from the already-loaded [Profile]); no new state or requests.
class _AccountAvatarCard extends StatelessWidget {
  const _AccountAvatarCard({required this.profile});

  final Profile profile;

  String get _initials {
    final parts = profile.name.trim().split(RegExp(r'\s+'));
    final letters = parts
        .where((p) => p.isNotEmpty)
        .map((p) => p.characters.first.toUpperCase())
        .toList();
    if (letters.isEmpty) return '?';
    if (letters.length == 1) return letters.first;
    return '${letters.first}${letters.last}';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return BrandCard(
      padding: const EdgeInsets.all(18),
      radius: BrandDimens.borderCardLarge,
      child: Row(
        children: [
          Container(
            width: 56,
            height: 56,
            alignment: Alignment.center,
            decoration: const BoxDecoration(
              color: BrandTokens.plum700,
              shape: BoxShape.circle,
            ),
            // A picture of the name, which stands beside it at the full size.
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  _initials,
                  style: const TextStyle(
                    fontFamily: AppTheme.displayFontFamily,
                    fontWeight: FontWeight.w700,
                    fontSize: 22,
                    color: BrandTokens.honey,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  profile.name,
                  maxLines: isLargeText(context) ? null : 1,
                  overflow: isLargeText(context) ? null : TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: AppTheme.bodyFontFamily,
                    fontWeight: FontWeight.w700,
                    fontSize: 18,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                EmailText(
                  profile.email,
                  style: TextStyle(
                    fontFamily: AppTheme.bodyFontFamily,
                    fontSize: 14,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
