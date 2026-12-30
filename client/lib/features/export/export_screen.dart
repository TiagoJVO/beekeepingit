import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api/api_client.dart';
import '../../core/diagnostics/log.dart';
import '../../core/l10n/error_messages.dart';
import '../../core/platform/file_saver_platform.dart';
import '../../core/sync/powersync_service.dart';
import '../../core/widgets/field_action_button.dart';
import '../../core/widgets/option_row.dart';
import '../../core/widgets/pinned_action_bar.dart';
import '../../core/widgets/revealed.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../shell/sync_status.dart';
import '../../theming/brand_dimens.dart';
import '../../theming/brand_icons.dart';
import '../../theming/brand_widgets.dart';
import '../organization/organization_repository.dart';
import '../sync/sync_rejected_repository.dart';
import 'export_file.dart';
import 'export_repository.dart';

/// Export of the organization's data (#69, #294, FR-IE-1), for every member.
///
/// Two taps on the same button: the first builds the file, the second saves
/// it. Saving has to start from a tap of its own, and building takes too long
/// for one tap to do both.
class ExportScreen extends ConsumerStatefulWidget {
  const ExportScreen({this.backLocation = '/account', super.key});

  /// Where Back goes: Account, or the leaving screen that offered the export.
  final String backLocation;

  @override
  ConsumerState<ExportScreen> createState() => _ExportScreenState();
}

class _ExportScreenState extends ConsumerState<ExportScreen> {
  ExportFormat _format = ExportFormat.csv;
  bool _busy = false;
  bool _saveTried = false;
  String? _error;

  /// The built file, the organization it is of, and how many changes were
  /// waiting to be sent when it was built.
  (String, ExportFile, int)? _built;

  /// The queue did not answer in time while building.
  bool _countFailed = false;

  /// A local store that hangs neither opens nor fails.
  static const _countTimeout = Duration(seconds: 10);
  late final Timer _countTimer;
  bool _gaveUp = false;

  @override
  void initState() {
    super.initState();
    _countTimer = Timer(_countTimeout, () => setState(() => _gaveUp = true));
  }

  @override
  void dispose() {
    _countTimer.cancel();
    super.dispose();
  }

