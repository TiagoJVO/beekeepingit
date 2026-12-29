# Melargil — Flutter design system (as-built)

> **Status: as-built.** This documents how the prototype's look-and-feel
> (`prototype.md`, the directional guideline) is implemented in the Flutter
> client. When building or restyling a screen, compose the tokens and widgets
> below instead of re-deriving paddings/radii/colours inline — that is what
> keeps existing and future screens visually consistent. `prototype.md` remains
> the directional source of truth for _look_; this is the _mechanism_.

## Where the system lives (`client/lib/theming/`)

| File                 | What                                                                                                                                                                             |
| -------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `brand_tokens.dart`  | Every brand **colour** hex (single source of truth). Includes the activity-type palette, notes-card and trailing-chevron tints.                                                  |
| `brand_dimens.dart`  | Every brand **radius / control height / spacing** value.                                                                                                                         |
| `brand_theme.dart`   | `BrandTheme` `ThemeExtension` — look-and-feel roles Material's `ColorScheme` lacks (hero surface, eyebrow, notes, per-type accents). Read via `context.brand`. Brightness-aware. |
| `app_theme.dart`     | Builds `ThemeData` from the above: colour scheme **plus** component themes (cards, inputs, buttons, chips, nav, FAB) so default widgets already look right.                      |
| `brand_widgets.dart` | The shared building blocks screens compose (see below).                                                                                                                          |
| `brand_icons.dart`   | One icon for each meaning (`docs/brand/icons.md`). A screen names the meaning, never the glyph.                                                                                  |

Field-action buttons live in `core/widgets/field_action_button.dart`
(`PrimaryActionButton` = honey 56px; `SecondaryActionButton` = outlined plum 56px,
`destructive:` for delete/logout). Tap-target floor: `core/widgets/tap_target.dart`.
Inline field errors: `core/widgets/field_error.dart`. Every form is an `AnnouncedForm` whose
fields keep the SDK's own error text (no `errorBuilder:`), so the message stays on the field and
is spoken once. A server-supplied 422 message travels as `forceErrorText:` (never
`errorText:`/`InputDecoration.error:`, which leave the field reading as valid), and the screen
must clear it when the user edits the field, or its submit button stays blocked. An error outside
a field's decoration (the apiary location group) is carried by a `FormField`, so the form speaks
it in the same message.

A failed load is a `LoadErrorView` (`core/widgets/load_error_view.dart`): plain words and "Try
again", `compact:` inside a card or sheet. Never put an exception or the server's `detail` on
screen.

## The scale (from the prototype)

- **Radii:** field `14`, button/card `16`, large card `18` (dialogs, pickers and the top of a
  sheet too), hero `20`, tile `12`, badge `8`, chips = pills. (`BrandDimens.radius*` / `border*`.) The brand
  mark's `28` sits outside that range on purpose — it is an app-icon tile, not a
  card.
- **Heights:** buttons `56` (`D-18`), input `58`, search `52`,
  chip `44` (small `40`). Never below the 44px gloves-friendly floor.
- **Header:** it keeps its colour while the page scrolls under it, and gives that colour to
  the installed app's status bar (`appBarTheme.systemOverlayStyle`).
- **Content width:** a screen's content is capped rather than left to stretch
  across a wide desktop viewport (`#650`) — `BrandDimens.maxWidthContent`
  (`480`, the single-column form/card cap ~18 call sites already hand-rolled)
  and `BrandDimens.maxWidthList` (`720`, list screens). `720`, not `480`, is
  load-bearing: `activity_list_widgets.dart` flips an activity row into its
  compact three-line phone layout below a **row-own** width of `600`
  (`_kCompactRowBelowWidth`, `#632`) — a `480` column would leave a row
  narrower than that and silently undo `#632`'s fix on desktop. `720` minus
  gutters on each side clears `600` with room to spare. Apply either via
  `core/widgets/content_column.dart`'s `ContentColumn` (`Align.topCenter` +
  `ConstrainedBox` — never `Center`, which would reintroduce the vertical
  centring `#630`/`#769` removed). There is deliberately no `LayoutBuilder` or
  breakpoint: below the cap the constraint is a no-op because the child
  already receives the full available width, so **the constraint is its own
  breakpoint** — do not "improve" it into a conditional.
