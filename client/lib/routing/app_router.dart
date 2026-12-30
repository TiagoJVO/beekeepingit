import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../core/auth/auth_controller.dart';
import '../core/diagnostics/log.dart';
import '../core/sync/powersync_schema.dart';
import '../core/widgets/unsaved_changes.dart';
import '../features/account/account_screen.dart';
import '../features/account/licences_screen.dart';
import '../features/activities/activities_list_screen.dart';
import '../features/activities/activity_detail_screen.dart';
import '../features/activities/add_activity_screen.dart';
import '../features/activities/new_activity_flow_screen.dart';
import '../features/apiaries/apiaries_list_screen.dart';
import '../features/apiaries/apiary_activities_screen.dart';
import '../features/apiaries/apiary_detail_screen.dart';
import '../features/apiaries/apiary_form_screen.dart';
import '../features/auth/leaving_screen.dart';
import '../features/auth/login_screen.dart';
import '../features/export/export_screen.dart';
import '../features/history/history_screen.dart';
import '../features/home/home_screen.dart';
import '../features/journeys/journey_detail_screen.dart';
import '../features/journeys/journey_form_screen.dart';
import '../features/journeys/journey_stats_detail_screen.dart';
import '../features/journeys/journey_status.dart';
import '../features/journeys/journeys_list_screen.dart';
import '../features/members/members_screen.dart';
import '../features/organization/departure_screen.dart';
import '../features/organization/organization_details_screen.dart';
import '../features/organization/organization_repository.dart';
import '../features/organization/organization_screen.dart';
import '../features/organization/organization_waiting_screen.dart';
import '../features/profile/profile_repository.dart';
import '../features/profile/profile_screen.dart';
import '../features/stock_declarations/stock_declaration_detail_screen.dart';
import '../features/stock_declarations/stock_declarations_screen.dart';
import '../features/sync/sync_needs_fix_screen.dart';
import '../features/todos/todo_detail_screen.dart';
import '../features/todos/todo_filters.dart';
import '../features/todos/todo_form_screen.dart';
import '../features/todos/todos_list_screen.dart';
import '../shell/app_shell.dart';
import 'not_found_screen.dart';

final _apiariesBranchKey = GlobalKey<NavigatorState>(
  debugLabel: 'apiariesBranch',
);
final _activitiesBranchKey = GlobalKey<NavigatorState>(
  debugLabel: 'activitiesBranch',
);
final _homeBranchKey = GlobalKey<NavigatorState>(debugLabel: 'homeBranch');
final _journeysBranchKey = GlobalKey<NavigatorState>(
  debugLabel: 'journeysBranch',
);
final _todosBranchKey = GlobalKey<NavigatorState>(debugLabel: 'todosBranch');

/// App routing for the walking-skeleton slice plus profile (FR-ONB-1, #25),
/// organization (FR-ONB-2, FR-TEN-2, NFR-ROL-1, #26) onboarding enforcement,
/// and account settings (FR-AU-1, #29). Unauthenticated users are sent to
/// /login; once logged in, an incomplete profile is routed to /profile; once
/// the profile is complete but there's no organization yet, /organization/new;
/// both gates block every other route (AC bullet 3) until satisfied. Once both
/// are done, the /home summary is the landing screen (#658, D-35, amending
/// D-29's Tasks landing).
/// /organization/members (#27,
/// admin-only server-side) and /account (#29) are reachable once onboarded —
/// neither is part of the onboarding gate itself, just normal authenticated
/// routes. Exposed as a provider so widget tests can override
/// auth/profile/organization.
/// The onboarding destinations a profile-complete user with NO organization
/// is allowed to sit on. `/organization/new` stays the default landing; the
/// waiting route is the second exit added by the FR-ONB-2 / D-3 amendment
/// (#365 live testing).
///
/// An explicit two-element set, never a `/organization/*` prefix match — a
/// prefix would also admit `/organization/members`, making a members screen
/// reachable before the user has any membership at all, and no existing test
/// would have caught it.
const _orgOnboardingLocations = {'/organization/new', '/organization/waiting'};

/// Where every unmatched location is answered (#638) — declared as the route
/// nested under `/home` further down. Named once because `onException` both
/// navigates to it and compares against it, and the two drifting apart would
/// silently re-arm the unbounded loop that comparison exists to bound.
const _notFoundLocation = '/home/not-found';

