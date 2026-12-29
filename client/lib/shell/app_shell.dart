import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../core/widgets/actions_speed_dial.dart';
import '../core/widgets/app_toast.dart';
import '../core/widgets/tap_target.dart';
import '../features/apiaries/apiaries_list_screen.dart';
import '../features/notifications/notification_events.dart';
import '../features/notifications/notification_feed_provider.dart';
import '../features/notifications/notification_models.dart';
import '../features/notifications/notification_preferences_repository.dart';
import '../features/settings/notification_settings_repository.dart';
import '../features/sync/sync_rejected_repository.dart';
import '../l10n/gen/app_localizations.dart';
import '../theming/brand_dimens.dart';
import '../theming/brand_icons.dart';
import '../theming/brand_tokens.dart';
import '../theming/brand_widgets.dart';
import 'sync_status.dart';

/// One quick-action's config (FR-UX-2), fed to the shell's [ActionsSpeedDial].
/// [onPressed] takes the [BuildContext] rather than being a bare [VoidCallback]
/// so every action shares the same `context.go(...)`-navigation shape — #389
/// retired the one action that used to instead open a bottom sheet
/// (`showTodoQuickCreateSheet`, #52's quick-create), so this could in
/// principle collapse to a bare route string now, but keeping the
/// `BuildContext`-taking shape avoids a second config type for one field.
/// Hero tagging and expanded/collapsed styling are the speed dial's own
/// concern now (#347), so this no longer carries a hero tag or a tonal flag.
class _FabAction {
  const _FabAction({
    required this.key,
    required this.label,
    required this.onPressed,
  });

  final Key key;
  final String Function(AppLocalizations l10n) label;
  final void Function(BuildContext context) onPressed;
}

/// Per-tab quick-add config for the contextual actions (FR-UX-2). Tabs with no
/// single right create action have no entry here, so [AppShell] omits the
/// control entirely — Home is the only such tab (#658, D-35: FR-UX-2's
/// quick-add is contextual to the active area, and Home's area is every area).
/// Activities used to be the other one, on the grounds that an activity always
/// needs an apiary context first; #634 overturned that — logging an activity is
/// the app's central field action, and the apiary context is a question the
/// flow can ask (new_activity_flow_screen.dart) rather than a reason to hide
/// the entry point from the tab named after it.
/// [secondary] is optional — only the Apiaries tab has one (#52): a "New todo"
/// action alongside its primary "New apiary" action. With two actions the
/// shell renders a single expandable "Actions" button (#347); with one, a
/// direct FAB.
class _FabConfig {
  const _FabConfig({required this.primary, this.secondary});

  final _FabAction primary;
  final _FabAction? secondary;

  /// The scope's actions, primary first, for [ActionsSpeedDial].
  List<_FabAction> get actions => [primary, ?secondary];
}

const _fabConfigByTab = <String, _FabConfig>{
  'apiaries': _FabConfig(
    primary: _FabAction(
      key: Key('shell-fab-new-apiary'),
      label: _apiaryFabLabel,
      onPressed: _openNewApiary,
    ),
    // A secondary, contextual quick-add (#52, FR-UX-2) — no pre-filled
    // apiary, since it's opened from the tab root, not a specific apiary.
    secondary: _FabAction(
      key: Key('shell-fab-new-todo'),
      label: _todoFabLabel,
      onPressed: _openNewTodo,
    ),
  ),
  // Activities (#634, FR-UX-2/FR-AC-2): the tab's own quick-add. An activity
  // is always recorded at an apiary, so this opens a flow that asks WHICH
  // apiary first (apiary -> type -> fields, the prototype's order) instead of
  // requiring the user to have navigated to one beforehand.
  'activities': _FabConfig(
    primary: _FabAction(
      key: Key('shell-fab'),
      label: _activityFabLabel,
      onPressed: _openNewActivity,
    ),
  ),
  // Journeys (#45): a journey isn't tied to a single apiary, so its own tab
  // root is a sensible "New journey" entry point, mirroring the Apiaries
  // tab's FAB.
  'journeys': _FabConfig(
    primary: _FabAction(
      key: Key('shell-fab'),
      label: _journeyFabLabel,
      onPressed: _openNewJourney,
    ),
  ),
  // Todos (#52, FR-TD-1): "the main screen" quick-create entry point — this
  // tab's own root IS "the main screen" FR-TD-1 refers to (distinct from
  // "the apiaries list", named separately in the same AC).
  'todos': _FabConfig(
    primary: _FabAction(
      key: Key('shell-fab'),
      label: _todoFabLabel,
      onPressed: _openNewTodo,
    ),
  ),
};

String _apiaryFabLabel(AppLocalizations l10n) => l10n.addApiary;
String _activityFabLabel(AppLocalizations l10n) => l10n.addActivityAction;
String _journeyFabLabel(AppLocalizations l10n) => l10n.addJourney;
String _todoFabLabel(AppLocalizations l10n) => l10n.addTodo;

void _openNewApiary(BuildContext context) => context.go('/apiaries/new');

/// The Activities tab's own create flow (#634) — a route in the ACTIVITIES
/// branch, not `/apiaries/:id/activities/new`, so the tab never switches
/// under the user and Back returns to the Activities list.
void _openNewActivity(BuildContext context) => context.go('/activities/new');

void _openNewJourney(BuildContext context) => context.go('/journeys/new');

