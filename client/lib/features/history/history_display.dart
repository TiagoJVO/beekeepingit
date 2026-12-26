import '../../core/sync/powersync_schema.dart';
import '../../l10n/gen/app_localizations.dart';
import '../apiaries/counter_types.dart';
import '../members/member_display.dart';
import 'history_repository.dart';

/// Pure, l10n-facing display helpers for the history timeline (#60,
/// FR-HIS-1). Each takes [AppLocalizations] rather than a `BuildContext`,
/// the same convention activity_display.dart/todo_display.dart follow — so
/// every rule below is unit-testable without pumping a widget.

/// The timeline label for one entry's kind.
///
/// [HistoryEventKind.unknown] renders a generic "Changed" rather than
/// hiding the row: an entry whose kind this client version doesn't
/// recognize still tells the user that something changed and when, which is
/// the point of an audit trail (D-20's extensible-vocabulary convention).
String historyEventLabel(AppLocalizations l10n, HistoryEventKind kind) =>
    switch (kind) {
      HistoryEventKind.created => l10n.historyEventCreated,
      HistoryEventKind.updated => l10n.historyEventUpdated,
      HistoryEventKind.deleted => l10n.historyEventDeleted,
      HistoryEventKind.superseded => l10n.historyEventSuperseded,
      HistoryEventKind.unknown => l10n.historyEventUnknown,
    };

/// The kind to show. A counter's first value is an update of its apiary, not
/// a creation (#642).
HistoryEventKind historyDisplayKind(HistoryEntry entry) =>
    entry.entityType == apiaryCounterEntityType &&
        entry.kind == HistoryEventKind.created
    ? HistoryEventKind.updated
    : entry.kind;

/// The counter an `apiary_counter` entry is about: the key of the audit delta,
/// or the losing change's own `counter_type` for a conflict.
String? _counterType(HistoryEntry entry) {
  if (entry.kind == HistoryEventKind.superseded) {
    final losing = entry.change['losing_payload'];
    final data = losing is Map ? losing['data'] : null;
    final type = data is Map ? data['counter_type'] : null;
    return type is String ? type : null;
  }
  return entry.changedFields.firstOrNull ?? entry.change.keys.firstOrNull;
}

/// The actor display text for one history entry, resolved with the same
/// four-step precedence activity attribution already uses
/// (activity_display.dart's `activityAttributionText`), against the same
/// roster source (`memberNamesProvider`):
///
/// 1. "Unknown" when the row carries no actor at all — history.md §3 allows
///    a null `actor_user_id` on rows applied without a resolvable caller.
/// 2. "You" when the actor is the signed-in user.
/// 3. The member's real display name from the org roster.
/// 4. A short, non-spoofable id fragment ([shortMemberId]) otherwise — an
///    incomplete profile, a since-removed member, or simply the offline /
///    pre-first-fetch case where the online-only roster hasn't loaded.
///
/// Deliberately takes a bare `String?` id rather than an entity, so the one
/// implementation serves every entity type's timeline (apiary, activity,
/// and whatever #315/EPIC-05 attach next) — unlike
/// `activityAttributionText`, which is hard-typed to an `Activity`.
String historyActorText(
  AppLocalizations l10n,
  String? actorUserId,
  String? currentUserId, {
  Map<String, String> memberNames = const {},
}) {
  if (actorUserId == null || actorUserId.isEmpty) {
    return l10n.historyActorUnknown;
  }
  if (actorUserId == currentUserId) return l10n.historyActorYou;
  // Sanitized, not taken verbatim (#582, NFR-SEC-1) — see
  // member_display.dart's `sanitizedMemberName`. An audit trail is exactly
  // where a forged actor name would do the most damage.
  final name = sanitizedMemberName(memberNames[actorUserId]);
  if (name != null) return name;
  return l10n.historyActorMember(shortMemberId(actorUserId));
}

/// The localized, user-facing name of one audited column.
///
/// Columns whose concept already has a form label reuse that ARB key rather
/// than duplicating the translation; only the gaps carry a `historyField*`
/// key of their own. An unmapped column falls through to its raw server
/// name — a new audited column then reads slightly technical instead of
/// disappearing from the changed-fields line, which is the safer failure
/// for an audit trail.
///
/// The vocabulary is the union of what the owning services actually write
/// into `changed_fields` (their `fields()` maps): apiaries writes
/// name/hive_count/location/notes/place_label/registration_number;
/// activities writes
/// apiary_id/type/occurred_at/attributes.
String historyFieldLabel(AppLocalizations l10n, String column) =>
    switch (column) {
      'name' => l10n.apiaryNameLabel,
      'notes' => l10n.apiaryNotesLabel,
      'place_label' => l10n.apiaryPlaceLabelLabel,
      'registration_number' => l10n.apiaryRegistrationNumberLabel,
      'hive_count' => l10n.hiveCountLabel,
      'location' => l10n.historyFieldLocation,
      'occurred_at' => l10n.activityOccurredAtLabel,
      'type' => l10n.historyFieldActivityType,
      'attributes' => l10n.historyFieldAttributes,
      'apiary_id' => l10n.historyFieldApiary,
      // Journey-audited columns (#315, journeyRowState.fields()): reuse the
      // journey form's own field labels where one exists, mirroring how
      // 'name'/'occurred_at' above reuse the apiary/activity form labels.
      'main_activity_type' => l10n.journeyMainActivityTypeLabel,
      'status' => l10n.historyFieldStatus,
      'apiary_ids' => l10n.journeyApiariesLabel,
      // Stock declarations (#643).
      'declared_on' => l10n.stockDeclarationDateLabel,
      'total_hive_count' => l10n.syncNeedsFixFieldTotalHiveCount,
      'breakdown' => l10n.historyFieldBreakdown,
      'default_attributes' => l10n.historyFieldAttributes,
      _ => column,
    };

/// The "Changed: name, notes" sub-line for an update entry, or null when
/// there is nothing to show — an entry whose kind carries no changed-field
/// list (create/delete/superseded all write NULL server-side), or an update
/// row whose list is empty.
///
/// Returning null rather than an empty string lets the caller omit the
/// widget entirely instead of rendering a stray label.
String? historyChangedFieldsText(AppLocalizations l10n, HistoryEntry entry) {
  final List<String> labels;
  if (entry.entityType == apiaryCounterEntityType) {
    final type = _counterType(entry);
    labels = [if (type != null) counterTypeLabel(l10n, type) ?? type];
  } else {
    labels = [
      for (final column in entry.changedFields) historyFieldLabel(l10n, column),
    ];
  }
  if (labels.isEmpty) return null;
  return l10n.historyChangedFieldsValue(labels.join(', '));
}

/// The secondary explanatory line under an entry, or null when the entry
/// needs none. Today only a [HistoryEventKind.superseded] row has one —
/// it explains that the losing edit was preserved rather than dropped
/// (history.md §6), which is not self-evident from the "Superseded" label
/// alone.
String? historyDetailText(AppLocalizations l10n, HistoryEntry entry) =>
    entry.kind == HistoryEventKind.superseded
    ? l10n.historySupersededDetail
    : null;
