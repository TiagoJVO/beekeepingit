import 'package:beekeepingit_client/core/sync/unsent_changes.dart';
import 'package:beekeepingit_client/core/sync/wipe_notice.dart';
import 'package:beekeepingit_client/core/widgets/field_action_button.dart';
import 'package:beekeepingit_client/features/organization/organization_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import '../../support/a11y_matchers.dart';
import 'departure_harness.dart';

const _confirm = Key('departure-confirm-button');
const _tick = Key('departure-tick');
const _checkAgain = Key('departure-check-again-button');
const _discard = Key('departure-discard-confirm');

Future<void> _tap(WidgetTester tester, Key key) async {
  await tester.ensureVisible(find.byKey(key));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(key));
  await tester.pumpAndSettle();
}

VoidCallback? _onConfirm(WidgetTester tester) =>
    tester.widget<SecondaryActionButton>(find.byKey(_confirm)).onPressed
        as VoidCallback?;

int _writes(Harness h) =>
    h.server.requests.where((r) => r.startsWith('POST')).length;

void main() {
  group('leaving while others stay', () {
    testWidgets('leaves, says so, and forgets the organization', (
      tester,
    ) async {
      final h = Harness();
      await h.pump(tester);
      expect(find.textContaining('lose access to Melargil'), findsOneWidget);
      expect(
        find.textContaining('on other devices that were not sent'),
        findsOneWidget,
      );
      expect(find.byKey(_tick), findsNothing);
      expect(h.cached, isNotNull);

      await _tap(tester, _confirm);
      expect(h.server.requests, contains('POST /organizations/org-1/leave'));
      expect(h.server.bodies.single, {'expected_outcome': 'leave'});
      expect(h.organization, isNull);
      expect(h.cached, isNull);
      expect(h.location, '/organization/new');
      expect(find.text('You left Melargil.'), findsOneWidget);
      // Said from the 204 alone.
      expect(
        h.server.requests.where((r) => r == 'GET /organizations/me'),
        hasLength(1),
      );
    });

    testWidgets('the only admin is sent to the members first', (tester) async {
      final h = Harness()..server.outcome = 'hand_over_first';
      await h.pump(tester);
      expect(
        find.textContaining('Make another member an admin'),
        findsOneWidget,
      );
      expect(find.byKey(_confirm), findsNothing);
      expect(find.text('Manage members'), findsOneWidget);
      await _tap(tester, const Key('departure-members-button'));
      expect(h.location, '/organization/members');
    });
  });

  group('the last member', () {
    testWidgets('warns, offers the export, and needs the tick', (tester) async {
      final h = Harness()..server.outcome = 'delete_organization';
      await h.pump(tester);
      expect(find.text('Leaving deletes Melargil'), findsOneWidget);
      expect(find.textContaining('This cannot be undone.'), findsOneWidget);
      expect(find.textContaining('erased within a day'), findsOneWidget);
      expect(find.textContaining('the records that the law'), findsOneWidget);
      expect(find.byKey(const Key('departure-export-button')), findsOneWidget);
      expect(_onConfirm(tester), isNull);

      await _tap(tester, _tick);
      await _tap(tester, _confirm);
      expect(h.server.bodies.single, {
        'expected_outcome': 'delete_organization',
      });
      expect(find.text('You deleted Melargil.'), findsOneWidget);
      expect(h.organization, isNull);
    });

    testWidgets('a tick for one organization is not one for another', (
      tester,
    ) async {
      final h = Harness()..server.outcome = 'delete_organization';
      await h.pump(tester);
      await _tap(tester, _tick);
      expect(_onConfirm(tester), isNotNull);

      // Another device switched: asked again on resume.
      h.server.organization = ('org-9', 'Outra');
      await h.container.read(organizationProvider.notifier).refresh();
      await tester.pumpAndSettle();

      expect(find.text('Leaving deletes Outra'), findsOneWidget);
      expect(_onConfirm(tester), isNull);
    });

    testWidgets('every visit asks again what leaving does', (tester) async {
      final h = Harness()..server.outcome = 'hand_over_first';
      await h.pump(tester);
      h.router.go('/account');
      await tester.pumpAndSettle();
      h.server.outcome = 'leave';
      h.router.go('/organization/leave');
      await tester.pumpAndSettle();
      expect(find.byKey(_confirm), findsOneWidget);

      // Also before the screen left behind is gone.
      h.server.outcome = 'delete_organization';
      h.router.go('/account');
      await tester.pump();
      h.router.go('/organization/leave');
      await tester.pumpAndSettle();
      expect(find.byKey(_tick), findsOneWidget);
    });

    testWidgets('the export comes back here', (tester) async {
      final h = Harness()..server.outcome = 'delete_organization';
      await h.pump(tester);
      await _tap(tester, const Key('departure-export-button'));
      expect(
        h.router.routerDelegate.currentConfiguration.uri.toString(),
        '/organization/export?from=leave',
      );
    });
  });

  group('changes not sent', () {
    testWidgets('are counted on the screen and confirmed away', (tester) async {
      final h = Harness()..store.changes = const UnsentChanges(queued: 2);
      await h.pump(tester);
      expect(
        find.text('2 changes on this device have not been sent yet.'),
        findsOneWidget,
      );
      await _tap(tester, const Key('departure-send-button'));
      expect(h.store.syncs, 1);

      await _tap(tester, _confirm);
      expect(find.textContaining('cannot be recovered'), findsOneWidget);
      expect(find.textContaining('not in the export'), findsNothing);
      await _tap(tester, const Key('departure-discard-cancel'));
      expect(_writes(h), 0);

      await _tap(tester, _confirm);
      await _tap(tester, _discard);
      expect(_writes(h), 1);
    });

    testWidgets('refused ones have their own text, and the fix screen', (
      tester,
    ) async {
      final h = Harness()
        ..server.outcome = 'delete_organization'
        ..store.changes = const UnsentChanges(refused: 1);
      await h.pump(tester);
      expect(
        find.text('1 change was rejected and is only on this device.'),
        findsOneWidget,
      );
      await _tap(tester, _tick);
      await _tap(tester, _confirm);
      expect(find.textContaining('not in the export'), findsOneWidget);
      await _tap(tester, const Key('departure-discard-cancel'));
      await _tap(tester, const Key('departure-fix-button'));
      expect(h.location, '/sync-needs-fix');
    });

    testWidgets('made after the screen opened are still asked about', (
      tester,
    ) async {
      final h = Harness();
      await h.pump(tester);
      h.store.changes = const UnsentChanges(queued: 1);
      await _tap(tester, _confirm);
      expect(find.byKey(_discard), findsOneWidget);
      expect(_writes(h), 0);
    });

    testWidgets('that cannot be counted need the confirmation', (tester) async {
      final h = Harness()..store.unreadable = true;
      await h.pump(tester);
      expect(
        find.textContaining('Could not check for changes'),
        findsOneWidget,
      );
      await _tap(tester, _confirm);
      expect(find.byKey(_discard), findsOneWidget);
      expect(_writes(h), 0);
    });

    testWidgets('confirmed away, the wipe says nothing of them', (
      tester,
    ) async {
      final h = Harness()..store.changes = const UnsentChanges(queued: 2);
      await h.pump(tester);
      await _tap(tester, _confirm);
      await _tap(tester, _discard);
      final notice = h.container.read(wipeNoticeProvider.notifier);
      notice.report('org-1', 'Melargil', 2);
      expect(h.container.read(wipeNoticeProvider), isNull);
    });

    testWidgets('more than were confirmed away are said', (tester) async {
      final h = Harness()..store.changes = const UnsentChanges(queued: 2);
      await h.pump(tester);
      await _tap(tester, _confirm);
      await _tap(tester, _discard);
      h.container
          .read(wipeNoticeProvider.notifier)
          .report('org-1', 'Melargil', 3);
      expect(h.container.read(wipeNoticeProvider)?.count, 3);
    });
  });

  group('the answer is not there', () {
    testWidgets('offline, the check says a connection is needed', (
      tester,
    ) async {
      final h = Harness()..server.outcome = 'leave';
      h.server.answers['/leave-check'] = () async =>
          throw http.ClientException('offline');
      await h.pump(tester);
      expect(find.text('You need a connection to leave.'), findsOneWidget);
      expect(find.byKey(_confirm), findsNothing);
      h.server.answers.clear();
      await _tap(tester, _checkAgain);
      expect(find.byKey(_confirm), findsOneWidget);
    });

    testWidgets('a failed check says it could not check', (tester) async {
      final h = Harness();
      h.server.answers['/leave-check'] = () async =>
          FakeServer.problem(500, 'internal.error');
      await h.pump(tester);
      expect(
        find.textContaining('Could not check what leaving would do.'),
        findsOneWidget,
      );
    });

    testWidgets('lost, and the server says left: it left', (tester) async {
      final h = Harness()..server.loseAnswer = true;
      await h.pump(tester);
      await _tap(tester, _confirm);
      expect(h.organization, isNull);
      expect(h.cached, isNull);
      expect(find.text('You left Melargil.'), findsOneWidget);
    });

    testWidgets('lost, and the server says still there: it failed', (
      tester,
    ) async {
      final h = Harness();
      h.server.answers['/leave'] = () async =>
          throw http.ClientException('off');
      await h.pump(tester);
      await _tap(tester, _confirm);
      expect(find.text('You need a connection to leave.'), findsOneWidget);
      expect(h.organization?.id, 'org-1');
      expect(h.location, '/organization/leave');
    });

    testWidgets('a 404 is asked about too', (tester) async {
      final h = Harness();
      h.server.answers['/leave'] = () async {
        h.server.organization = null;
        return FakeServer.problem(404, 'resource.not_found');
      };
      await h.pump(tester);
      await _tap(tester, _confirm);
      expect(h.location, '/organization/new');
    });

    testWidgets('and asking fails too: nothing is claimed', (tester) async {
      final h = Harness();
      await h.pump(tester);
      h.server.offline = true;
      await _tap(tester, _confirm);
      expect(
        find.textContaining('could not confirm whether you left'),
        findsOneWidget,
      );
      expectLiveRegion(tester, find.byKey(const Key('departure-message')));
      // The cached answer is not the server's.
      expect(h.organization?.id, 'org-1');
      expect(h.location, '/organization/leave');

      h.server
        ..offline = false
        ..organization = null;
      await _tap(tester, _checkAgain);
      expect(h.location, '/organization/new');
    });

    testWidgets('a deletion confirmed by checking again says deleted', (
      tester,
    ) async {
      final h = Harness()..server.outcome = 'delete_organization';
      await h.pump(tester);
      await _tap(tester, _tick);
      h.server.offline = true;
      await _tap(tester, _confirm);
      h.server
        ..offline = false
        ..organization = null;
      await _tap(tester, _checkAgain);
      expect(find.text('You deleted Melargil.'), findsOneWidget);
    });

    testWidgets('the outcome changed: nothing happens until checked again', (
      tester,
    ) async {
      final h = Harness();
      h.server.answers['/leave'] = () async =>
          FakeServer.problem(409, 'organization.outcome_changed');
      await h.pump(tester);
      h.server.outcome = 'delete_organization';
      await _tap(tester, _confirm);
      expect(find.textContaining('Something changed'), findsOneWidget);
      expect(find.byKey(_confirm), findsNothing);
      await _tap(tester, _checkAgain);
      expect(find.byKey(_tick), findsOneWidget);
      expect(_onConfirm(tester), isNull);
    });
  });

  group('switching', () {
    Harness invited({String outcome = 'leave'}) => Harness()
      ..server.outcome = outcome
      ..server.invitations = [('inv-1', 'Serra')];

    const location = '/organization/invitations/inv-1';

    testWidgets('leaves and joins in one request', (tester) async {
      final h = invited();
      await h.pump(tester, location: location);
      expect(
        find.text('Joining Serra means leaving Melargil.'),
        findsOneWidget,
      );
      await _tap(tester, _confirm);
      expect(h.server.bodies.single, {
        'leaving_organization_id': 'org-1',
        'expected_outcome': 'leave',
      });
      expect(h.organization?.name, 'Serra');
      expect(h.cached, contains('Serra'));
      expect(h.location, '/home');
      expect(find.text('You joined Serra.'), findsOneWidget);
    });

    testWidgets(
      'an only member cannot without the warning, the export offer and the tick',
      (tester) async {
        final h = invited(outcome: 'delete_organization');
        await h.pump(tester, location: location);
        expect(find.text('Leaving deletes Melargil'), findsOneWidget);
        expect(find.textContaining('This cannot be undone.'), findsOneWidget);
        expect(_onConfirm(tester), isNull);
        await _tap(tester, const Key('departure-export-button'));
        expect(
          h.router.routerDelegate.currentConfiguration.uri.queryParameters,
          {'from': 'leave', 'invitation': 'inv-1'},
        );
        h.router.go(location);
        await tester.pumpAndSettle();
        await _tap(tester, _tick);
        await _tap(tester, _confirm);
        expect(
          h.server.bodies.single['expected_outcome'],
          'delete_organization',
        );
      },
    );

    testWidgets('lost, and the server says joined', (tester) async {
      final h = invited()..server.loseAnswer = true;
      await h.pump(tester, location: location);
      await _tap(tester, _confirm);
      expect(h.organization?.name, 'Serra');
      expect(h.location, '/home');
    });

    testWidgets('an invitation gone by the tap is said', (tester) async {
      final h = invited();
      h.server.answers['/accept'] = () async =>
          FakeServer.problem(404, 'resource.not_found');
      await h.pump(tester, location: location);
      await _tap(tester, _confirm);
      expect(
        find.text('This invitation is no longer available.'),
        findsOneWidget,
      );
      expect(h.organization?.id, 'org-1');
    });

    testWidgets('an invitation not there is said', (tester) async {
      final h = Harness();
      await h.pump(tester, location: location);
      expect(
        find.text('This invitation is no longer available.'),
        findsOneWidget,
      );
      expect(find.byKey(_confirm), findsNothing);
    });
  });

  group('the invitation card', () {
    testWidgets('is asked for again when the app comes back', (tester) async {
      final h = Harness();
      await h.pump(tester, location: '/member-cards');
      h.server.invitations = [('inv-1', 'Serra')];
      tester.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('You have been invited to Serra'), findsOneWidget);
    });

    testWidgets('of a member opens the confirmation', (tester) async {
      final h = Harness()..server.invitations = [('inv-1', 'Serra')];
      await h.pump(tester, location: '/member-cards');
      expect(find.text('You have been invited to Serra'), findsOneWidget);
      await _tap(tester, const Key('invitation-button-inv-1'));
      expect(h.location, '/organization/invitations/inv-1');
      expect(_writes(h), 0);
    });

    testWidgets('without an organization joins at once', (tester) async {
      final h = Harness()
        ..server.organization = null
        ..server.invitations = [('inv-1', 'Serra')];
      // The profile is asked for after a "none" (#1073).
      h.server.answers['/profile'] = () async =>
          FakeServer.problem(500, 'internal.error');
      await h.pump(tester, location: '/cards');
      await _tap(tester, const Key('invitation-button-inv-1'));
      expect(h.server.bodies.single, {
        'leaving_organization_id': null,
        'expected_outcome': null,
      });
      expect(h.organization?.name, 'Serra');
      expect(h.location, '/home');
    });
  });

  group('large text on a phone', () {
    Rect seen(WidgetTester tester) =>
        tester.getRect(find.byType(SingleChildScrollView).first);

    for (final locale in [const Locale('en', 'GB'), const Locale('pt', 'PT')]) {
      for (final outcome in [
        'leave',
        'delete_organization',
        'hand_over_first',
      ]) {
        testWidgets('$outcome in $locale: nothing overflows', (tester) async {
          useViewport(tester, size: const Size(360, 800));
          final h = Harness()
            ..server.outcome = outcome
            ..server.organization = (
              'org-1',
              'Apicultores Reunidos da Serra do Caldeirão',
            )
            ..store.changes = const UnsentChanges(queued: 12, refused: 3);
          await h.pump(tester, textScale: 2, locale: locale);
          expect(tester.takeException(), isNull);
          if (outcome == 'hand_over_first') return;
          // The warning is there without scrolling.
          final warning = find.textContaining('12');
          expect(
            tester.getRect(warning).top,
            lessThan(seen(tester).bottom - 80),
          );
          await tester.ensureVisible(find.byKey(_confirm));
          await tester.pumpAndSettle();
          expectMinTapTarget(tester, find.byKey(_confirm));
          expect(tester.takeException(), isNull);
        });
      }
    }

    testWidgets('a failure is scrolled into view', (tester) async {
      useViewport(tester);
      final h = Harness()..server.outcome = 'delete_organization';
      h.server.answers['/leave'] = () async =>
          FakeServer.problem(422, 'validation.failed');
      await h.pump(tester, textScale: 2);
      await _tap(tester, _tick);
      await _tap(tester, _confirm);
      final rect = tester.getRect(find.byKey(const Key('departure-message')));
      expect(rect.top, greaterThanOrEqualTo(seen(tester).top));
      expect(rect.bottom, lessThanOrEqualTo(seen(tester).bottom));
    });

    testWidgets('the discard question fits', (tester) async {
      useViewport(tester, size: const Size(360, 800));
      final h = Harness()
        ..server.outcome = 'delete_organization'
        ..store.changes = const UnsentChanges(queued: 12, refused: 3);
      await h.pump(tester, textScale: 2, locale: const Locale('pt', 'PT'));
      await _tap(tester, _tick);
      await _tap(tester, _confirm);
      expect(tester.takeException(), isNull);
      expectMinTapTarget(tester, find.byKey(_discard));
    });
  });

  group('an answer that is not the server\'s', () {
    http.Response portal() => http.Response('<html></html>', 200);

    testWidgets('only a 204 means left', (tester) async {
      final h = Harness();
      h.server.answers['/leave'] = () async => portal();
      await h.pump(tester);
      await _tap(tester, _confirm);
      expect(find.text('You left Melargil.'), findsNothing);
      expect(h.organization?.id, 'org-1');
      expect(h.location, '/organization/leave');
    });

    testWidgets('an unreadable organization does not spin for ever', (
      tester,
    ) async {
      final h = Harness();
      await h.pump(tester);
      h.server.answers['/leave'] = () async =>
          throw http.ClientException('lost');
      h.server.answers['/organizations/me'] = () async => portal();
      await _tap(tester, _confirm);
      expect(find.byKey(const Key('departure-message')), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets('an unreadable accept is asked about', (tester) async {
      final h = Harness()..server.invitations = [('inv-1', 'Serra')];
      h.server.answers['/accept'] = () async {
        h.server.organization = ('org-2', 'Serra');
        return portal();
      };
      await h.pump(tester, location: '/organization/invitations/inv-1');
      await _tap(tester, _confirm);
      expect(h.organization?.name, 'Serra');
      expect(h.location, '/home');
    });
  });

  group('gone on another device', () {
    testWidgets('a 404 from the check asks for the organization', (
      tester,
    ) async {
      final h = Harness();
      h.server.answers['/leave-check'] = () async {
        h.server.organization = null;
        return FakeServer.problem(404, 'resource.not_found');
      };
      await h.pump(tester);
      expect(h.organization, isNull);
    });

    testWidgets('so does "Check again"', (tester) async {
      final h = Harness();
      h.server.answers['/leave-check'] = () async =>
          FakeServer.problem(500, 'internal.error');
      await h.pump(tester);
      h.server.organization = null;
      await _tap(tester, _checkAgain);
      expect(h.organization, isNull);
    });
  });

  group('what the person confirmed losing', () {
    int? said(Harness h) {
      h.container
          .read(wipeNoticeProvider.notifier)
          .report('org-1', 'Melargil', 2);
      return h.container.read(wipeNoticeProvider)?.count;
    }

    Harness unsent() =>
        Harness()..store.changes = const UnsentChanges(queued: 2);

    testWidgets('is not said after a switch either', (tester) async {
      final h = unsent()..server.invitations = [('inv-1', 'Serra')];
      await h.pump(tester, location: '/organization/invitations/inv-1');
      await _tap(tester, _confirm);
      await _tap(tester, _discard);
      expect(said(h), isNull);
    });

    testWidgets('is forgotten when the server refuses', (tester) async {
      final h = unsent();
      h.server.answers['/leave'] = () async =>
          FakeServer.problem(409, 'organization.outcome_changed');
      await h.pump(tester);
      await _tap(tester, _confirm);
      await _tap(tester, _discard);
      expect(said(h), 2);
    });

    testWidgets('is forgotten when asking again finds the person there', (
      tester,
    ) async {
      final h = unsent();
      h.server.answers['/leave'] = () async =>
          throw http.ClientException('off');
      await h.pump(tester);
      await _tap(tester, _confirm);
      await _tap(tester, _discard);
      expect(said(h), 2);
    });
  });

  group('the discard question', () {
    testWidgets('looks like the other destructive ones', (tester) async {
      final h = Harness()..store.changes = const UnsentChanges(queued: 1);
      await h.pump(tester);
      await _tap(tester, _confirm);
      expect(find.text('Discard changes?'), findsOneWidget);
      expect(find.text('Leave and discard them'), findsOneWidget);
      final button = tester.widget<TextButton>(find.byKey(_discard));
      final error = Theme.of(tester.element(find.byKey(_discard)))
          .colorScheme
          .error;
      expect(button.style?.foregroundColor?.resolve({}), error);
      for (final key in [_discard, const Key('departure-discard-cancel')]) {
        expectMinTapTarget(tester, find.byKey(key));
        expect(
          tester.widget<TextButton>(find.byKey(key)).style?.minimumSize,
          isNotNull,
        );
      }
    });

    testWidgets('says when it also deletes', (tester) async {
      final h = Harness()
        ..server.outcome = 'delete_organization'
        ..store.changes = const UnsentChanges(queued: 1);
      await h.pump(tester);
      await _tap(tester, _tick);
      await _tap(tester, _confirm);
      expect(find.text('Delete organisation and discard them'), findsOneWidget);
      // At large text the end of the dialog is below the fold: this comes first.
      expect(
        tester
            .getTopLeft(
              find.text('What exists only here is not in the export.'),
            )
            .dy,
        lessThan(
          tester.getTopLeft(find.textContaining('cannot be recovered')).dy,
        ),
      );
    });
  });

  testWidgets('Sync now says it was asked', (tester) async {
    final h = Harness()..store.changes = const UnsentChanges(queued: 1);
    await h.pump(tester);
    await _tap(tester, const Key('departure-send-button'));
    expect(find.text('Sync requested.'), findsOneWidget);
  });

  group('joining without a connection', () {
    testWidgets('on the switch, says a connection is needed to join', (
      tester,
    ) async {
      final h = Harness()..server.invitations = [('inv-1', 'Serra')];
      h.server.answers['/accept'] = () async =>
          throw http.ClientException('off');
      await h.pump(tester, location: '/organization/invitations/inv-1');
      await _tap(tester, _confirm);
      expect(find.text('You need a connection to join.'), findsOneWidget);
    });

    testWidgets('on a card, says the same', (tester) async {
      final h = Harness()
        ..server.organization = null
        ..server.invitations = [('inv-1', 'Serra')];
      h.server.answers['/profile'] = () async =>
          FakeServer.problem(500, 'internal.error');
      h.server.answers['/accept'] = () async =>
          throw http.ClientException('off');
      await h.pump(tester, location: '/cards');
      await _tap(tester, const Key('invitation-button-inv-1'));
      expect(find.text('You need a connection to join.'), findsOneWidget);
    });

    testWidgets('and unconfirmed, claims nothing was left', (tester) async {
      final h = Harness()
        ..server.organization = null
        ..server.invitations = [('inv-1', 'Serra')];
      h.server.answers['/profile'] = () async =>
          FakeServer.problem(500, 'internal.error');
      await h.pump(tester, location: '/cards');
      h.server.offline = true;
      await _tap(tester, const Key('invitation-button-inv-1'));
      expect(
        find.text('We could not confirm whether you joined.'),
        findsOneWidget,
      );
    });
  });

  testWidgets('in Portuguese', (tester) async {
    final h = Harness()..server.outcome = 'delete_organization';
    await h.pump(tester, locale: const Locale('pt', 'PT'));
    expect(find.text('Sair da organização'), findsOneWidget);
    expect(find.text('Sair elimina Melargil'), findsOneWidget);
    expect(find.textContaining('Não há mais membros.'), findsOneWidget);
    expect(
      find.text('Compreendo que esta ação não pode ser desfeita'),
      findsOneWidget,
    );
  });
}