/// Routes to the full create form (#389, replacing #52's quick-create
/// sheet) — no `?apiaryId=` query param, since both entry points wired to
/// this (the Apiaries tab's secondary FAB, the Todos tab's own primary FAB)
/// sit at a tab ROOT, not on a specific apiary, unlike the apiary detail
/// page's own contextual "New todo" action (apiary_detail_screen.dart),
/// which passes one.
void _openNewTodo(BuildContext context) => context.go('/todos/new');

/// The persistent app shell (FR-UX-2, #197): a 5-tab bottom nav wrapping a
/// [StatefulShellRoute] (one navigation stack per tab, per go_router's
/// idiomatic pattern), a header (contextual back, brand + screen title,
/// sync-status pill, account), an offline banner, and a contextual honey FAB.
///
/// The tab set is D-35's (#658): apiaries · activities · **home** · journeys ·
/// todos, Home at the centre in the slot the Assistant placeholder used to
/// hold. Every tab now has a real screen — the AI assistant stays an M8
/// roadmap item (FR-AI-*, D-8/D-11), it just no longer costs a fifth of the
/// field app's primary navigation while it waits.
///
/// [tabs] below is the SINGLE source for both the [NavigationBar] destinations
/// and the `tabs[currentIndex]` active-tab lookup, so **tab position is branch
/// position**: the `StatefulShellBranch` order in app_router.dart must match
/// this list exactly.
///
/// #650: [tabs] is also the single source for the desktop chrome — at window
/// widths >= [BrandDimens.breakpointExpanded] `build()` swaps the bottom
/// [NavigationBar] for a side [NavigationRail] built from the very same list,
/// so both chromes render the same five destinations in the same order and
/// share [_onSelectTab] verbatim (the `initialLocation: true` scope reset
/// behaves identically either way). See
/// [BrandDimens.breakpointExpanded]'s own doc for why 840, not the more
/// commonly cited 600, is the threshold.
class AppShell extends ConsumerWidget {
  const AppShell({required this.navigationShell, super.key});

  final StatefulNavigationShell navigationShell;

  static const tabs = [
    (
      route: 'apiaries',
      icon: BrandIcons.apiary,
      selectedIcon: BrandIcons.apiarySelected,
      label: _apiariesLabel,
    ),
    (
      route: 'activities',
      icon: BrandIcons.activity,
      selectedIcon: BrandIcons.activitySelected,
      label: _activitiesLabel,
    ),
    (
      route: 'home',
      icon: BrandIcons.home,
      selectedIcon: BrandIcons.homeSelected,
      label: _homeLabel,
    ),
    (
      route: 'journeys',
      icon: BrandIcons.journey,
      selectedIcon: BrandIcons.journeySelected,
      label: _journeysLabel,
    ),
    (
      route: 'todos',
      icon: BrandIcons.todo,
      selectedIcon: BrandIcons.todoSelected,
      label: _todosLabel,
    ),
  ];

  static String _apiariesLabel(AppLocalizations l10n) => l10n.apiariesTitle;
  static String _activitiesLabel(AppLocalizations l10n) => l10n.activitiesTitle;
  static String _homeLabel(AppLocalizations l10n) => l10n.homeTitle;
  static String _journeysLabel(AppLocalizations l10n) => l10n.journeysTitle;
  static String _todosLabel(AppLocalizations l10n) => l10n.todosTitle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final activeTab = tabs[navigationShell.currentIndex];
    final routeName = GoRouterState.of(context).topRoute?.name;

    // Note (HIGH-4): syncStatusProvider, syncNeedsFixCountProvider, and
    // apiariesViewProvider are deliberately NOT watched here. All three
    // change frequently (connectivity flips, upload progress, the list/map
    // toggle), and this build() also constructs the Scaffold/NavigationBar/
    // FAB chrome — watching them here would re-run all of that on every
    // change. Instead, _ShellHeader/_OfflineBanner/_ShellFab below are their
    // own ConsumerWidgets that watch only what they individually need, so a
    // change to one of these providers only rebuilds the small widget that
    // actually depends on it.

    _listenForSyncToasts(context, ref, l10n);

    // Whether there's somewhere to go back to *within the active tab's own
    // navigation stack* — e.g. Apiaries list -> apiary detail/form. Derived
    // from the matched route's own name rather than the branch Navigator's
    // canPop() (GlobalKey.currentState lags a frame behind a same-build
    // push, which made the back button miss its first render): each tab's
    // *root* route is named exactly like its branch (see the routes table in
    // app_router.dart) — any other matched name means we're pushed deeper.
    final canGoBack = routeName != null && routeName != activeTab.route;

    // #650, FR-UX-2: a **viewport**-level breakpoint, deliberately unlike
    // #632's row-level one — the shell's navigation has exactly one instance
    // and is always laid out against the window, with no narrower host to be
    // embedded in. See [BrandDimens.breakpointExpanded]'s own doc for why 840.
    final isExpanded =
        MediaQuery.sizeOf(context).width >= BrandDimens.breakpointExpanded;

    final bannersAndContent = Column(
      children: [
        const _OfflineBanner(),
        const _NeedsFixBanner(),
        Expanded(
          child: _ToastLift(active: canGoBack, child: navigationShell),
        ),
      ],
    );

