import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/l10n/locale_formatting.dart';
import '../../core/sync/powersync_schema.dart';
import '../../core/sync/retry_load.dart';
import '../../core/widgets/content_column.dart';
import '../../core/widgets/load_error_view.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../theming/brand_dimens.dart';
import '../../theming/brand_icons.dart';
import '../../theming/brand_widgets.dart';
import '../history/history_section.dart';
import 'stock_declarations_repository.dart';

/// One declaration as it was filed, and its history (#643, FR-AP-10,
/// FR-HIS-1). The breakdown shows the names saved with the declaration, never
/// the apiaries' current ones.
class StockDeclarationDetailScreen extends ConsumerWidget {
  const StockDeclarationDetailScreen({
    required this.declarationId,
    this.backLocation = '/stock-declarations',
    super.key,
  });

  final String declarationId;
  final String backLocation;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final declarations = ref.watch(stockDeclarationsStreamProvider);
    final declaration = declarations.value
        ?.where((d) => d.id == declarationId)
        .firstOrNull;

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          key: const Key('stock-declaration-detail-back-button'),
          icon: const Icon(Icons.arrow_back),
          tooltip: MaterialLocalizations.of(context).backButtonTooltip,
          onPressed: () => context.go(backLocation),
        ),
        title: ScreenTitle(l10n.stockDeclarationDetailTitle),
      ),
      body: ContentColumn(
        child:
            declarations.isLoading &&
                (!declarations.hasValue ||
                    declaration == null && declarations.hasError)
            ? const Center(child: CircularProgressIndicator())
            : declaration == null && declarations.hasError
            ? LoadErrorView(
                message: l10n.stockDeclarationsLoadError,
                error: declarations.error,
                onRetry: () => retryLoad(ref, [
                  stockDeclarationsRepositoryProvider,
                  stockDeclarationsStreamProvider,
                ]),
              )
            : declaration == null
            ? EmptyState(
                key: const Key('stock-declaration-missing'),
                message: l10n.stockDeclarationNotFound,
                icon: BrandIcons.stockDeclaration,
              )
            : ListView(
                padding: EdgeInsets.fromLTRB(
                  24,
                  24,
                  24,
                  BrandDimens.scrollBottomInsetOf(context),
                ),
                children: _content(context, l10n, declaration),
              ),
      ),
    );
  }

  List<Widget> _content(
    BuildContext context,
    AppLocalizations l10n,
    StockDeclaration declaration,
  ) {
    final theme = Theme.of(context);
    Widget field(String label, String value) => Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: MergeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: theme.textTheme.bodySmall),
            Text(value, style: theme.textTheme.bodyLarge),
          ],
        ),
      ),
    );

    return [
      field(
        l10n.stockDeclarationDateLabel,
        LocaleFormatting.of(context).date(declaration.declaredOn),
      ),
      field(
        l10n.syncNeedsFixFieldRegistrationNumber,
        declaration.registrationNumber.isEmpty
            ? l10n.stockDeclarationsNoRegistrationNumber
            : declaration.registrationNumber,
      ),
      field(
        l10n.syncNeedsFixFieldTotalHiveCount,
        l10n.stockDeclarationHiveTotal(declaration.totalHiveCount),
      ),
      if (declaration.notes case final notes?)
        field(l10n.stockDeclarationNoteTitle, notes),
      if (declaration.breakdown.isNotEmpty) ...[
        Text(l10n.historyFieldBreakdown, style: theme.textTheme.titleSmall),
        for (final entry in declaration.breakdown)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(entry.name),
            trailing: Text(l10n.stockDeclarationHiveTotal(entry.hiveCount)),
          ),
        const SizedBox(height: 16),
      ],
      HistorySection(
        entityType: stockDeclarationEntityType,
        entityId: declaration.id,
      ),
    ];
  }
}