/// Sends the router to [_notFoundLocation] **without leaving the URL that
/// failed behind in the browser's history** (#841, FR-UX-2, D-10).
///
/// A plain `router.go()` is reported to the engine with push semantics, so on
/// web (and in the installed PWA) the not-found screen stacks ON TOP of the
/// entry the browser created for the stale link. Browser — or Android system —
/// Back then returns to the URL that failed, which re-fires `onException` and
/// pushes forward again: the one exit that cannot reach the referring page.
///
/// [Router.neglect] is the framework's own answer: it marks this build cycle's
/// route-information report as "do not add a history entry", so the engine
/// overwrites the current entry instead of pushing a new one. It is scoped to
/// the one navigation inside the callback — ordinary navigation keeps pushing,
/// which is what makes Back work everywhere else.
///
/// It is deliberately still a `go()` and not `replace()`/`pushReplacement()`:
/// those two rewrite the PAGE stack (dropping `/home` from underneath), which
/// would undo #638's reason for nesting this route under `/home` — the shell's
/// Back has to pop somewhere real. Only the history entry is replaced.
///
/// WEIGHED, not overlooked: every `GoException` lands in `onException`, not
/// just an unmatched inbound URL, and when one is raised by an in-app hop (a
/// stale in-app link, or anything thrown out of `redirect`) the entry being
/// overwritten is the page the user was ON, not a failed URL — so browser Back
/// then skips that page. That is the lesser harm: the shell's Back and the
/// screen's own action both still reach Home, whereas the pushing version
/// traps Back on a URL that leads nowhere, which is the defect.
///
/// The context has to come from the navigator, not from the one `onException`
/// hands us: that one is the `Router` element itself, which sits ABOVE the
/// scope [Router.neglect] looks up — passing it would throw on the lookup's
/// own null assertion. On the very first parse of a cold load there is no
/// navigator yet; the plain `go()` fallback is correct there because go_router
/// has not reported anything to the engine yet, and its first report replaces
/// unconditionally. That is a go_router internal, so the cold-load case is
/// pinned by its own test rather than left resting on this comment.
void _goToNotFound(GoRouter router) {
  final navigatorContext = router.routerDelegate.navigatorKey.currentContext;
  if (navigatorContext == null) {
    router.go(_notFoundLocation);
    return;
  }
  Router.neglect(navigatorContext, () => router.go(_notFoundLocation));
}

/// Sign-out and a lost membership are never held up.
bool _mustLeave(Ref ref) {
  final organization = ref.read(organizationProvider);
  return !ref.read(isAuthenticatedProvider) ||
      (ref.read(leavingForProviderProvider)?.takesOverScreen ?? false) ||
      (!organization.isLoading && organization.value == null);
}

/// `?from=leave` sends Back to the leaving screen, or to the invitation that
/// sent the person there. Only an id is taken from the query.
String _backFromLeaving(GoRouterState state) {
  final query = state.uri.queryParameters;
  final invitation = query['invitation'];
  return query['from'] != 'leave'
      ? '/account'
      : invitation == null
      ? '/organization/leave'
      : '/organization/invitations/${Uri.encodeComponent(invitation)}';
}

/// Browser Back closes what is open over a page of [branch] and stays on it
/// (#1004). True when it closed something.
bool _closeOverlay(BuildContext context, GlobalKey<NavigatorState>? branch) =>
    closeTopOverlay([
      GoRouter.of(context).routerDelegate.navigatorKey.currentState,
      branch?.currentState,
    ]);

/// `onExit` for a route without a form whose screen opens a dialog.
ExitCallback _closeOverlaysOnExit(
  Ref ref, [
  GlobalKey<NavigatorState>? branch,
]) =>
    (context, state) => _mustLeave(ref) || !_closeOverlay(context, branch);

/// The page key is the path template, so without this the screen of one activity
/// would be reused for the next one, a delete still running included.
Key _activityKey(GoRouterState state) =>
    ValueKey(state.pathParameters['activityId']);

/// `onExit` for the form routes (#829, #968): asks before unsaved edits are
/// dropped, however the form is left. One instance serves all the routes, so
/// there is one pending answer. Each time it lets a location go it counts it in
/// [exits], which is how [_ShellForm] knows the next visit is a new one.
ExitCallback Function([GlobalKey<NavigatorState>?]) _confirmDiscardOnExit(
  Ref ref,
  Map<String, int> exits,
) {
  Future<bool>? prompt;
  RouteInformation? promptedFor;
  return ([branch]) => (context, state) {
    bool leave() {
      exits.update(state.matchedLocation, (n) => n + 1, ifAbsent: () => 1);
      return true;
    }

    final guard = ref.read(unsavedChangesProvider.notifier);
    // The flag is cleared here because the screen's dispose, during the rebuild
    // that removes it, is too late to change a provider.
    if (_mustLeave(ref)) {
      guard.markClean();
      return leave();
    }
    // The router asks again about the same navigation when it refreshes: that
    // waits for the one answer. A new navigation closes the prompt below.
    final navigation = GoRouter.of(context).routeInformationProvider.value;
    if (prompt != null &&
        identical(navigation, promptedFor) &&
        ref.read(unsavedChangesProvider)) {
      return prompt!;
    }
    if (_closeOverlay(context, branch)) return false;
    if (guard.writing) return false;
    if (!ref.read(unsavedChangesProvider)) return leave();
    promptedFor = navigation;
    return prompt = showDiscardChangesDialog(context)
        .then((discard) {
          if (!discard) return false;
          guard.markClean();
          return leave();
        })
        .whenComplete(() => prompt = null);
  };
}