    return Scaffold(
      appBar: _ShellHeader(
        title: _titleFor(routeName, activeTab, l10n),
        onBack: canGoBack ? () => _popBranch() : null,
        onSyncTap: () => context.go('/account'),
        onAccountTap: () => context.go('/account'),
      ),
      // #650: at expanded widths the rail sits beside the content, so the
      // offline/needs-fix banners move inside this Row's content column
      // (`bannersAndContent`) rather than spanning the whole body — they
      // annotate the content, not the window, so they belong to the right of
      // the rail.
      //
      // WORKAROUND, load-bearing — do not delete the `Semantics(container:
      // true, ...)` wrap below as dead weight. Without it, the rail's ENTIRE
      // compiled `SemanticsNode` subtree is silently dropped: this is a
      // confirmed Flutter framework defect
      // (https://github.com/flutter/flutter/issues/55758, "A11y of nested
      // Navigator seems broken", open since 2020, tracked for this repo as
      // #800), not an app bug. The Flutter team's own diagnosis there: a
      // `Navigator`'s route builds a `ModalBarrier` containing a
      // `BlockSemantics` widget, which drops the semantics of every sibling
      // painted BEFORE it within the same semantics container — even when
      // the rects never overlap, exactly this rail/content arrangement.
      // Reproduced independently for #650, app-code-free: a bare
      // `Row([NavigationRail, Divider, Expanded(Navigator(...))])` inside a
      // plain `MaterialApp` (no go_router, no Riverpod); go_router's real
      // `StatefulShellRoute.indexedStack` (this app's actual shape); and a
      // custom `navigatorContainerBuilder` returning the active branch
      // directly with no `IndexedStack`/`Offstage` at all — ruling both out
      // as the cause. `Scaffold.bottomNavigationBar` is unaffected, since
      // `Scaffold` composites it after `body` rather than as a `Row` sibling
      // of it. The fix below is the Flutter team's own recommended
      // workaround on that issue: give the `Navigator` its own explicit
      // semantics boundary so the `BlockSemantics` occlusion pass can no
      // longer reach past it into an earlier sibling. It changes no layout,
      // paint order, or focus-traversal order — see
      // `client/test/app_shell_test.dart`'s live-semantics rail/bottom-bar
      // tests (this now passes the SAME check the bar always has) and its
      // keyboard tab-order test.
      body: isExpanded
          ? Row(
              children: [
                NavigationRail(
                  key: const Key('shell-nav-rail'),
                  labelType: NavigationRailLabelType.all,
                  // A phone on its side is too low for five enlarged names.
                  scrollable: true,
                  selectedIndex: navigationShell.currentIndex,
                  onDestinationSelected: (index) => _onSelectTab(index),
                  destinations: [
                    for (final tab in tabs)
                      NavigationRailDestination(
                        icon: Icon(tab.icon),
                        selectedIcon: Icon(tab.selectedIcon),
                        // NavigationRailDestination takes no `key` param, so
                        // the shared `shell-tab-*` key rides a KeyedSubtree
                        // around the LABEL instead — rendered under
                        // `labelType.all` and stable across selection (unlike
                        // `icon`, which is swapped for `selectedIcon`). The
                        // label sits inside the destination's own ink well,
                        // so `tester.tap`/a real tap on it still selects the
                        // destination.
                        label: KeyedSubtree(
                          key: Key('shell-tab-${tab.route}'),
                          child: Text(tab.label(l10n)),
                        ),
                      ),
                  ],
                ),
                Expanded(
                  // See this block's opening comment — required, not
                  // decorative.
                  child: Semantics(container: true, child: bannersAndContent),
                ),
              ],
            )
          : bannersAndContent,
      floatingActionButton: _ShellFab(
        activeTabRoute: activeTab.route,
        canGoBack: canGoBack,
      ),
      // The navigation slot is the bar *plus* a gutter above it (#631,
      // FR-UX-2). A `Scaffold` anchors a fixed `SnackBar` — every confirmation
      // toast in the app, all 56 of them, shown through `ScaffoldMessenger`
      // and positioned by nobody — at the top of its bottom chrome, so
      // whatever this slot measures is what the toast clears. Putting the
      // gutter *inside* the slot therefore lifts the toast off the bar's top
      // edge without any screen, theme or call site knowing the bar's height:
      // the arithmetic stays the Scaffold's.
      //
      // Two things this deliberately is not. It is not
      // `SnackBarBehavior.floating`, whose margin would have done the same job
      // in one theme line: with the shell's FAB on screen Flutter lifts a
      // floating snack bar above the *FAB* instead, which measured 194px up
      // into the list a save had just returned to — clearing the navigation by
      // covering the content, the second half of #631. And it is not a
      // per-screen offset: screens outside the shell (login, onboarding,
      // account) have no bottom navigation and get no gutter, so their toasts
      // still sit on the safe-area bottom rather than floating over a gap.
      //
      // #650: at expanded widths the rail replaces this bar entirely
      // (`bottomNavigationBar: null`) — there is no gutter to reserve, so a
      // fixed toast there anchors straight at the window bottom, spanning the
      // rail. See docs/design/melargil-flutter-style.md's Toasts section for
      // why that trade is accepted rather than re-derived per screen.
      bottomNavigationBar: isExpanded
          ? null
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: BrandDimens.gapToastNav),
                _BottomBar(
                  selectedIndex: navigationShell.currentIndex,
                  onSelected: _onSelectTab,
                ),
              ],
            ),
    );
  }

  // Pops the active branch's own Navigator (via the key StatefulShellRoute
  // assigns each branch) — not the root GoRouter, since a shell branch's
  // pushed pages live in a nested Navigator the root router doesn't directly
  // control. `maybePop`, so a form route's `onExit` can ask first.
  void _popBranch() {
    final navigatorKey = navigationShell
        .route
        .branches[navigationShell.currentIndex]
        .navigatorKey;
    navigatorKey.currentState?.maybePop();
  }

  // `initialLocation: true` always resets the target branch to its root, so a
  // tab never carries over the previous session's scoped state (#345).
  void _onSelectTab(int index) =>
      navigationShell.goBranch(index, initialLocation: true);

  // Extracted out of build() (MEDIUM-7: oversized build()) — a self-contained
  // concern that doesn't need to sit inline in the widget-building method.
  // `ref.listen` (not `ref.watch`) means the provider changing doesn't trigger
  // a rebuild — only the SnackBar callback fires — so this doesn't reintroduce
  // HIGH-4's "watched too high up the tree" problem.
  //
  // #379: the rejected-write notice used to also live here, as a one-shot
  // SnackBar with a "Fix" action. Two bugs with that: (1) nothing ever hid it
  // once the rejection was resolved — a SnackBar with an action doesn't
  // auto-dismiss under accessible navigation, and it has no link to
  // [syncNeedsFixCountProvider] — so it could outlive the dead-letter row it
  // was about; (2) its "Fix" closure captured this build's context, which goes
  // stale once the user navigates to /account or /sync-needs-fix (both
  // top-level routes outside this shell), silently no-oping the action from
  // most screens. [_NeedsFixBanner] below replaces it: state-driven off the
  // same count, so it appears/disappears with the dead-letter queue itself,
  // and its own Fix button uses its own (always-current) build context.
  //
  // #82, D-24: also delivers the notification engine's own in-app
  // notifications (todo-due reminders, sync results) — both are the same
  // "non-blocking toast via this shell's own chrome" delivery D-24 calls
  // for, so they share this one method rather than a parallel listener.
  void _listenForSyncToasts(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
  ) {
    // Non-blocking notice when an offline edit lost a last-write-wins
    // conflict (sync.md §4.2/§8, D-12's notify-and-fix) — a toast, matching
    // #197's "toast confirmations on save/sync" pattern
    // (docs/design/prototype.md), not a dedicated screen: the user needs to
    // know it happened, not be interrupted. The full conflict record is the
    // entity-history/timeline UI (FR-HIS, #59-#62).
    //
    // Gated by both the master "Enable notifications" switch (#81, FR-ST-1,
    // D-24, #500) and the `sync_conflict` per-event preference (#82's
    // preference-key contract, D-24): this toast already existed (#58) as an
    // always-on, real-time notice — a conflict can only ever happen while a
    // sync attempt is in flight, which itself only happens while the app is
    // open (no background sync in the PWA phase), so there is no "missed
    // while closed" case to detect at app-open the way todo-due/sync-result
    // events need (notification_events.dart's own doc on why `sync_conflict`
    // has no engine-side detection of its own) — and so no dedup/backlog
    // state to preserve here the way `notification_checker.dart` must for
    // those: a suppressed real-time toast is simply never shown, there is
    // nothing to flood on re-enable.
    ref.listen(supersededNotificationProvider, (previous, next) {
      final change = next.value;
      if (change == null) return;
      final notificationsEnabled = ref
          .read(notificationSettingsRepositoryProvider)
          .isNotificationsEnabled();
      if (!notificationsEnabled) return;
      final conflictsEnabled = ref
          .read(notificationPreferencesRepositoryProvider)
          .isEnabled(notificationEventSyncConflict);
      if (!conflictsEnabled) return;
      showAppToast(ScaffoldMessenger.of(context), l10n.syncSupersededNotice);
    });

    // Todo-due-reminder / sync-result notifications (#82, D-24) queued by
    // the app-open/foreground check (`features/notifications/
    // notification_check_provider.dart`, wired at the app root in
    // `app.dart`). Same "toast via `ref.listen`" shape as the superseded
    // notice above — same accepted limitation too: a batch that finishes
    // before THIS shell ever mounts (e.g. the very first cold-start check,
    // while the user is still on /login or onboarding) is missed, exactly
    // like `supersededNotificationProvider`'s own real-time notice always
    // has been. [WidgetRef.listen] has no `fireImmediately` (by design —
    // see its own doc: a rebuild can't tell which call site is a fresh
    // subscription), so there is no safe way to also eagerly flush
    // already-queued state synchronously from `build()` here. In practice
    // the check's own async reads (`ref.read(...future)` in
    // notification_check_provider.dart) mean it resolves after this shell
    // has already mounted and registered this listener, for the same
    // reason `AppShell` itself only ever renders post-auth/onboarding.
    //
    // Notices, not confirmations (`showAppNotice`, not `showAppToast`): a
    // batch carries several distinct messages and each has to be readable, so
    // they queue, and a confirmation or a sync conflict raised meanwhile does
    // not drop the ones not yet seen (#821). D-24's "notifies once per
    // condition change" means a dropped one would never re-fire. They are not
    // about the screen underneath them: the shell raises them and the shell is
    // every tab, so a later one landing on another tab is not the cross-screen
    // leak #640 is about.
    ref.listen(notificationFeedProvider, (previous, next) {
      if (next.isEmpty) return;
      final messenger = ScaffoldMessenger.of(context);
      for (final notification in next) {
        showAppNotice(
          messenger,
          _engineNotificationMessage(l10n, notification),
          about: notification,
        );
      }
      // Marks this batch delivered so it's never shown twice — see
      // [NotificationFeedController.drain]'s own doc.
      ref.read(notificationFeedProvider.notifier).drain();
    });
  }

  // The header shows a per-route title, not just the tab label — e.g. "New
  // apiary" while pushed on top of the Apiaries tab — falling back to the
  // active tab's own label at the branch root. Named routes pushed within a
  // branch (apiaryNew, apiaryDetail, apiaryEdit) opt into a specific title
  // here; anything else just shows the tab label. Every tab ROOT — Home
  // included (#658, D-35) — deliberately has no case of its own: the
  // fallback already resolves each to its own tab label, so an entry here
  // would be redundant. The map view (#34/#35) is a sibling view within the
  // apiaries tab root (not a pushed route — see _ShellFab's own
  // apiariesViewProvider watch) so it doesn't need an entry here — the
  // segmented toggle itself is the view indicator (#35 AC), the header title
  // stays "Apiaries" for both views.
  String _titleFor(
    String? routeName,
    ({
      String route,
      IconData icon,
      IconData selectedIcon,
      String Function(AppLocalizations) label,
    })
    activeTab,
    AppLocalizations l10n,
  ) {
    return switch (routeName) {
      'apiaryNew' => l10n.newApiaryTitle,
      'apiaryDetail' => l10n.apiaryDetailTitle,
      // #666: the Home branch's own copies of the three records its summary
      // previews render the SAME screens as the routes they mirror, so they
      // carry the same titles — without these the header would say "Home"
      // over an apiary, which is the same class of lie #638 fixed for the
      // not-found screen below.
      'homeApiaryDetail' => l10n.apiaryDetailTitle,
      'homeActivityDetail' => l10n.activityDetailTitle,
      'homeJourneyActivityDetail' => l10n.activityDetailTitle,
      'homeJourneyDetail' => l10n.journeyDetailTitle,
      'homeTodoDetail' => l10n.todoDetailTitle,
      'apiaryEdit' => l10n.editApiaryTitle,
      'activityNew' => l10n.newActivityTitle,
      // #634's two-step flow in the activities branch: both steps are "New
      // activity" in the header — the apiary step names itself in its own
      // in-body heading, so the header stays the destination, not the step.
      'activityNewChooseApiary' => l10n.newActivityTitle,
      'activityNewForApiary' => l10n.newActivityTitle,
      'activityDetail' => l10n.activityDetailTitle,
      // #384: the journey-scoped activity detail route renders the same
      // ActivityDetailScreen as 'activityDetail' above — same title.
      'journeyActivityDetail' => l10n.activityDetailTitle,
      'activityEdit' => l10n.editActivityTitle,
      'apiaryActivities' => l10n.activitiesTitle,
      'apiaryHistory' ||
      'activityHistory' ||
      'journeyHistory' => l10n.historyScreenTitle,
      'journeyNew' => l10n.newJourneyTitle,
      'journeyDetail' => l10n.journeyDetailTitle,
      'journeyEdit' => l10n.editJourneyTitle,
      'journeyStats' => l10n.journeyStatsDetailTitle,
      'todoNew' => l10n.newTodoTitle,
      'todoDetail' => l10n.todoDetailTitle,
      'todoEdit' => l10n.editTodoTitle,
      // #638: the not-found screen is pushed inside the home branch, so
      // without this the header would title it "Home" — a small lie on the
      // one screen whose whole job is to stop lying about where the user is.
      'notFound' => l10n.notFoundTitle,
      _ => activeTab.label(l10n),
    };
  }
}

