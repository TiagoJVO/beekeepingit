import 'package:beekeepingit_client/features/history/history_display.dart';
import 'package:beekeepingit_client/features/history/history_repository.dart';
import 'package:beekeepingit_client/l10n/gen/app_localizations_en.dart';
import 'package:beekeepingit_client/l10n/gen/app_localizations_pt.dart';
import 'package:flutter_test/flutter_test.dart';

final _l10n = AppLocalizationsEn();

HistoryEntry _entry({
  HistoryEventKind kind = HistoryEventKind.updated,
  String? actor,
  List<String> changedFields = const [],
}) => HistoryEntry(
  id: 'h1',
  entityType: 'apiary',
  entityId: 'a1',
  kind: kind,
  recordedAt: DateTime.utc(2026, 7, 18, 10),
  actorUserId: actor,
  changedFields: changedFields,
);

void main() {
  group('historyEventLabel (#60)', () {
    test('labels every known kind', () {
      expect(historyEventLabel(_l10n, HistoryEventKind.created), 'Created');
      expect(historyEventLabel(_l10n, HistoryEventKind.updated), 'Updated');
      expect(historyEventLabel(_l10n, HistoryEventKind.deleted), 'Deleted');
      expect(
        historyEventLabel(_l10n, HistoryEventKind.superseded),
        'Superseded',
      );
    });

    test('falls back to a generic label for an unknown kind', () {
      // D-20's extensible vocabulary: a kind this client version doesn't
      // know must still render as a timeline row.
      expect(historyEventLabel(_l10n, HistoryEventKind.unknown), 'Changed');
    });
  });

  group('counter entries in an apiary\'s timeline (#642)', () {
    HistoryEntry counter({
      required HistoryEventKind kind,
      List<String> changedFields = const [],
      Map<String, dynamic> change = const {},
    }) => HistoryEntry(
      id: 'h1',
      entityType: 'apiary_counter',
      entityId: 'a1',
      kind: kind,
      recordedAt: DateTime.utc(2026, 7, 18, 10),
      changedFields: changedFields,
      change: change,
    );

    test('a first value reads as an update that names the counter', () {
      final entry = counter(
        kind: HistoryEventKind.created,
        change: const {'super': 7},
      );
      expect(historyDisplayKind(entry), HistoryEventKind.updated);
      expect(historyChangedFieldsText(_l10n, entry), 'Changed: Supers');
      expect(
        historyChangedFieldsText(AppLocalizationsPt(), entry),
        contains('Alças'),
      );
    });

    test('an update names the counter', () {
      final entry = counter(
        kind: HistoryEventKind.updated,
        changedFields: const ['hive'],
      );
      expect(historyChangedFieldsText(_l10n, entry), 'Changed: Hives');
    });

    test('a conflict names the counter from the losing change', () {
      final entry = counter(
        kind: HistoryEventKind.superseded,
        change: const {
          'losing_payload': {
            'data': {'counter_type': 'swarm', 'value': 2},
          },
        },
      );
      expect(historyDisplayKind(entry), HistoryEventKind.superseded);
      expect(historyChangedFieldsText(_l10n, entry), 'Changed: Swarms');
    });

    test('an apiary creation is still a creation', () {
      expect(
        historyDisplayKind(_entry(kind: HistoryEventKind.created)),
        HistoryEventKind.created,
      );
    });
  });

  group('historyActorText (#60, FR-HIS-1, history.md §7.3)', () {
    test('"Unknown" when the row carries no actor', () {
      expect(historyActorText(_l10n, null, 'me'), 'Unknown');
      expect(historyActorText(_l10n, '', 'me'), 'Unknown');
    });

    test('"You" when the actor is the signed-in user', () {
      expect(historyActorText(_l10n, 'me', 'me'), 'You');
    });

    test('the roster display name when one is known', () {
      expect(
        historyActorText(
          _l10n,
          'user-1',
          'me',
          memberNames: const {'user-1': 'Ana Silva'},
        ),
        'Ana Silva',
      );
    });

    test('a short id fragment when the roster has no name', () {
      // The offline / pre-first-fetch / removed-member case — distinguishable
      // per actor without inventing a name the app doesn't have.
      expect(
        historyActorText(_l10n, 'abcdef0123456789', 'me'),
        'Member 23456789',
      );
    });

    // #582 (NFR-SEC-1): the roster name is authored outside this app, so it
    // goes through `sanitizedMemberName` rather than being rendered verbatim
    // — an audit trail is exactly where a forged actor name would do the most
    // damage. The rules themselves are covered in member_display_test.dart;
    // these two pin that THIS caller is wired to them.
    //
    // Invisible codepoints are written by code point on purpose: spelled
    // literally they are unreviewable in a diff, and an editor or a formatter
    // could silently drop them.
    test('an actor name carrying a bidi override renders sanitized', () {
      final rlo = String.fromCharCode(0x202E); // right-to-left OVERRIDE
      final text = historyActorText(
        _l10n,
        'user-1',
        'me',
        memberNames: {'user-1': '${rlo}Ana Silva'},
      );
      expect(text, 'Ana Silva');
      expect(text.contains(rlo), isFalse);
    });

    test('an actor name with nothing readable left falls back to the short '
        'id', () {
      final zwsp = String.fromCharCode(0x200B); // zero-width space
      expect(
        historyActorText(
          _l10n,
          'abcdef0123456789',
          'me',
          memberNames: {'abcdef0123456789': ' $zwsp '},
        ),
        'Member 23456789',
      );
    });

    test('"You" wins over a roster name for the current user', () {
      expect(
        historyActorText(
          _l10n,
          'me',
          'me',
          memberNames: const {'me': 'Ana Silva'},
        ),
        'You',
      );
    });
  });

  group('historyFieldLabel (#60)', () {
    test('localizes the columns the owning services actually audit', () {
      expect(historyFieldLabel(_l10n, 'name'), 'Name');
      expect(historyFieldLabel(_l10n, 'notes'), 'Notes');
      expect(historyFieldLabel(_l10n, 'place_label'), 'Place label');
      expect(historyFieldLabel(_l10n, 'hive_count'), 'Number of hives');
      expect(historyFieldLabel(_l10n, 'location'), 'Location');
      expect(historyFieldLabel(_l10n, 'occurred_at'), 'Date');
      expect(historyFieldLabel(_l10n, 'type'), 'Activity type');
      expect(historyFieldLabel(_l10n, 'attributes'), 'Details');
      expect(historyFieldLabel(_l10n, 'apiary_id'), 'Apiary');
    });

    test('localizes the journey-audited columns (#315)', () {
      // The columns journeys.audit_log records on a journey update
      // (journeyRowState.fields()): a raw column name would otherwise leak
      // into the changed-fields line of a journey's history.
      expect(
        historyFieldLabel(_l10n, 'main_activity_type'),
        'Main activity type',
      );
      expect(historyFieldLabel(_l10n, 'status'), 'Status');
      expect(historyFieldLabel(_l10n, 'apiary_ids'), 'Apiaries to visit');
      expect(historyFieldLabel(_l10n, 'default_attributes'), 'Details');
    });

    test('falls through to the raw column name for anything unmapped', () {
      // A newly-audited column reads slightly technical rather than
      // vanishing from the changed-fields line.
      expect(historyFieldLabel(_l10n, 'future_column'), 'future_column');
    });

    test('is translated, not hardcoded English', () {
      expect(
        historyFieldLabel(AppLocalizationsPt(), 'location'),
        'Localização',
      );
    });
  });

  group('historyChangedFieldsText (#60)', () {
    test('lists the changed fields under their localized names', () {
      expect(
        historyChangedFieldsText(
          _l10n,
          _entry(changedFields: const ['name', 'notes']),
        ),
        'Changed: Name, Notes',
      );
    });

    test('null when there is nothing to list', () {
      // create/delete/superseded all write a NULL changed_fields
      // server-side; the caller omits the widget rather than rendering a
      // stray label.
      expect(historyChangedFieldsText(_l10n, _entry()), isNull);
      expect(
        historyChangedFieldsText(_l10n, _entry(kind: HistoryEventKind.created)),
        isNull,
      );
    });
  });

  group('historyDetailText (#60, history.md §6)', () {
    test('explains a superseded entry', () {
      expect(
        historyDetailText(_l10n, _entry(kind: HistoryEventKind.superseded)),
        'Replaced by a newer version from another device.',
      );
    });

    test('null for every other kind', () {
      for (final kind in [
        HistoryEventKind.created,
        HistoryEventKind.updated,
        HistoryEventKind.deleted,
        HistoryEventKind.unknown,
      ]) {
        expect(historyDetailText(_l10n, _entry(kind: kind)), isNull);
      }
    });
  });
}