- **Gutters:** list/content screens `16`, form screens `20`; scrollables pad
  `136` at the bottom (`BrandDimens.scrollBottomInset`) to clear the FAB **and
  the confirmation toast** — a toast covering the card it just confirmed a save
  to is `#631`. That inset is for screens a FAB actually floats over — a tab
  root, or a pushed screen with its own FAB (e.g.
  `activity_detail_screen.dart`). A pushed screen with a pinned action bar
  instead — a full-screen **form** (`#341`/`#357`) or a read-focused detail
  screen like `todo_detail_screen.dart` (`#633`) — has no FAB at all (the
  shell hides its own on any pushed route), and the bar sits outside the
  scroll view — so it pads a plain `8` at the bottom and lets the bar do the
  clearing. Where the inset does apply, use the constant: four
  detail screens carrying their own smaller `96` is how `#631` got in. Inside
  the shell the constant and `scrollBottomInsetOf(context)` are equal, so the
  screens already passing the bare constant are correct and need no churn;
  off the shell they are not — see **The bottom band, off the shell**.
- **The bottom band, off the shell:** a scrollable reserves that band for the
  toast as much as for the FAB, so a screen with **neither** still reserves it
  — the members list, the stock-declaration log, the needs-fix list and the
  full history timeline all did not, which is `#773`. Take it from
  `BrandDimens.scrollBottomInsetOf(context)`, never the bare constant: outside
  the shell there is no bottom navigation for `Scaffold` to strip the window's
  bottom padding against, so a fixed `SnackBar` carries the home-indicator
  inset **inside its own bar** and covers that much more of the body (measured
  142 rather than 108 at 200% text on a 375×812 phone). Read off the
  `MediaQuery` the `Scaffold` hands the body, that inset is `0` inside the
  shell and the real value outside it, so the one call is right on both sides.
  A screen that genuinely needs nothing says so in a comment where the padding
  would have gone — a silent flat gutter reads as an oversight, because that
  is what `#773` was.

  `#789` finished that sweep across the remaining scrollables (account,
  profile, the three organization screens, the shared activity list and the
  new-activity apiary step). **One screen genuinely needs nothing and says so:**
  `login_screen.dart`. It raises no toast — a failed sign-in renders inline —
  and it is the one place `scrollBottomInsetOf` would be actively wrong, since
  a `SafeArea` sits between the read and the scroll view and has already
  consumed the window's bottom inset. Never read the helper from **above** a
  `SafeArea` or a `MediaQuery.removePadding`: below one it correctly
  contributes `0`, above one the padding counts the home indicator twice.

- **Floating buttons over a scroll view** (`#777`): pad _outside_ the scroll
  view by `BrandDimens.fabBand` (88) and reduce the view's own bottom inset to
  `scrollBottomInset - fabBand`. An inset alone only clears the button at the
  end of the scroll; anywhere else, content sits under it. Take the band from
  `BrandDimens.fabBandOf(context)`: it is 0 on a window under 500px tall (a
  phone in landscape), where it would leave almost nothing to scroll.