/// A form inside the shell. Its tab keeps it alive and go_router reuses it (the
/// page key is the path template), while a form loads its record only once. So
/// it starts afresh for another location, and for a new visit to one it has
/// left. The query is not part of that: a form keeps the one it opened with.
class _ShellForm extends StatefulWidget {
  const _ShellForm(this.location, this.exits, this.form);

  final String location;
  final Map<String, int> exits;
  final Widget form;

  @override
  State<_ShellForm> createState() => _ShellFormState();
}

class _ShellFormState extends State<_ShellForm> {
  Key? _key;

  @override
  Widget build(BuildContext context) {
    final router = GoRouter.of(context);
    // Not the page builder: go_router does not rebuild a tab that returns to
    // where it was.
    return ListenableBuilder(
      listenable: router.routerDelegate,
      builder: (context, _) {
        // Only while it is the page shown: one being left stays as it is.
        if (_key == null || router.state.matchedLocation == widget.location) {
          _key = ValueKey((widget.location, widget.exits[widget.location]));
        }
        return KeyedSubtree(key: _key, child: widget.form);
      },
    );
  }
}

final routerProvider = Provider<GoRouter>((ref) {
  // Re-evaluate redirects whenever auth, the profile fetch, or the
  // organization fetch itself changes (listening to the raw providers, not
  // their derived completeness bools, so a loading->resolved transition
  // always re-triggers redirect even when the resolved value happens to
  // equal the loading-time default — see profileProvider's own note).
  final refresh = ValueNotifier<int>(0);
  ref.onDispose(refresh.dispose);
  ref.listen(isAuthenticatedProvider, (_, _) => refresh.value++);
  // A failed code exchange ends the loading without changing the line above.
  ref.listen(
    authControllerProvider.select((auth) => auth.isLoading),
    (_, _) => refresh.value++,
  );
  ref.listen(profileProvider, (_, _) => refresh.value++);
  ref.listen(organizationProvider, (_, _) => refresh.value++);
  ref.listen(leavingForProviderProvider, (_, _) => refresh.value++);

  final exits = <String, int>{};
  final confirmDiscard = _confirmDiscardOnExit(ref, exits);
  Widget shellForm(GoRouterState state, Widget form) =>
      _ShellForm(state.matchedLocation, exits, form);

  return GoRouter(
    // Home is the landing screen (#658, D-35, amending D-29). D-29's own
    // rationale is why: the daily field workflow starts from "what do I need
    // to do today" — and a raw task list answers that for one tab only, and
    // answers nothing at all for a new organization. The /home summary
    // answers it across tasks, journeys and apiaries at once. The two
    // redirect targets below are the same decision and must stay in step
    // with this one.
    initialLocation: '/home',
    refreshListenable: refresh,
    // Unmatched locations (#638, FR-UX-2, NFR-I18N-1). Without this
    // go_router answers for the app: it renders its own fallback page —
    // `GoException: no routes for location: /activities/new` above a bare
    // "Home" link — built by the ROOT navigator, so the whole [AppShell]
    // goes with it. A user arriving from a stale bookmark or a shared link
    // was shown the framework's diagnostics, in English whatever their
    // locale, with a single escape and no navigation.
    //
    // `onException` rather than `errorBuilder` precisely so the answer can
    // be a real route: `errorBuilder` renders outside the shell by
    // construction, while redirecting into `/home/not-found` (below) makes
    // the not-found screen an ordinary page of the app, with every shell
    // affordance intact and Home one Back away.
    //
    // The attempted location is LOGGED, never rendered: it is diagnostics,
    // and putting an arbitrary untranslated path back on the screen is the
    // very thing #638 reports. The PATH only — an inbound link's query and
    // fragment are the parts that could carry a token, and the path alone is
    // the whole diagnostic.
    //
    // How it navigates there matters as much as where: see [_goToNotFound]
    // for why the hop replaces the browser's current history entry rather
    // than pushing over it (#841).
    onException: (context, state, router) {
      appLog(
        'router exception at ${state.uri.path} — showing the not-found screen',
        name: 'routing',
        level: LogLevel.info,
        error: state.error,
      );
      // Every GoException lands here, not just "no routes for location":
      // go_router also wraps anything thrown out of the `redirect` below. If
      // that ever happens, re-navigating would throw again on the next parse
      // and loop unbounded — `redirectLimit` does not help, because each
      // `go()` starts a fresh parse with a fresh history. Bailing out when we
      // are already at the destination bounds it at one hop: the worst case
      // degrades to go_router's own fallback page, which is what shipped
      // before this route existed, rather than to a spin.
      if (state.uri.path == _notFoundLocation) return;
      _goToNotFound(router);
    },
    redirect: (context, state) {
      // Before every other rule: the sign-in page must not show while the
      // browser is still on its way (#1106).
      final atLeaving = state.matchedLocation == '/leaving';
      // Also while a returning code is exchanged.
      final returning =
          ref.read(authControllerProvider).isLoading &&
          ref.read(authControllerProvider.notifier).isReturningFromProvider;
      if (returning ||
          (ref.read(leavingForProviderProvider)?.takesOverScreen ?? false)) {
        return atLeaving ? null : '/leaving';
      }
      final authed = ref.read(isAuthenticatedProvider);
      final atLogin = state.matchedLocation == '/login';
      if (!authed) return atLogin ? null : '/login';
      if (atLogin || atLeaving) return '/home';

      final atProfile = state.matchedLocation == '/profile';
      final profileAsync = ref.read(profileProvider);
      // Don't gate on an unresolved fetch — wait for the real answer rather
      // than bouncing to /profile (or getting stuck there) on a loading
      // flicker; the listen above re-runs this once the fetch settles.
      if (profileAsync.isLoading) return null;
      final profileComplete = profileAsync.value?.profileComplete ?? false;
      if (!profileComplete) return atProfile ? null : '/profile';

      final atOrgOnboarding = _orgOnboardingLocations.contains(
        state.matchedLocation,
      );
      final organizationAsync = ref.read(organizationProvider);
      // Same "don't gate on loading" rule as the profile check above: only
      // react once the fetch has actually resolved, one way or the other.
      if (organizationAsync.isLoading) return null;
      final hasOrganization = organizationAsync.value != null;
      if (!hasOrganization) {
        return atOrgOnboarding ? null : '/organization/new';
      }
      // A user who has just finished onboarding lands on the same Home
      // summary as a returning user (#658, D-35, amending D-29) — and it is
      // the new organization that needs it most: its Tasks list is empty, so
      // the old Tasks landing would have greeted every first-run user with
      // nothing at all.
      if (atOrgOnboarding) return '/home';

      return null;
    },
    routes: [
      GoRoute(
        path: '/login',
        name: 'login',
        builder: (context, state) => const LoginScreen(),
      ),
      GoRoute(
        path: '/leaving',
        name: 'leaving',
        builder: (context, state) => const LeavingScreen(),
      ),
      GoRoute(
        path: '/profile',
        name: 'profile',
        builder: (context, state) => const ProfileScreen(),
      ),
      GoRoute(
        path: '/organization/new',
        name: 'organizationNew',
        builder: (context, state) => const OrganizationScreen(),
      ),
      GoRoute(
        path: '/organization/waiting',
        name: 'organizationWaiting',
        builder: (context, state) => const OrganizationWaitingScreen(),
      ),
      // The leaves outside the shell have no navigation chrome, so each has its
      // own Back, under one rule (#820): Back goes to the leaf's parent.
      // Account's parent is `/home`; every screen listed in Account has
      // `/account`. A second entry point may name itself in the URL, and Back
      // then returns there (`/stock-declarations?from=needs-fix`).
      GoRoute(
        path: '/organization/members',
        name: 'organizationMembers',
        builder: (context, state) => const MembersScreen(),
      ),
      GoRoute(
        path: '/account',
        name: 'account',
        onExit: confirmDiscard(),
        builder: (context, state) => const AccountScreen(),
        routes: [
          GoRoute(
            path: 'licences',
            name: 'licences',
            builder: (context, state) => const LicencesScreen(),
          ),
        ],
      ),
      // The organization's own details (#296, FR-ONB-2/FR-AP-9): name,
      // address and the beekeeper registration-number default. A normal
      // authenticated route reached from the account screen — deliberately
      // NOT part of `_orgOnboardingLocations` above: that set gates a user
      // who has no organization yet, and this screen edits one that already
      // exists.
      GoRoute(
        path: '/organization/details',
        name: 'organizationDetails',
        onExit: confirmDiscard(),
        builder: (context, state) => const OrganizationDetailsScreen(),
      ),
      // The export of the organization's data (#69, FR-IE-1), every member's.
      GoRoute(
        path: '/organization/export',
        name: 'organizationExport',
        builder: (context, state) =>
            ExportScreen(backLocation: _backFromLeaving(state)),
      ),
      // Leaving, and switching by an invitation (#506, FR-ONB-3).
      GoRoute(
        path: '/organization/leave',
        name: 'organizationLeave',
        onExit: _closeOverlaysOnExit(ref),
        builder: (context, state) => const DepartureScreen(),
      ),
      GoRoute(
        path: '/organization/invitations/:id',
        name: 'organizationInvitation',
        onExit: _closeOverlaysOnExit(ref),
        builder: (context, state) =>
            DepartureScreen(invitationId: state.pathParameters['id']),
      ),
      // The stock-declaration log (#298, FR-AP-10). A normal authenticated
      // route reached from the account screen and from the needs-fix list's
      // "Fix" action — nothing else in the app links here, deliberately
      // (declarations are advisory record-keeping, so they never interrupt
      // the field flows).
      GoRoute(
        path: '/stock-declarations',
        name: 'stockDeclarations',
        onExit: _closeOverlaysOnExit(ref),
        // `?from=needs-fix` sends Back to that list (#819). A query, not
        // `extra`, so it survives a reload; only the known value counts, the
        // query text is never used as a location.
        builder: (context, state) =>
            state.uri.queryParameters['from'] == 'needs-fix'
            ? const StockDeclarationsScreen(backLocation: '/sync-needs-fix')
            : const StockDeclarationsScreen(),
        routes: [
          GoRoute(
            path: ':id',
            name: 'stockDeclarationDetail',
            builder: (context, state) => StockDeclarationDetailScreen(
              declarationId: state.pathParameters['id']!,
              backLocation: state.uri.queryParameters['from'] == 'needs-fix'
                  ? '/stock-declarations?from=needs-fix'
                  : '/stock-declarations',
            ),
          ),
        ],
      ),
      // The needs-fix list (EPIC-06 #7, D-12 notify-and-fix): offline writes
      // the server permanently rejected, retained in the local dead-letter so
      // the user can fix & re-queue them. A normal authenticated route (not
      // part of the onboarding gate), reached from the account screen, the
      // header badge, and the rejection toast's "Fix" action.
      GoRoute(
        path: '/sync-needs-fix',
        name: 'syncNeedsFix',
        onExit: _closeOverlaysOnExit(ref),
        builder: (context, state) =>
            SyncNeedsFixScreen(backLocation: _backFromLeaving(state)),
      ),
      // The app shell (FR-UX-2, #197): 5-tab bottom nav, each tab its own
      // navigation stack via StatefulShellRoute.indexedStack.
      //
      // BRANCH ORDER IS TAB ORDER — AppShell.tabs is the single source for
      // both the NavigationBar destinations and the `tabs[currentIndex]`
      // active-tab lookup, so these branches must stay in exactly that list's
      // order: apiaries · activities · home · journeys · todos (#658, D-35).
      // Each branch's ROOT route is also named exactly like its branch, which
      // AppShell's `canGoBack` derivation depends on to tell "at the tab root"
      // from "pushed deeper".
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigationShell) =>
            AppShell(navigationShell: navigationShell),
        branches: [
          StatefulShellBranch(
            navigatorKey: _apiariesBranchKey,
            routes: [
              GoRoute(
                path: '/apiaries',
                name: 'apiaries',
                builder: (context, state) => const ApiariesListScreen(),
                routes: [
                  GoRoute(
                    path: 'new',
                    name: 'apiaryNew',
                    onExit: confirmDiscard(_apiariesBranchKey),
                    builder: (context, state) =>
                        shellForm(state, const ApiaryFormScreen()),
                  ),
                  GoRoute(
                    path: ':id',
                    name: 'apiaryDetail',
                    builder: (context, state) => ApiaryDetailScreen(
                      apiaryId: state.pathParameters['id']!,
                    ),
                    routes: [
                      GoRoute(
                        path: 'edit',
                        name: 'apiaryEdit',
                        onExit: confirmDiscard(_apiariesBranchKey),
                        builder: (context, state) => shellForm(
                          state,
                          ApiaryFormScreen(
                            apiaryId: state.pathParameters['id'],
                          ),
                        ),
                      ),
                      // Full per-apiary activities list (#42, FR-AC-5):
                      // reached from the detail page's embedded preview once
                      // it caps. A properly-virtualized full-height list, so
                      // it scales to however many activities an apiary has —
                      // unlike the shrink-wrapped preview it links out from.
                      GoRoute(
                        path: 'activities',
                        name: 'apiaryActivities',
                        builder: (context, state) => ApiaryActivitiesScreen(
                          apiaryId: state.pathParameters['id']!,
                        ),
                      ),
                      // Add-activity entry point (#39, FR-AC-2): reachable
                      // from the apiary detail page.
                      GoRoute(
                        path: 'activities/new',
                        name: 'activityNew',
                        onExit: confirmDiscard(_apiariesBranchKey),
                        builder: (context, state) => shellForm(
                          state,
                          AddActivityScreen(
                            apiaryId: state.pathParameters['id']!,
                          ),
                        ),
                      ),
                      // Activity detail (#310, FR-AC-3/5/6, FR-TEN-2): the
                      // read-only view a tappable list row (per-apiary section
                      // or the main Activities tab) now opens, from which
                      // Edit/Delete are reached. Edit/delete themselves shipped
                      // earlier (#40/#41) reachable by direct route only; the
                      // edit form stays nested UNDER this detail route so its
                      // full path (`.../activities/:activityId/edit`) and
                      // `activityEdit` name are unchanged — no existing deep
                      // link breaks.
                      // Full per-apiary change history (#60, FR-HIS-1): the
                      // uncapped counterpart of the detail page's embedded
                      // HistorySection, same preview-then-full-screen split
                      // as `activities` above and for the same reason (a
                      // shrink-wrapped preview can't virtualize).
                      GoRoute(
                        path: 'history',
                        name: 'apiaryHistory',
                        builder: (context, state) => HistoryScreen(
                          entityType: apiaryEntityType,
                          entityId: state.pathParameters['id']!,
                        ),
                      ),
                      GoRoute(
                        path: 'activities/:activityId',
                        name: 'activityDetail',
                        onExit: _closeOverlaysOnExit(ref, _apiariesBranchKey),
                        builder: (context, state) => ActivityDetailScreen(
                          key: _activityKey(state),
                          apiaryId: state.pathParameters['id']!,
                          activityId: state.pathParameters['activityId']!,
                        ),
                        routes: [
                          GoRoute(
                            path: 'edit',
                            name: 'activityEdit',
                            onExit: confirmDiscard(_apiariesBranchKey),
                            builder: (context, state) => shellForm(
                              state,
                              AddActivityScreen(
                                apiaryId: state.pathParameters['id']!,
                                activityId: state.pathParameters['activityId']!,
                              ),
                            ),
                          ),
                          // Per-activity change history (#60, FR-HIS-1) —
                          // the same generic screen the apiary route above
                          // uses, differing only in the entity type it is
                          // pointed at.
                          GoRoute(
                            path: 'history',
                            name: 'activityHistory',
                            builder: (context, state) => HistoryScreen(
                              entityType: activityEntityType,
                              entityId: state.pathParameters['activityId']!,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
          StatefulShellBranch(
            navigatorKey: _activitiesBranchKey,
            routes: [
              // The main Activities tab (#43, FR-AC-6): every activity
              // across every apiary in the org, filterable by type/date
              // range. Per-apiary activity lists (#42) render on the apiary
              // detail page instead (apiaries branch above), not here.
              GoRoute(
                path: '/activities',
                name: 'activities',
                builder: (context, state) => const ActivitiesListScreen(),
                routes: [
                  // The Activities tab's own create flow (#634, FR-UX-2,
                  // FR-AC-2). It lives HERE, in the activities branch,
                  // rather than reusing `/apiaries/:id/activities/new`,
                  // precisely so the tab never switches under the user and
                  // Back returns to the Activities list — the same
                  // branch-ownership rule `journeyActivityDetail` below
                  // follows. `/activities/new` is the apiary step; picking
                  // an apiary navigates to the `:apiaryId` child, which
                  // go_router stacks under the picker page, so the choice is
                  // a real navigation step the user can Back out of to
                  // change (with exactly one apiary, or none, the parent
                  // handles it directly — see NewActivityFlowScreen).
                  GoRoute(
                    path: 'new',
                    name: 'activityNewChooseApiary',
                    onExit: confirmDiscard(_activitiesBranchKey),
                    builder: (context, state) =>
                        shellForm(state, const NewActivityFlowScreen()),
                    routes: [
                      GoRoute(
                        path: ':apiaryId',
                        name: 'activityNewForApiary',
                        onExit: confirmDiscard(_activitiesBranchKey),
                        builder: (context, state) => shellForm(
                          state,
                          NewActivityFlowScreen(
                            apiaryId: state.pathParameters['apiaryId'],
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
          // The Home tab (#658, D-35): the centre of the bottom nav, in the
          // slot the Assistant placeholder used to hold — see
          // home_screen.dart's own doc for what its summary sections show.
          //
          // #666: Home's three summary rows open the record they preview in
          // THIS branch (`todos/:id`, `journeys/:id`, `apiaries/:id` below),
          // not in the entity's own tab. Routing them into the owning branch
          // switched the selected tab under the user and took Home out of the
          // stack the shell's Back pops — from the app's LANDING screen
          // (D-35), for every row it renders. That rule, its boundary (one
          // hop: the record, not what lies past it) and the
          // `journeyActivityDetail` route below as its other instance are
          // documented once in routing/branch_local_navigation.dart, which is
          // also what every call site asks for a destination.
          StatefulShellBranch(
            navigatorKey: _homeBranchKey,
            routes: [
              GoRoute(
                path: '/home',
                name: 'home',
                builder: (context, state) => const HomeScreen(),
                routes: [
                  // Where `onException` above sends every unmatched location
                  // (#638, FR-UX-2, NFR-I18N-1). Nested UNDER `/home`, and in
                  // the home branch, for three reasons:
                  //
                  // * it keeps the app shell, which is the substance of the
                  //   defect — go_router's own fallback replaced the whole
                  //   shell, leaving a user who arrived from a stale link
                  //   with one link and no navigation at all;
                  // * nesting puts `/home` under it in the branch's stack, so
                  //   the shell's Back pops to Home. A sibling of `/home`
                  //   would render the same screen with a Back button that
                  //   popped nothing — a dead end wearing an exit's clothes;
                  // * Home is the app's landing screen (D-35), so the tab the
                  //   shell highlights while this shows is the one the user
                  //   is one Back away from anyway — none of the
                  //   branch-focus surprise the `journeyActivityDetail` route
                  //   below documents.
                  //
                  // Deliberately a LITERAL path, never a `/:path(.*)`
                  // catch-all: go_router matches routes in declaration order,
                  // and a catch-all in this branch would shadow the journeys
                  // and todos branches that follow it.
                  GoRoute(
                    path: 'not-found',
                    name: 'notFound',
                    builder: (context, state) => const NotFoundScreen(),
                  ),
                  // Home's own copies of the three records its summary
                  // previews (#666, FR-UX-1/FR-UX-2, D-35). The SAME screens
                  // the owning branches render — a copy of the route, never
                  // of the screen — reached from Home's rows so the tab never
                  // switches under the user and Back pops to Home, the same
                  // reason `not-found` above is nested here rather than
                  // declared beside `/home`.
                  //
                  // Read-only landings, and deliberately leaves: an action
                  // taken ON one of them (edit, "view all", history) routes
                  // into the entity's owning branch, where those surfaces
                  // live and where the user has now gone to work — see
                  // branch_local_navigation.dart's one-hop boundary. Home
                  // therefore owns three routes, not a shadow copy of every
                  // detail route in the app.
                  //
                  // Path segments mirror the owning branches (`todos/:id`,
                  // not `todo/:id`) so a Home-branch location reads as the
                  // owning location with `/home` in front of it.
                  GoRoute(
                    path: 'todos/:id',
                    name: 'homeTodoDetail',
                    builder: (context, state) =>
                        TodoDetailScreen(todoId: state.pathParameters['id']!),
                  ),
                  GoRoute(
                    path: 'journeys/:id',
                    name: 'homeJourneyDetail',
                    builder: (context, state) => JourneyDetailScreen(
                      journeyId: state.pathParameters['id']!,
                    ),
                    routes: [
                      // A journey previews its own activities, and a preview
                      // row is reading, not doing — so a tap on one inside
                      // Home's copy stays in Home's stack, exactly as the
                      // journeys branch's own `journeyActivityDetail` keeps
                      // it inside a journey. Same screen, same `?apiaryId=`
                      // convention; edit/delete/history remain the
                      // apiaries-branch route's alone.
                      GoRoute(
                        path: 'activities/:activityId',
                        name: 'homeJourneyActivityDetail',
                        onExit: _closeOverlaysOnExit(ref, _homeBranchKey),
                        builder: (context, state) => ActivityDetailScreen(
                          key: _activityKey(state),
                          apiaryId: state.uri.queryParameters['apiaryId'] ?? '',
                          activityId: state.pathParameters['activityId']!,
                        ),
                      ),
                    ],
                  ),
                  GoRoute(
                    path: 'apiaries/:id',
                    name: 'homeApiaryDetail',
                    builder: (context, state) => ApiaryDetailScreen(
                      apiaryId: state.pathParameters['id']!,
                    ),
                    routes: [
                      // Likewise for the apiary detail page's own embedded
                      // activity preview (#42).
                      GoRoute(
                        path: 'activities/:activityId',
                        name: 'homeActivityDetail',
                        onExit: _closeOverlaysOnExit(ref, _homeBranchKey),
                        builder: (context, state) => ActivityDetailScreen(
                          key: _activityKey(state),
                          apiaryId: state.pathParameters['id']!,
                          activityId: state.pathParameters['activityId']!,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
          StatefulShellBranch(
            navigatorKey: _journeysBranchKey,
            routes: [
              // The main Journeys tab (#45, FR-JO-4): every journey in the
              // org, unfiltered (date-range/type filtering is #47).
              GoRoute(
                path: '/journeys',
                name: 'journeys',
                // ?status= (#658, D-35) lands the tab filtered to one
                // journey status — `/journeys?status=open` is what Home's
                // "view all journeys" link hands off to. Validated by
                // journey_status.dart's own known-status lookup, which
                // yields null (no status filter) for anything else, so a
                // stale deep link degrades instead of emptying the list.
                builder: (context, state) => JourneysListScreen(
                  initialStatusFilter: knownJourneyStatusOrNull(
                    state.uri.queryParameters['status'],
                  ),
                ),
                routes: [
                  GoRoute(
                    path: 'new',
                    name: 'journeyNew',
                    onExit: confirmDiscard(_journeysBranchKey),
                    builder: (context, state) =>
                        shellForm(state, const JourneyFormScreen()),
                  ),
                  // Journey detail (#48, FR-JO-3, D-21): apiaries visited,
                  // per-apiary activities (attributed via stored journey_id),
                  // and the #49 stats section — reached by tapping a list
                  // row. Edit/close/delete stay on the existing form, nested
                  // UNDER this route so its full path
                  // (`.../:id/edit`) and `journeyEdit` name are unchanged —
                  // no existing deep link breaks (mirrors activityDetail's
                  // own edit-nesting precedent above).
                  GoRoute(
                    path: ':id',
                    name: 'journeyDetail',
                    builder: (context, state) => JourneyDetailScreen(
                      journeyId: state.pathParameters['id']!,
                    ),
                    routes: [
                      GoRoute(
                        path: 'edit',
                        name: 'journeyEdit',
                        onExit: confirmDiscard(_journeysBranchKey),
                        builder: (context, state) => shellForm(
                          state,
                          JourneyFormScreen(
                            journeyId: state.pathParameters['id']!,
                          ),
                        ),
                      ),
                      // Full per-journey change history (#315, FR-HIS-1): the
                      // uncapped counterpart of the detail page's embedded
                      // HistorySection, the same generic screen the apiary /
                      // activity history routes use, differing only in the
                      // entity type it is pointed at.
                      GoRoute(
                        path: 'history',
                        name: 'journeyHistory',
                        builder: (context, state) => HistoryScreen(
                          entityType: journeyEntityType,
                          entityId: state.pathParameters['id']!,
                        ),
                      ),
                      // Journey-scoped activity detail (#384): the SAME
                      // ActivityDetailScreen the apiaries-branch route above
                      // renders, reached instead from within a journey's own
                      // stack — a tap from journey_detail_screen.dart's
                      // embedded ActivityListView goes here rather than
                      // crossing into the apiaries branch (that tab would
                      // otherwise silently steal focus, and the shell's Back
                      // would land on the apiary instead of the journey).
                      // apiaryId travels as a query parameter (not a path
                      // segment — this route's own identity is journey-
                      // scoped) so the page still deep-links/reloads without
                      // needing a live lookup first. Edit/delete/history stay
                      // reachable only via the apiaries-branch route (its own
                      // doc comment) — this route exists purely so Back has
                      // somewhere correct to return to.
                      //
                      // #666 folded this into ONE rule with the home branch's
                      // three copies above rather than leaving it a
                      // one-off: routing/branch_local_navigation.dart states
                      // it, and `ActivityListView`'s rows now ask that file
                      // where to go instead of taking a per-caller override
                      // from journey_detail_screen.dart.
                      GoRoute(
                        path: 'activities/:activityId',
                        name: 'journeyActivityDetail',
                        onExit: _closeOverlaysOnExit(ref, _journeysBranchKey),
                        builder: (context, state) => ActivityDetailScreen(
                          key: _activityKey(state),
                          apiaryId: state.uri.queryParameters['apiaryId'] ?? '',
                          activityId: state.pathParameters['activityId']!,
                        ),
                      ),
                      // "More stats" per-apiary breakdown (#391) — a sibling
                      // of `edit`, same nesting precedent (full path
                      // `.../:id/stats`, reached from the #49 stats
                      // section's own "More stats" button).
                      GoRoute(
                        path: 'stats',
                        name: 'journeyStats',
                        builder: (context, state) => JourneyStatsDetailScreen(
                          journeyId: state.pathParameters['id']!,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
          StatefulShellBranch(
            navigatorKey: _todosBranchKey,
            routes: [
              GoRoute(
                path: '/todos',
                name: 'todos',
                // ?status= / ?due= (#658, D-35) land the tab already
                // filtered — what Home's "view all tasks" link needs to
                // hand off "the same set" it previewed. Both parse via
                // todo_filters.dart's own name lookups, which return null
                // (keep the screen's default) for anything unknown, so a
                // stale or hand-edited deep link degrades instead of
                // throwing. Same query-parameter convention as `new`'s
                // own ?apiaryId= below.
                builder: (context, state) => TodosListScreen(
                  initialStatusFilter: todoStatusFilterFromName(
                    state.uri.queryParameters['status'],
                  ),
                  initialDueFilter: todoDueFilterFromName(
                    state.uri.queryParameters['due'],
                  ),
                ),
                routes: [
                  // Standalone create entry point (#293): reachable by
                  // direct navigation/deep-linking. #52's own quick-create
                  // is a bottom sheet, not a route, so there is no naming
                  // collision — this route exists independently of that
                  // story's own Todos-tab FAB.
                  GoRoute(
                    path: 'new',
                    name: 'todoNew',
                    onExit: confirmDiscard(_todosBranchKey),
                    // ?apiaryId= (#389) preserves the create-from-apiary
                    // flow that used to go through #52's quick-create
                    // sheet — see apiary_detail_screen.dart's own "New
                    // todo" action, which now routes here instead of
                    // opening that sheet.
                    builder: (context, state) => shellForm(
                      state,
                      TodoFormScreen(
                        initialApiaryId: state.uri.queryParameters['apiaryId'],
                      ),
                    ),
                  ),
                  // Todo detail (#293, FR-TD-1, FR-HIS-1): every field,
                  // read-only, plus a complete/reopen toggle — reached by
                  // tapping a row on the main Todos tab. Edit stays nested
                  // UNDER this route (mirrors activityDetail's/
                  // journeyDetail's own edit-nesting precedent above) so its
                  // full path (`.../:id/edit`) and `todoEdit` name are
                  // stable.
                  GoRoute(
                    path: ':id',
                    name: 'todoDetail',
                    builder: (context, state) =>
                        TodoDetailScreen(todoId: state.pathParameters['id']!),
                    routes: [
                      GoRoute(
                        path: 'edit',
                        name: 'todoEdit',
                        onExit: confirmDiscard(_todosBranchKey),
                        builder: (context, state) => shellForm(
                          state,
                          TodoFormScreen(todoId: state.pathParameters['id']),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    ],
  );
});