/// The bottom [NavigationBar], with names that are never broken inside a word.
///
/// Flutter's bar lets a name grow to 130% and wraps it, and a tab is only 72px
/// wide on a 360px phone: "Atividades" was drawn as "Atividad/es". So the five
/// names share the largest size, up to the one asked for, at which the widest
/// is on one line. The space between their letters goes first: without it bold
/// "Atividades" still has 12px on a 320px phone. The bar's own long-press
/// tooltip shows a name at the full text size (FR-AX-1, D-18).
class _BottomBar extends StatelessWidget {
  const _BottomBar({required this.selectedIndex, required this.onSelected});

  final int selectedIndex;
  final ValueChanged<int> onSelected;

  /// [NavigationBar]'s own limit for its labels.
  static const _maxLabelScale = 1.3;

  /// What stays free at the sides of the widest name, in all.
  static const _labelMargin = 2.0;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return LayoutBuilder(
      builder: (context, constraints) => NavigationBar(
        key: const Key('shell-bottom-nav'),
        labelTextStyle: _fittedStyle(context, constraints.maxWidth, l10n),
        selectedIndex: selectedIndex,
        onDestinationSelected: onSelected,
        destinations: [
          for (final tab in AppShell.tabs)
            NavigationDestination(
              key: Key('shell-tab-${tab.route}'),
              icon: Icon(tab.icon),
              selectedIcon: Icon(tab.selectedIcon),
              label: tab.label(l10n),
            ),
        ],
      ),
    );
  }

  WidgetStateProperty<TextStyle?> _fittedStyle(
    BuildContext context,
    double width,
    AppLocalizations l10n,
  ) {
    final theme = Theme.of(context);
    final themed = theme.navigationBarTheme.labelTextStyle!;
    // As the bar draws it: over the default style of its Material, and bold
    // when the system asks for bold text.
    var drawn = theme.textTheme.bodyMedium!.merge(themed.resolve(const {}));
    if (MediaQuery.boldTextOf(context)) {
      drawn = drawn.copyWith(fontWeight: FontWeight.bold);
    }
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context)
          .clamp(maxScaleFactor: _maxLabelScale),
    );
    double widest() {
      var width = 0.0;
      for (final tab in AppShell.tabs) {
        painter
          ..text = TextSpan(text: tab.label(l10n), style: drawn)
          ..layout();
        width = math.max(width, painter.width);
      }
      return width;
    }

    final room =
        (width - MediaQuery.paddingOf(context).horizontal) /
            AppShell.tabs.length -
        _labelMargin;
    if (widest() > room) drawn = drawn.copyWith(letterSpacing: 0);
    final fit = math.min(1.0, room / widest());
    painter.dispose();
    return WidgetStateProperty.resolveWith(
      (states) => themed
          .resolve(states)!
          .copyWith(
            fontSize: drawn.fontSize! * fit,
            letterSpacing: (drawn.letterSpacing ?? 0) * fit,
          ),
    );
  }
}