- **Toasts:** every confirmation goes through
  `showAppToast(messenger, message)` (`core/widgets/app_toast.dart`) — the one
  entry point, and the reason it exists is that
  `ScaffoldMessenger.showSnackBar` **queues**. A bar stays up four seconds, so
  a second action inside that window used to park its message behind the
  first: the toast read one action _behind_ (revoking an invitation showed
  "Invitation sent."), and because `MaterialApp` installs a single root
  messenger spanning every route, the parked message later surfaced over an
  unrelated screen (`#640`). `showAppToast` calls `clearSnackBars()` first, so
  a toast **replaces** rather than queues and nothing is left to resurface.
  It has to be `clearSnackBars`, not `hideCurrentSnackBar` — hiding the
  current bar _promotes_ the next queued one. A toast raised just before a
  navigation still travels with it, which is required: the save-then-go-back
  flow confirms and then pops, and the destination is where the message is
  read. The one kind of message that does queue is a **notice**:
  `shell/app_shell.dart`'s engine-notification batch (`D-24`) uses
  `showAppNotice(...)`, because a batch carries several distinct messages that
  each have to be readable. A notice stays owed until its time on screen runs
  out or the user dismisses it: a confirmation or a sync conflict still appears
  at once, and the notices still owed queue again behind it (`#821`). Sign-out
  discards them all
  (`discardAppToasts`, `app.dart`), since a notice names one user's records.
  A session that ends without a sign-out discards them too, and forgets only
  that the unseen ones were delivered, so those are raised again (`D-24`).

  On a **pushed screen** the shell gives up the toast's height at the bottom
  while the toast is showing, so it does not cover pinned or floating buttons
  (`#782`). A screen does nothing for this, and must not: the toast is drawn by
  the shell's `Scaffold`, never by the screen's own. The app measures the bar
  it draws (`appToastHeight`), takes at most half of a very short body, and
  ignores taps while the content moves, so a second tap cannot land on a button
  that has just slid under the finger. Tab roots do not move.

  Nothing positions a toast — the call site hands the bar to
  `ScaffoldMessenger` and the enclosing `Scaffold` places it, at the top of
  its bottom chrome. The bar itself is `appToast(message)`, which caps the
  message at `kToastMaxLines` and, only when that truncates, offers a
  **Details** affordance opening the full text in a scrollable dialog
  (`#790`). Unbounded,
  `syncSupersededNotice` measured 268px at 200% text — a third of a 375x812
  window, and past anything `scrollBottomInset` can reserve. Do **not** "fix"
  that by clamping the toast's own text scale: that withdraws the large text
  from the reader who asked for it, which is the opposite of `FR-AX-1`.

  **The bound is not optional for any message, and least of all for one that
  interpolates an exception or a server-supplied string** (`#813`). The length
  of `l10n.apiarySaveError('$e')` is not the app's to know: RFC 9457 `detail`
  is free-text server prose with no bound (`ApiException.detail`'s own doc
  comment says so) and `ApiNetworkException.toString()` carries a raw
  `SocketException`. Driven through the account screen's save with a realistic
  server validation sentence, that toast measured **708px** at 200% text before
  the migration. "It looks short in English" is not a measurement — reading the
  ARB template tells you nothing about what lands in `{error}`.

  Fixed copy is not exempt either, and since `#640` there is no plain-`SnackBar`
  path left to be exempt on: every call site routes through `showAppToast`, so
  the cap reaches all of them. Nothing _enforces_ that — there is no lint or
  `check-*.sh` gate, and `app_shell.dart` is a legitimate exception — so a 57th
  call site reaching for `messenger.showSnackBar` directly is a review catch,
  not a build failure. The cap was already needed on fixed copy: all 17 such
  strings were measured in EN and PT at 200% text on 375x812, and while 16
  render at 108px, the profile screen's generic save error rendered 188px (EN) / 148px (PT), over
  the 136px band.
  `appToast` deliberately takes no `BuildContext` — a save awaits its API
  first, so the call site captures its messenger before the gap and must not
  reach across it. The shell puts a `BrandDimens.gapToastNav` gutter inside
  its `bottomNavigationBar` slot so that anchor lands clear of the navigation
  bar instead of on its top edge (`#631`). Do **not** reach for
  `SnackBarBehavior.floating` to get the same gap: with a FAB on screen Flutter
  anchors a floating bar above the _FAB_, which is 194px up into the content.

  That gutter is **permanent, not toast-only** — it has to be, because the
  `Scaffold` computes its bottom-chrome height once, not per toast. It costs
  14px of body height on every tab. On a screen whose content sits on the
  scaffold background the band is the same colour as the content above it and
  is invisible; on a **full-bleed** screen it is not. `apiary_map_screen.dart`
  fills the tab body with a `Stack`, so the map ends 14px above the plum
  navigation bar with a cream strip between them, permanently. That is an
  accepted trade (`#631`): the toast is the app's only "your save worked"
  signal, and separating it from the navigation bar was judged worth a thin
  band on one tab. Weigh it before adding another full-bleed tab — and do not
  "fix" it by painting the gutter the navigation bar's colour, which restores
  exactly the two-dark-bars-read-as-one-block symptom `#631` set out to remove.

  At expanded window widths (`>= BrandDimens.breakpointExpanded`, `840`,
  `#650`) the shell swaps its `bottomNavigationBar` for a side
  `NavigationRail` and sets the slot to `null` — there is no bottom chrome
  left for the `Scaffold` to strip padding against, and so no `gapToastNav`
  gutter either. A fixed toast there anchors straight at the window bottom,
  spanning the rail's own width rather than starting clear of it. This is an
  **accepted trade**, the same shape as the full-bleed-tab trade two
  paragraphs up: fixing it would mean a per-viewport toast inset, which is
  exactly the kind of screen-by-screen positioning this section's first
  sentence says nothing should need. Do not re-derive this from scratch —
  `client/test/shell/toast_placement_test.dart`'s desktop case only asserts
  the toast still renders fully inside the viewport, not that it clears the
  rail.