  Future<void> _export(Organization organization) async {
    final l10n = AppLocalizations.of(context);
    final portuguese = Localizations.localeOf(context).languageCode == 'pt';
    setState(() {
      _busy = true;
      _error = null;
      _countFailed = false;
    });
    try {
      // The one held may be old, or from the offline cache.
      final current = await ref
          .read(organizationRepositoryProvider)
          .fetchMine();
      if (!mounted) return;
      if (current.fromCache) {
        throw const ApiNetworkException('cached organization');
      }
      if (current.id != organization.id) {
        _movedAway();
        return;
      }
      final repository = ref.read(exportRepositoryProvider);
      var waiting = await _countUnsent();
      var data = await repository.fetch(organization.id);
      // A change the app sent meanwhile is not in this answer, and no longer in
      // the warning: read again.
      for (var again = 0; again < 2 && mounted; again++) {
        final left = await _countUnsent();
        if (left == null || waiting == null || left >= waiting) break;
        waiting = left;
        data = await repository.fetch(organization.id);
      }
      // Left, or signed out: the result goes nowhere.
      if (!mounted) return;
      if (ref.read(organizationProvider).value?.id != organization.id) {
        setState(() => _error = l10n.exportOrganizationChanged);
        return;
      }
      final file = buildExport(
        format: _format,
        data: data,
        organization: current,
        portuguese: portuguese,
        now: DateTime.now(),
      );
      setState(() {
        _built = (organization.id, file, waiting ?? 0);
        _saveTried = false;
      });
    } catch (e, st) {
      appLog('export failed', name: 'export', error: e, stackTrace: st);
      if (!mounted) return;
      if (e is ApiException && e.code == 'organization.mismatch') {
        _movedAway();
        return;
      }
      setState(() => _error = actionErrorMessage(l10n, l10n.exportFailed, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Null when it cannot be read in time, which the screen then says.
  Future<int?> _countUnsent() async {
    if (!mounted) return null;
    try {
      return await ref
          .refresh(exportUnsentCountProvider.future)
          .timeout(const Duration(seconds: 2));
    } catch (e, st) {
      appLog(
        'unsent changes not counted',
        name: 'export',
        error: e,
        stackTrace: st,
      );
      if (mounted) setState(() => _countFailed = true);
      return null;
    }
  }

  void _movedAway() {
    ref.read(organizationProvider.notifier).confirm();
    setState(
      () => _error = AppLocalizations.of(context).exportOrganizationChanged,
    );
  }

  Future<void> _save(ExportFile file) async {
    final l10n = AppLocalizations.of(context);
    try {
      // Nothing may be awaited before this: see [FileSaverPlatform.save].
      final saved = await ref
          .read(fileSaverProvider)
          .save(file.bytes, file.name);
      if (!mounted) return;
      setState(() {
        _saveTried = saved;
        _error = null;
      });
    } catch (e, st) {
      appLog('export save failed', name: 'export', error: e, stackTrace: st);
      if (!mounted) return;
      setState(() => _error = l10n.exportSaveFailed);
    }
  }

  void _choose(ExportFormat format) {
    if (_busy || format == _format) return;
    setState(() {
      _format = format;
      _built = null;
      _error = null;
    });
  }

  Future<void> _syncNow() async {
    // What gets sent now is not in a file built before.
    setState(() => _built = null);
    final l10n = AppLocalizations.of(context);
    try {
      await ref.read(syncNowProvider)();
    } catch (e, st) {
      appLog('sync now failed', name: 'export', error: e, stackTrace: st);
      if (mounted) setState(() => _error = l10n.accountSyncNowError);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final organization = ref.watch(organizationProvider).value;
    final unsentRead = ref.watch(exportUnsentCountProvider);
    final refusedRead = ref.watch(syncNeedsFixCountProvider);
    final unsent = unsentRead.value ?? 0;
    // Changes sent since the file was built are in neither it nor the warning:
    // to be built again. One already saved is the person's to keep.
    ref.listen(exportUnsentCountProvider, (_, next) {
      final left = next.value;
      final held = _built;
      if (held == null || _saveTried || left == null || left >= held.$3) return;
      setState(() => _built = null);
    });
    final refused = refusedRead.value ?? 0;
    // Both counts wait while a store that failed to open is retried.
    final storeFailed = ref.watch(powerSyncProvider).hasError;
    final answered = [
      unsentRead,
      refusedRead,
    ].every((read) => read.hasValue || read.hasError);
    final counted = answered || storeFailed || _gaveUp;
    final uncounted =
        storeFailed ||
        _countFailed ||
        unsentRead.hasError ||
        refusedRead.hasError ||
        (_gaveUp && !answered);
    final built = _built != null && _built!.$1 == organization?.id
        ? _built!.$2
        : null;
    final body = theme.textTheme.bodyLarge;
    final ready = built == null
        ? ''
        : _saveTried
        ? l10n.exportCheckFile
        : l10n.exportReady(built.name);

    return Scaffold(
      appBar: AppBar(
        // Outside the shell, so it carries its own way back (#820).
        leading: IconButton(
          key: const Key('export-back-button'),
          icon: const Icon(Icons.arrow_back),
          tooltip: MaterialLocalizations.of(context).backButtonTooltip,
          onPressed: () => context.go(widget.backLocation),
        ),
        title: ScreenTitle(l10n.exportTitle),
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: BrandDimens.maxWidthContent,
          ),
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              24,
              24,
              24,
              BrandDimens.scrollBottomInsetOf(context),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // First: seen before Export is tapped.
                if (uncounted) ...[
                  NotesCard(
                    icon: BrandIcons.warning,
                    text: l10n.exportUnchecked,
                  ),
                  const SizedBox(height: 16),
                ],
                if (unsent > 0) ...[
                  NotesCard(
                    icon: BrandIcons.warning,
                    text: l10n.exportUnsent(unsent),
                  ),
                  const SizedBox(height: 8),
                  SecondaryActionButton(
                    key: const Key('export-sync-now-button'),
                    label: l10n.accountSyncNowButton,
                    icon: BrandIcons.syncing,
                    // What it sends would be missing from the file being built.
                    onPressed: _busy ? null : _syncNow,
                  ),
                  const SizedBox(height: 16),
                ],
                if (refused > 0) ...[
                  NotesCard(
                    icon: BrandIcons.rejected,
                    text: l10n.exportRefused(refused),
                  ),
                  const SizedBox(height: 8),
                  SecondaryActionButton(
                    key: const Key('export-needs-fix-button'),
                    label: l10n.syncNeedsFixCount(refused),
                    icon: BrandIcons.rejected,
                    onPressed: () => context.go('/sync-needs-fix'),
                  ),
                  const SizedBox(height: 16),
                ],
                Text(l10n.exportIntro, style: body),
                const SizedBox(height: 12),
                Text(l10n.exportNotIncluded, style: body),
                const SizedBox(height: 12),
                Text(l10n.exportZipNote, style: body),
                const SizedBox(height: 16),
                for (final (format, label) in [
                  (ExportFormat.csv, l10n.exportFormatCsv),
                  (ExportFormat.json, l10n.exportFormatJson),
                ])
                  OptionRow(
                    key: Key('export-format-${format.name}'),
                    label: label,
                    mode: OptionRowMode.singleSelect,
                    selected: format == _format,
                    onTap: () => _choose(format),
                  ),
                if (_error != null) ...[
                  const SizedBox(height: 16),
                  Revealed(
                    key: const ValueKey('export-error-shown'),
                    text: _error!,
                    child: Semantics(
                      key: const Key('export-error'),
                      container: true,
                      liveRegion: true,
                      child: Text(
                        _error!,
                        style: body?.copyWith(color: theme.colorScheme.error),
                      ),
                    ),
                  ),
                ],
                if (built != null) ...[
                  const SizedBox(height: 16),
                  Revealed(
                    key: const ValueKey('export-ready-shown'),
                    text: ready,
                    child: Semantics(
                      container: true,
                      liveRegion: true,
                      child: Text(ready, style: body),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      bottomNavigationBar: PinnedActionBar(
        child: PrimaryActionButton(
          key: const Key('export-action-button'),
          label: built == null ? l10n.exportButton : l10n.exportSaveButton,
          icon: built == null ? null : BrandIcons.exportData,
          busy: _busy,
          semanticsLabel: _busy ? l10n.exportBusy : null,
          onPressed: organization == null
              ? null
              : built != null
              ? () => _save(built)
              : counted
              ? () => _export(organization)
              : null,
        ),
      ),
    );
  }
}
