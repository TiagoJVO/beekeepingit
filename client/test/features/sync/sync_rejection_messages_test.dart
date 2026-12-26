import 'package:beekeepingit_client/core/validation/sync_validation_rules.dart';
import 'package:beekeepingit_client/features/sync/sync_rejection_messages.dart';
import 'package:beekeepingit_client/l10n/gen/app_localizations.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Unit tests for the rejection-code → localized-copy mapping (#443, follow-up
/// to #426/#434): the server's RFC 9457 `(field, code)` pairs must come back
/// to the user as **safe, localized** guidance — never the raw English
/// validation text, and never the snake_case DB column name it embeds.
void main() {
  late AppLocalizations en;
  late AppLocalizations pt;

  setUp(() async {
    en = await AppLocalizations.delegate.load(const Locale('en'));
    pt = await AppLocalizations.delegate.load(const Locale('pt'));
  });

  group('localizedRejectionMessages', () {
    test('maps a known (field, code) pair to specific localized guidance', () {
      expect(
        localizedRejectionMessages(en, const [
          RejectedFieldIssue(field: 'data.hive_count', code: 'out_of_range'),
        ]),
        ['Number of hives: this must be 0 or more.'],
      );
    });

    test('translates the same rejection to Portuguese', () {
      final messages = localizedRejectionMessages(pt, const [
        RejectedFieldIssue(field: 'data.hive_count', code: 'out_of_range'),
      ]);
      expect(messages, hasLength(1));
      expect(messages.single, isNot(contains('hive_count')));
      expect(messages.single, contains('0 ou mais'));
    });

    test('a record the server does not have, or deleted, has its own '
        'sentence (#990)', () {
      for (final (code, english, portuguese) in [
        ('not_found', 'no longer on the server', 'já não existe no servidor'),
        ('deleted', 'was deleted', 'foi eliminado'),
      ]) {
        final issues = [RejectedFieldIssue(field: 'id', code: code)];
        expect(
          localizedRejectionMessages(en, issues).single,
          contains(english),
        );
        expect(
          localizedRejectionMessages(pt, issues).single,
          contains(portuguese),
        );
      }
    });

    test(
      'maps the exact #426 leak incident — a journey whose default_attributes '
      'was not a JSON object — to safe localized copy',
      () {
        expect(
          localizedRejectionMessages(en, const [
            RejectedFieldIssue(
              field: 'data.default_attributes',
              code: 'invalid',
            ),
          ]),
          ["Defaults for activities: this value isn't valid."],
        );
      },
    );

    test('falls back to the generic message for an unmapped code', () {
      expect(
        localizedRejectionMessages(en, const [
          RejectedFieldIssue(
            field: 'data.default_attributes',
            code: 'invalid_type',
          ),
        ]),
        [en.syncNeedsFixGenericProblem],
      );
    });

    test('falls back to the generic message for an unmapped field', () {
      expect(
        localizedRejectionMessages(en, const [
          RejectedFieldIssue(field: 'data.secret_column', code: 'invalid'),
        ]),
        [en.syncNeedsFixGenericProblem],
      );
    });

    test(
      'falls back to the generic message for a structural (non-user-fixable) '
      'field such as the wire envelope',
      () {
        for (final field in const [
          'op',
          'entity_type',
          'id',
          'updated_at',
          'data',
          'ops',
        ]) {
          expect(
            localizedRejectionMessages(en, [
              RejectedFieldIssue(field: field, code: 'invalid'),
            ]),
            [en.syncNeedsFixGenericProblem],
            reason: 'field "$field" must not be labelled to the user',
          );
        }
      },
    );

    test("falls back to the generic message for a journey's default_attributes "
        'byte cap, whose "text is too long" copy would be untrue', () {
      expect(
        localizedRejectionMessages(en, const [
          RejectedFieldIssue(
            field: 'data.default_attributes',
            code: 'too_long',
          ),
        ]),
        [en.syncNeedsFixGenericProblem],
      );
      // An activity attribute's own too_long IS a real string-length cap.
      expect(
        localizedRejectionMessages(en, const [
          RejectedFieldIssue(
            field: 'data.attributes.lot_batch',
            code: 'too_long',
          ),
        ]),
        ['Details: an entry here is too long.'],
      );
    });

    test('collapses an activity attribute key to the generic details label '
        '(the per-type attribute keys are internal names)', () {
      expect(
        localizedRejectionMessages(en, const [
          RejectedFieldIssue(
            field: 'data.attributes.queen_seen',
            code: 'required',
          ),
        ]),
        ['Details: an entry here still needs filling in.'],
      );
    });

    test(
      'two missing attributes of the same activity collapse to ONE line that '
      'is still true of both (a feeding needs feed_type AND feed_amount)',
      () {
        final messages = localizedRejectionMessages(en, const [
          RejectedFieldIssue(
            field: 'data.attributes.feed_type',
            code: 'required',
          ),
          RejectedFieldIssue(
            field: 'data.attributes.feed_amount',
            code: 'required',
          ),
        ]);
        // The bag has one label, so both errors de-duplicate onto one line.
        // That line must therefore not claim "Details" itself is missing —
        // the user did fill the section in; entries inside it are missing.
        expect(messages, ['Details: an entry here still needs filling in.']);
        expect(messages.single, isNot(contains('this is required')));
      },
    );

    test('an unmapped issue falls back to the caller\'s message when one is '
        'given (the #584 pre-push path, whose edits were never sent)', () {
      expect(
        localizedRejectionMessages(en, const [
          RejectedFieldIssue(field: 'data.mystery', code: 'invalid'),
        ], fallback: 'not sent yet'),
        ['not sent yet'],
      );
      // A mapped issue still wins over the fallback — the per-field mapping
      // applies to locally-detected failures unchanged.
      expect(
        localizedRejectionMessages(en, const [
          RejectedFieldIssue(field: 'data.title', code: 'required'),
        ], fallback: 'not sent yet'),
        ['Title: this is required.'],
      );
    });

    test('keeps every mapped issue, de-duplicated and capped', () {
      final messages = localizedRejectionMessages(en, const [
        RejectedFieldIssue(field: 'data.name', code: 'required'),
        RejectedFieldIssue(field: 'data.notes', code: 'too_long'),
        // Duplicate of the first — must not be listed twice.
        RejectedFieldIssue(field: 'data.name', code: 'required'),
        RejectedFieldIssue(field: 'data.place_label', code: 'too_long'),
        RejectedFieldIssue(field: 'data.location', code: 'required'),
      ]);
      expect(messages, hasLength(maxRejectionMessages));
      expect(messages.first, 'Name: this is required.');
      expect(messages.toSet(), hasLength(messages.length));
    });

    test('drops unmappable issues but keeps the mappable ones', () {
      expect(
        localizedRejectionMessages(en, const [
          RejectedFieldIssue(field: 'data.mystery', code: 'invalid'),
          RejectedFieldIssue(field: 'data.title', code: 'too_long'),
        ]),
        ['Title: this text is too long.'],
      );
    });

    test(
      'falls back to the generic message when the op carries no field detail '
      '(the collateral op of an atomic push)',
      () {
        expect(localizedRejectionMessages(en, const []), [
          en.syncNeedsFixGenericProblem,
        ]);
      },
    );

    // #298: a rejected stock declaration used to fall through to the generic
    // line even though the declaration validator
    // (`services/apiaries/api/declarations.go`) reports exact (field, code)
    // pairs for it.
    test("maps a stock declaration's own fields to specific guidance", () {
      expect(
        localizedRejectionMessages(en, const [
          RejectedFieldIssue(field: 'data.declared_on', code: 'required'),
        ]),
        ['Declaration date: this is required.'],
      );
      expect(
        localizedRejectionMessages(en, const [
          RejectedFieldIssue(field: 'data.declared_on', code: 'invalid'),
        ]),
        ["Declaration date: this value isn't valid."],
      );
      // The declaration's total is capped at >= 0, like an apiary's own hive
      // count — so it gets the same sharper fragment, not "out of range".
      expect(
        localizedRejectionMessages(en, const [
          RejectedFieldIssue(
            field: 'data.total_hive_count',
            code: 'out_of_range',
          ),
        ]),
        ['Total hives: this must be 0 or more.'],
      );
      expect(
        localizedRejectionMessages(en, const [
          RejectedFieldIssue(
            field: 'data.registration_number',
            code: 'too_long',
          ),
        ]),
        ['Registration number: this text is too long.'],
      );
    });

    test('the registration_number label serves the APIARY op too — the table '
        'is keyed by field name, and it is the same column', () {
      // `services/apiaries/api/sync.go` validates the same column on an
      // apiary put; one entry must cover both ops.
      final messages = localizedRejectionMessages(pt, const [
        RejectedFieldIssue(field: 'data.registration_number', code: 'too_long'),
      ]);
      expect(messages, ['Número de registo: este texto é demasiado longo.']);
      expect(messages.single, isNot(contains('registration_number')));
    });

    test('a declaration missing BOTH of its required fields names each one — '
        'neither line may collapse into a claim about the other', () {
      // #443's truthfulness rule, on the pair of fields that make a
      // declaration a declaration: a `put` with neither reports both, and
      // each must be named, or the row would assert one field is missing
      // while saying nothing about the other.
      expect(
        localizedRejectionMessages(en, const [
          RejectedFieldIssue(field: 'data.declared_on', code: 'required'),
          RejectedFieldIssue(field: 'data.total_hive_count', code: 'required'),
        ]),
        [
          'Declaration date: this is required.',
          'Total hives: this is required.',
        ],
      );
    });

    test("a declaration's breakdown snapshot stays unmapped — its checks are "
        'container-shape rules (is an array, holds objects, entry cap) that no '
        'field-and-rule line could state without misdescribing them', () {
      for (final code in const ['invalid', 'too_many']) {
        expect(
          localizedRejectionMessages(en, [
            RejectedFieldIssue(field: 'data.breakdown', code: code),
          ]),
          [en.syncNeedsFixGenericProblem],
          reason: '(data.breakdown, $code) must degrade to the generic message',
        );
      }
    });

    test('an activity type and a journey main activity type get the label of '
        'the form each Fix action opens', () {
      expect(
        localizedRejectionMessages(en, const [
          RejectedFieldIssue(field: 'data.type', code: 'invalid'),
        ]),
        ["Activity type: this value isn't valid."],
      );
      expect(
        localizedRejectionMessages(en, const [
          RejectedFieldIssue(field: 'data.main_activity_type', code: 'invalid'),
        ]),
        ["Main activity type: this value isn't valid."],
      );
    });
  });

  group('no raw server vocabulary ever reaches the copy', () {
    // Every (field, code) pair the sync validators can emit
    // (services/{apiaries,activities,journeys,todos}/api/sync.go, plus
    // apiaries' declarations.go for stock declarations), asserted
    // as a set: whatever comes back must be localized and must never contain
    // the snake_case field name (#426's leak) — mapped or not.
    const everyServerField = [
      // envelope
      'op', 'entity_type', 'id', 'updated_at', 'data', 'ops',
      // apiary
      'data.name', 'data.location', 'data.hive_count', 'data.notes',
      'data.place_label', 'data.location_lat', 'data.location_lon',
      // apiary_counter
      'data.apiary_id', 'data.counter_type', 'data.value',
      // activity
      'data.occurred_at', 'data.attributes', 'data.type', 'data.journey_id',
      'data.attributes.hive_health',
      // journey
      'data.main_activity_type', 'data.status', 'data.default_attributes',
      // todo
      'data.title', 'data.description', 'data.due_date', 'data.priority',
      'data.completed_at', 'data.assignee_id',
      // stock declaration (services/apiaries/api/declarations.go) —
      // registration_number is also validated on an apiary put
      'data.declared_on', 'data.total_hive_count', 'data.registration_number',
      'data.breakdown',
    ];
    const everyServerCode = [
      'required',
      'invalid',
      'out_of_range',
      'too_long',
      'not_found',
      'too_many',
    ];

    for (final locale in const ['en', 'pt']) {
      test('locale "$locale" never renders a raw field name', () async {
        final l10n = await AppLocalizations.delegate.load(Locale(locale));
        for (final field in everyServerField) {
          for (final code in everyServerCode) {
            final messages = localizedRejectionMessages(l10n, [
              RejectedFieldIssue(field: field, code: code),
            ]);
            expect(messages, isNotEmpty);
            // Guard the guard: a pair that degrades to the generic message
            // satisfies the no-leak assertions trivially, so pairs that are
            // supposed to map must be seen to actually map. Every `data.`
            // field maps for the five codes the validators emit, except three
            // deliberate non-mappings: a journey's default_attributes byte
            // cap, not_found on the attribute bag (which the bag's own
            // wording has no truthful phrasing for), and a declaration's
            // breakdown snapshot (container-shape checks — is an array, holds
            // objects, entry cap — that no field-and-rule line can state).
            final unmappedOnPurpose =
                (field == 'data.default_attributes' && code == 'too_long') ||
                (field.startsWith('data.attributes') && code == 'not_found') ||
                field == 'data.breakdown';
            // The record's own id has a sentence of its own (#990).
            final mapped =
                (field == 'id' && code == 'not_found') ||
                field.startsWith('data.') &&
                    !unmappedOnPurpose &&
                    const [
                      'required',
                      'invalid',
                      'out_of_range',
                      'too_long',
                      'not_found',
                    ].contains(code);
            expect(
              messages.single == l10n.syncNeedsFixGenericProblem,
              mapped ? isFalse : isTrue,
              reason: mapped
                  ? '($field, $code) should map to specific guidance'
                  : '($field, $code) should degrade to the generic message',
            );
            for (final message in messages) {
              // A localized label may legitimately be the English word a
              // column was named after ("Name"); what must never appear is
              // the raw snake_case identifier or the dotted wire path.
              expect(
                message,
                isNot(contains('_')),
                reason: '($field, $code) leaked a snake_case name',
              );
              // "id" is a substring of ordinary words ("servidor").
              if (field != 'id') {
                expect(
                  message.toLowerCase(),
                  isNot(contains(field.toLowerCase())),
                  reason: '($field, $code) leaked the raw field path',
                );
              }
            }
          }
        }
      });
    }
  });

  // The sweep above is a HAND-WRITTEN list, and that is precisely how this
  // module has gone stale twice: #443 wrote the label table by hand, the DGAV
  // entities landed after it, and a rejected stock declaration silently
  // degraded to the generic "needs your attention" line until #595 re-added
  // the labels — no leak, but none of the guidance either, and nothing failed
  // in between to say so.
  //
  // So derive the expectation instead. `contracts/validation/
  // sync-ops.validation.json` (#584) declares every mechanical check each
  // owning service's `validate*Op` enforces, together with the code it
  // reports, and the client embeds it verbatim
  // (`core/validation/gen/sync_validation_rules.g.dart`). A field added to
  // the description without copy fails HERE, at the point the copy is
  // missing, rather than in a beekeeper's hands (#600).
  //
  // This complements the hand list rather than replacing it: the description
  // is deliberately partial (its own `serverOnly` entries — ownership
  // lookups, the activity attribute schema — and `not_found`, which no
  // validator declares), so a field a service adds and classes `serverOnly`
  // is still invisible here and still needs a deliberate look.
  group('every (field, code) the shared validation description can produce', () {
    /// `field|code` pairs that must deliberately NOT map, each with the reason
    /// no truthful copy exists. Asserted below to still be producible, so a
    /// stale exemption fails instead of quietly widening the hole it guards.
    const unmappedOnPurpose = {
      // Capped in BYTES of encoded JSON, not in characters of a text field the
      // user could shorten — "this text is too long" would be untrue and
      // unactionable (`validateDefaultAttributes`, journeys/api/types.go).
      'default_attributes|too_long',
    };

    final producible = <String>{};
    for (final entity in SyncValidationRules.shared.entities.values) {
      for (final field in entity.fields) {
        for (final check in field.checks) {
          producible.add('${field.name}|${check.outcome.code}');
        }
      }
      for (final check in entity.entityChecks) {
        // An empty reportAs reports against `data` itself — wire envelope,
        // deliberately never labelled (see _fieldLabel's own doc).
        if (check.reportAs.isEmpty) continue;
        producible.add('${check.reportAs}|${check.outcome.code}');
      }
    }

    test('the derived set really is derived — it carries the pairs the DGAV '
        'entities added, which is the gap this guard exists for', () {
      // Guards the guard: if `producible` ever stopped reflecting the real
      // description, every assertion below would pass vacuously.
      expect(
        producible,
        containsAll(const [
          'declared_on|required',
          'declared_on|invalid',
          'total_hive_count|required',
          'total_hive_count|out_of_range',
          'registration_number|too_long',
        ]),
      );
    });

    test('every deliberately-unmapped pair is one the description can still '
        'produce', () {
      expect(producible, containsAll(unmappedOnPurpose));
    });

    for (final locale in const ['en', 'pt']) {
      test('locale "$locale" has specific copy for all of them', () async {
        final l10n = await AppLocalizations.delegate.load(Locale(locale));
        for (final pair in producible) {
          final parts = pair.split('|');
          final field = parts.first;
          final code = parts.last;
          final message = localizedFieldIssueMessage(
            l10n,
            RejectedFieldIssue(field: 'data.$field', code: code),
          );
          if (unmappedOnPurpose.contains(pair)) {
            expect(
              message,
              isNull,
              reason: '($field, $code) is exempt and must stay unmapped',
            );
            continue;
          }
          expect(
            message,
            isNotNull,
            reason:
                '($field, $code) is in the shared validation description but '
                'has no localized copy in "$locale" — a rejection naming it '
                'would degrade to the generic "needs your attention" line '
                '(#443/#600). Add a label/rule, or exempt it with a reason.',
          );
          // As in the sweep above: a label may legitimately be the English
          // word a column was named after ("Name"); the leak to guard is the
          // raw snake_case identifier or the dotted wire path.
          expect(
            message,
            isNot(contains('_')),
            reason: '($field, $code) leaked a snake_case name',
          );
          expect(
            message!.toLowerCase(),
            isNot(contains('data.$field'.toLowerCase())),
            reason: '($field, $code) leaked the raw wire path',
          );
        }
      });
    }
  });
}