## Widgets (`brand_widgets.dart`) — compose these

- **`BrandMark(size:)`** — the brand's amber bee, bare, from
  `client/assets/brand/bee.png`: the header of the tab roots, where the back
  arrow takes its place on a pushed screen (`#1079`). Screen-reader label
  `appLogoLabel`.
- **`ProductLogo()`** — "BeekeepingIT by Melargil" for a plum ground, from
  `client/assets/brand/beekeepingit-on-dark.png`: sign-in and leaving screens.
  It keeps the picture's shape before it is decoded. The start-up screen
  (`web/index.html`) and `CrashScreen` (`lib/core/widgets/crash_screen.dart`)
  show the same file. **Never redraw or retype either**:
  `client/test/brand_mark_asset_test.dart` fails if a copy differs from
  `docs/brand/logos/`.
- **`Eyebrow(text)`** — gold, uppercase, letter-spaced section/step label.
- **`SectionHeader(text)`** — Playfair 19 serif header between content blocks.
- **`LabeledField(label:, child:)`** — label _above_ the field (the prototype
  pattern), not a floating Material label. Wrap `TextFormField`/`DropdownButton`.
  It also hands the label to the wrapped control as that control's **accessible
  name** — the name `InputDecoration.labelText` used to put on the input's own
  semantics node, and what `client/e2e`'s `getByLabel(...)` reads — and excludes
  the visible `Text` from semantics so it is announced once, not twice. Pass
  `labelsChild: false` when the child is a **group** rather than one control (a
  picker's search box plus its result list, a block with its own buttons, a
  read-only value supplying its own combined label); annotating a group folds
  the label into whichever descendant node comes first.
- **`HeroCard(child:)`** — the plum detail/settings header (radius 20, white
  foreground via `context.brand.onHeroSurface`).
- **`BrandCard(child:, onTap:)`** — white card on the 1px hairline; tappable
  ripple when `onTap` is set. Passing `semanticLabel` makes the card announce
  as **one node** — its child's own semantics are excluded, so the label is
  the whole announcement (`#662`). Don't pass it on a card whose child has its
  own focusable controls.
- **`BrandRowCard(title:, subtitle:, leading:, trailing:, onTap:, wrapTitle:, footer:)`** — the
  standard list row (leading tile · title/subtitle · trailing · chevron). Where the badges
  would squeeze the words on a phone (journeys), they go in `footer:` and `wrapTitle:` lets
  the name take its lines.
  A `trailing` badge that carries meaning of its own (overdue, open/closed,
  progress) must spell that meaning into `trailingSemanticLabel`, or it is
  silent to a screen reader; leave it null when the badge only restates the
  subtitle, so the row doesn't say the same sentence twice.
- **`LeadingIconTile(icon:, color:, tint:)`** — the rounded tinted icon square.
- **`NotesCard(text:)`** — the sand "sticky note" callout.
- **`EmptyState(message:, icon:, action:, compact:)`** — centered empty/no-results message.
- **`BrandChip(label:, selected:, onTap:, accent:)`** — selectable pill filter.
- **`MenuListCard(rows: [MenuRow(...)])`** — grouped settings/menu card with
  hairline-divided rows.