/// Gives a pushed screen's bottom up to the toast while one is showing, so it
/// does not cover pinned or floating buttons (#782, FR-UX-1). Done here, once:
/// a `ScaffoldMessenger` draws the toast in the shell's `Scaffold`, never in
/// the screen's own, so no screen can move its buttons out of the way itself.
/// Tab roots keep their place ([active] false).
///
/// Never takes more than half of a very short body. Taps are ignored while the
/// content moves, so that a second tap cannot land on whatever slid under the
/// finger.
class _ToastLift extends StatefulWidget {
  const _ToastLift({required this.active, required this.child});

  final bool active;
  final Widget child;

  @override
  State<_ToastLift> createState() => _ToastLiftState();
}

class _ToastLiftState extends State<_ToastLift>
    with SingleTickerProviderStateMixin {
  late final _height = AnimationController.unbounded(vsync: this);

  @override
  void initState() {
    super.initState();
    appToastHeight.addListener(_follow);
    _follow();
  }

  @override
  void didUpdateWidget(_ToastLift oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) _follow();
  }

  @override
  void dispose() {
    appToastHeight.removeListener(_follow);
    _height.dispose();
    super.dispose();
  }

  void _follow() {
    final target = widget.active ? appToastHeight.value : 0.0;
    if (target == _height.value && !_height.isAnimating) return;
    _height.animateTo(
      target,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOut,
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => AnimatedBuilder(
        animation: _height,
        child: widget.child,
        builder: (context, child) => Padding(
          padding: EdgeInsets.only(
            bottom: math.min(_height.value, constraints.maxHeight / 2),
          ),
          child: AbsorbPointer(absorbing: _height.isAnimating, child: child),
        ),
      ),
    );
  }
}

/// Resolves one notification engine event (#82, D-24) to its localized
/// toast text — the one display-site concern `notification_models.dart`
/// deliberately stays agnostic of (that file's own doc: "which value" lives
/// there, "which label" lives here). An exhaustive `switch` over the sealed
/// [AppNotification] hierarchy: adding a new variant is a compile error here
/// until this function (and the other one exhaustive switch, on
/// [TodoDueBucket]/[SyncNotificationOutcome]) is updated too.
String _engineNotificationMessage(
  AppLocalizations l10n,
  AppNotification notification,
) => switch (notification) {
  TodoDueAppNotification(:final title, :final bucket) => switch (bucket) {
    TodoDueBucket.dueSoon => l10n.notificationTodoDueSoon(title),
    TodoDueBucket.overdue => l10n.notificationTodoOverdue(title),
  },
  SyncResultAppNotification(:final outcome) => switch (outcome) {
    // Reuses the existing rejection-toast copy (#379) rather than a
    // duplicate string — same underlying event (a rejected offline write
    // needing a fix), just delivered through this app-open check instead of
    // the connector's own real-time stream.
    SyncNotificationOutcome.failure => l10n.syncRejectedNotice,
    SyncNotificationOutcome.success => l10n.notificationSyncCompleted,
  },
};

/// A [ConsumerWidget] (not [AppShell] itself, HIGH-4) so a sync-status or
/// needs-fix-count change only rebuilds this small header, not the whole
/// shell (Scaffold/NavigationBar/FAB) that [AppShell.build] also constructs.
class _ShellHeader extends ConsumerWidget implements PreferredSizeWidget {
  const _ShellHeader({
    required this.title,
    required this.onBack,
    required this.onSyncTap,
    required this.onAccountTap,
  });