## Rules

- **One honey primary action per screen** — `PrimaryActionButton` or the FAB.
  Those two pin the honey fill themselves; a bare `FilledButton` inherits the
  brand shape/height but takes the scheme's accent, not honey. Secondary =
  outlined plum (`SecondaryActionButton`); destructive =
  `SecondaryActionButton(destructive: true)`.
- **Honey is a fill, never a foreground on a light ground** — honey text or
  icons on cream measure 1.69:1. So `colorScheme.primary` is **plum** in light
  mode (the accent Material draws as a foreground: outlined/text-button
  labels, chevrons, selection tints) and honey only appears as a background
  paired with `BrandTokens.onHoney`, or as a highlight on a plum ground / map
  imagery. In dark mode plum is the ground, so `primary` is honey there
  (8.70:1 on plum 950) and the secondary button's label is cream (`#627`).
- **One selection colour, `colorScheme.secondary`, never honey** — a selected chip,
  view-toggle segment or `SegmentedButton`, a picked date and a switched-on `Switch`: plum 700
  with white on light, `trailingMuted` with plum 950 on it on dark. Honey marks the one action to
  take, so it can't also mark every "this one is selected". The exceptions:
  - the bottom bar and the side rail, the same navigation on the same plum ground, whose selected
    tab is honey;
  - a selected map pin, which stays plum 600 so that it differs from a honey one;
  - the bare radio or checkbox icon of a picker row, which takes `colorScheme.tertiary`. It has no
    ground to fill, and plum beside the grey of the other rows reads as disabled (`#381`).
- **Two button styles** — `PrimaryActionButton` (or the FAB) and `SecondaryActionButton`
  (`fullWidth: false` inside a row or a dialog). No bare or tonal `FilledButton`. A `TextButton`
  is for a dialog's actions, a link inside a sentence or banner, and a small action that belongs to
  the content beside it ("View all", "Select all"), never for the action of a screen.
- **An empty list** is an `EmptyState`: an icon of the thing (the search icon for "no results"),
  a sentence and, only where no button is near, an action. `compact:` inside a card or sheet.
- **A badge** takes `badgeDecoration(context, ground)`, which gives it an edge on the dark
  theme, where no plum ground stands out from a card.
- **One field-label pattern, app-wide** — every form field wears its label
  above the box via `LabeledField`; `InputDecoration.labelText` is not used on
  a form (`#629`). List screens' compact filter/sort bars and their
  hint-only search boxes are not form fields and keep their own treatment.
  A label above a field also means a submit button cannot share the field's
  row: aligned to the row's top it rides up level with the label, and any
  fixed nudge back down breaks at a larger OS text scale — put it underneath.
- **Content starts at the top, not the middle** — a screen whose body is a
  scrollable column wraps it in `Align(alignment: Alignment.topCenter, ...)`
  around the usual `ConstrainedBox(maxWidth: 480)`, never a plain `Center`
  (`#630`, `#769`). `Center` splits the leftover height into equal bands, so a
  screen shorter than its viewport starts mid-page with dead space under the
  header. Two deliberate exceptions: a `loading`/`error` branch keeps its own
  `Center` — a lone spinner or message does belong in the middle, which is why
  the `.when` sits outside the alignment wrapper rather than around it — and a
  short informational holding page with nothing to scroll
  (`organization_waiting_screen.dart`) stays centred on purpose. A body that is
  a `Column(mainAxisSize.max)` around an `Expanded` — the pinned-action form
  screens — already fills the height, so its wrapper is inert either way.
- **Never hardcode a hex or a radius in a screen.** Pull colour from
  `Theme.of(context).colorScheme` / `context.brand` / `BrandTokens`, and
  radii/heights from `BrandDimens`.
- **Strings stay in l10n** (`AppLocalizations`) — EN/PT. Restyling is visual;
  it never inlines copy.
- **Preserve accessibility:** keep the 44px tap-target floor, AA contrast (the
  `test/theming/app_theme_contrast_test.dart` gate), and existing widget `Key`s
  that tests and semantics rely on.