  final String title;
  final VoidCallback? onBack;
  final VoidCallback onSyncTap;
  final VoidCallback onAccountTap;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final syncStatus = ref.watch(syncStatusProvider);
    // Count of offline writes awaiting a fix (D-12 notify-and-fix) — drives
    // the account-button badge. Defaults to 0 while the sync engine is still
    // opening, like the rest of the header's always-available state.
    final needsFixCount = ref.watch(syncNeedsFixCountProvider).value ?? 0;
    return AppBar(
      // The bee on a tab root (#1079); the back arrow takes its place deeper.
      leadingWidth: onBack == null ? 44 : null,
      leading: onBack == null
          ? const Center(child: BrandMark(size: 28))
          : IconButton(
              key: const Key('shell-back-button'),
              icon: const Icon(Icons.arrow_back),
              tooltip: MaterialLocalizations.of(context).backButtonTooltip,
              onPressed: onBack,
            ),
      automaticallyImplyLeading: false,
      titleSpacing: onBack == null ? 4 : 0,
      // The Playfair Display screen-title font + plum-header color come from
      // the theme's appBarTheme.titleTextStyle now (AppTheme), replacing the
      // old inline `fontFamily: 'Playfair Display'` that had no bundled font
      // and silently fell back to Roboto (#243).
      title: ScreenTitle(title),
      // Room for the badge of the last button.
      actionsPadding: const EdgeInsetsDirectional.only(end: 4),
      actions: [
        _SyncStatusPill(
          key: const Key('shell-sync-pill'),
          status: syncStatus,
          onTap: onSyncTap,
        ),
        const SizedBox(width: 4),
        // Account entry, badged when offline writes need fixing (D-12
        // notify-and-fix): the persistent affordance the rejection toast's
        // one-shot notice complements. The badge count also rides the tooltip
        // so it's announced to screen readers, not only shown visually.
        // The badge sits on the icon, inside the button, so that the header's
        // edge does not cut it.
        IconButton(
          key: const Key('shell-account-button'),
          icon: Badge(
            key: const Key('shell-needs-fix-badge'),
            isLabelVisible: needsFixCount > 0,
            backgroundColor: BrandTokens.dangerDark,
            textColor: BrandTokens.plum950,
            label: ExcludeSemantics(
              child: Text(
                needsFixCount > 9 ? '9+' : '$needsFixCount',
                textScaler: TextScaler.noScaling,
              ),
            ),
            child: const Icon(BrandIcons.account),
          ),
          tooltip: needsFixCount > 0
              ? l10n.syncNeedsFixCount(needsFixCount)
              : l10n.accountTitle,
          onPressed: onAccountTap,
        ),
      ],
    );
  }
}

class _SyncStatusPill extends StatelessWidget {
  const _SyncStatusPill({super.key, required this.status, required this.onTap});

  final SyncStatus status;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    // The pill sits on the plum header; its label/tint use the header's own
    // foreground (white).
    final onHeader =
        theme.appBarTheme.foregroundColor ?? theme.colorScheme.onSurface;
    // sync.md §8's per-record vocabulary (pending/syncing/synced/superseded/
    // rejected) generalized to the header's single connection-level pill:
    // error (last upload/download attempt failed and PowerSync is waiting to
    // retry — distinct from merely having no signal) · offline (with/without
    // a pending count) · waiting for signal (the connection-quality gate is
    // backing off, FR-OF-3/§7.1, #55) · syncing (upload/download in flight) ·
    // online/up-to-date. Honey is "not settled yet", red "uploads keep
    // failing", green "online and caught up". The icons (docs/brand/icons.md)
    // carry the same states on a narrow window, where there is no text.
    final color = status.hasError && !status.syncing
        ? BrandTokens.dangerDark
        : status.isOnline && !status.syncing
        ? BrandTokens.online
        : BrandTokens.honey;
    final (label, icon) = status.syncing
        ? (l10n.syncStatusSyncing, BrandIcons.syncing)
        : status.hasError
        ? (l10n.syncStatusError, BrandIcons.error)
        : status.isOnline
        ? (l10n.syncStatusOnline, BrandIcons.synced)
        : status.isWaitingForSignal
        ? (l10n.syncStatusWaitingForSignal, BrandIcons.waitingForSignal)
        : (
            status.pendingCount > 0
                ? l10n.syncStatusOfflinePending(status.pendingCount)
                : l10n.syncStatusOffline,
            BrandIcons.offline,
          );
    final compact =
        MediaQuery.sizeOf(context).width <
        BrandDimens.breakpointCompactHeader *
            (MediaQuery.textScalerOf(context).scale(14) / 14);
    final radius = BorderRadius.circular(compact ? 24 : 20);
    final pill = Material(
      color: onHeader.withValues(alpha: 0.12),
      borderRadius: radius,
      child: InkWell(
        borderRadius: radius,
        onTap: onTap,
        child: compact
            ? SizedBox.square(
                dimension: 48,
                child: Icon(icon, size: 22, color: color),
              )
            : ConstrainedBox(
                constraints: const BoxConstraints(
                  minHeight: kMinTapTarget,
                  minWidth: kMinTapTarget,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 9,
                        height: 9,
                        decoration: BoxDecoration(
                          color: color,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        label,
                        style: TextStyle(
                          color: onHeader,
                          fontWeight: FontWeight.w600,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
      ),
    );

    return Center(
      widthFactor: 1,
      child: Semantics(
        button: true,
        label: l10n.syncStatusSemanticLabel(label),
        child: compact
            ? Tooltip(message: label, excludeFromSemantics: true, child: pill)
            : pill,
      ),
    );
  }
}

/// A [ConsumerWidget] (HIGH-4) that watches [syncStatusProvider] itself and
/// decides whether to render at all — [AppShell.build] always includes this
/// widget in the tree unconditionally, rather than watching the provider
/// itself just to decide whether to include it, so a sync-status change only
/// rebuilds this small banner, not the whole shell.
class _OfflineBanner extends ConsumerWidget {
  const _OfflineBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(syncStatusProvider);
    if (status.isOnline) return const SizedBox.shrink();

    final l10n = AppLocalizations.of(context);
    // Cream on plum 800 is 10.43:1. The error variant has its own icon and red,
    // so it reads as "stuck retrying", not plain offline (SyncStatus.hasError).
    return Container(
      key: const Key('shell-offline-banner'),
      width: double.infinity,
      color: BrandTokens.plum800,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          Icon(
            status.hasError ? BrandIcons.error : BrandIcons.offline,
            size: 18,
            // Honey by name, not via `colorScheme.primary`: the banner ground
            // is plum 800, a ground honey reads on (#627).
            color: status.hasError ? BrandTokens.dangerDark : BrandTokens.honey,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              status.hasError
                  ? l10n.offlineBannerErrorMessage
                  : l10n.offlineBannerMessage(status.pendingCount),
              style: const TextStyle(color: BrandTokens.cream, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }
}

/// A [ConsumerWidget] (HIGH-4, matching [_OfflineBanner]'s own rationale)
/// that watches [syncNeedsFixCountProvider] itself and renders nothing while
/// the count is 0 — so it **auto-appears** the moment an offline write is
/// rejected and **auto-clears** the moment the last one is fixed or
/// dismissed, with no event stream involved (#379: replaces the one-shot
/// SnackBar in [AppShell._listenForSyncToasts] — see that method's doc for
/// the two bugs this fixes). Always mounted while visible, as part of the
/// shell body rather than a transient overlay, so its own Fix button's
/// [BuildContext] is never stale the way the toast's captured one went once
/// the user navigated away from the shell.
class _NeedsFixBanner extends ConsumerWidget {
  const _NeedsFixBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final needsFixCount = ref.watch(syncNeedsFixCountProvider).value ?? 0;
    if (needsFixCount == 0) return const SizedBox.shrink();

    final l10n = AppLocalizations.of(context);
    // Same plum/cream banner treatment as [_OfflineBanner] (#243's verified
    // contrast), with the error color reserved for the icon — this is a
    // "needs your attention" notice, not a connectivity status.
    return Container(
      key: const Key('shell-needs-fix-banner'),
      width: double.infinity,
      color: BrandTokens.plum800,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          const Icon(
            BrandIcons.rejected,
            size: 18,
            color: BrandTokens.dangerDark,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              l10n.syncRejectedNotice,
              style: const TextStyle(color: BrandTokens.cream, fontSize: 13),
            ),
          ),
          TextButton(
            key: const Key('shell-needs-fix-banner-fix'),
            onPressed: () => context.go('/sync-needs-fix'),
            style: TextButton.styleFrom(foregroundColor: BrandTokens.honey),
            child: Text(l10n.syncNeedsFixFixAction),
          ),
        ],
      ),
    );
  }
}

/// The shell's contextual "quick add" honey FAB (_fabConfigByTab) — a
/// [ConsumerWidget] (HIGH-4) so the list/map view toggle (which only this
/// widget needs, via [apiariesViewProvider]) doesn't force [AppShell.build]
/// to re-run and reconstruct the Scaffold/NavigationBar chrome too.
/// [activeTabRoute]/[canGoBack] come from the router, not a watched
/// provider, so passing them in as plain constructor params doesn't
/// reintroduce the same problem.
class _ShellFab extends ConsumerWidget {
  const _ShellFab({required this.activeTabRoute, required this.canGoBack});

  final String activeTabRoute;
  final bool canGoBack;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The apiaries tab's list/map toggle (#35, FR-AP-4) swaps sibling views
    // in place rather than pushing a route. Watched (not just read) so the
    // FAB actually shows/hides live as the user flips the toggle.
    final apiariesView = ref.watch(apiariesViewProvider);
    final onApiaryMap =
        activeTabRoute == 'apiaries' && apiariesView == ApiariesView.map;

    // The FAB only makes sense at a tab's root (e.g. "Add apiary" on the
    // apiaries list). Screens pushed deeper — the apiary detail screen (#32,
    // own FAB e.g. its edit action) and the create/edit form — are covered
    // by canGoBack; the map view (#34/#35, its own full-screen layout with
    // no room for a floating action) is covered by onApiaryMap above, since
    // it's a sibling view rather than a pushed route.
    final config = (canGoBack || onApiaryMap)
        ? null
        : _fabConfigByTab[activeTabRoute];
    if (config == null) return const SizedBox.shrink();

    final l10n = AppLocalizations.of(context);

    // One "Actions" control (#347, FR-UX-1/FR-UX-2): with a single action it
    // renders as a direct primary FAB; the Apiaries tab's two actions collapse
    // into an expandable speed dial instead of stacking. Each config action
    // maps to a [SpeedDialAction], closing over this build's [context] so both
    // navigating and sheet-opening actions share one shape.
    return ActionsSpeedDial(
      actions: [
        for (final action in config.actions)
          SpeedDialAction(
            key: action.key,
            label: action.label(l10n),
            icon: BrandIcons.create,
            onPressed: () => action.onPressed(context),
          ),
      ],
    );
  }
}
