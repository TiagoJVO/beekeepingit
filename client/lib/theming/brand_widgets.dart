import 'package:material_ui/material_ui.dart';

import '../core/widgets/large_text.dart';
import '../core/widgets/tap_target.dart';
import '../l10n/gen/app_localizations.dart';
import 'app_theme.dart';
import 'brand_dimens.dart';
import 'brand_theme.dart';

/// The shared building blocks that give every screen the prototype's look
/// (FR-UX-1, D-18, EPIC-11) — the [BrandMark] and [ProductLogo], an uppercase section [Eyebrow],
/// a Playfair [SectionHeader], the label-above-field [LabeledField], the plum
/// [HeroCard], the white [BrandRowCard], the sand [NotesCard], an [EmptyState],
/// a selectable [BrandChip], and the divided [MenuListCard]. Screens compose
/// these rather than re-deriving paddings/radii/colours inline, so the visual
/// language lives in one place and future screens inherit it by construction.

/// The brand's amber bee, a copy of `docs/brand/logos/bee.png`.
const String kBrandMarkAsset = 'assets/brand/bee.png';

/// The product logo for plum grounds, a copy of
/// `docs/brand/logos/beekeepingit-on-dark.png`.
const String kProductLogoAsset = 'assets/brand/beekeepingit-on-dark.png';

/// The shape of [kProductLogoAsset].
const double kProductLogoAspectRatio = 1320 / 246;

/// The bee alone, where it stands without a name (#686, #1079): the header.
class BrandMark extends StatelessWidget {
  const BrandMark({required this.size, super.key});

  /// Width and height in logical pixels.
  final double size;

  @override
  Widget build(BuildContext context) => Image.asset(
    kBrandMarkAsset,
    width: size,
    height: size,
    // Mipmapped: one big reduction leaves the bee's edges jagged.
    filterQuality: FilterQuality.medium,
    fit: BoxFit.contain,
    semanticLabel: AppLocalizations.of(context).appLogoLabel,
  );
}

/// "BeekeepingIT by Melargil", for a plum ground (#1079). As wide as its
/// parent allows.
class ProductLogo extends StatelessWidget {
  const ProductLogo({super.key});

  @override
  Widget build(BuildContext context) => AspectRatio(
    // Its space is taken before the picture is decoded.
    aspectRatio: kProductLogoAspectRatio,
    child: Image.asset(
      kProductLogoAsset,
      fit: BoxFit.contain,
      semanticLabel: AppLocalizations.of(context).brandLogoLabel,
    ),
  );
}

/// The title of a screen's header: smaller, rather than cut, where the whole
/// of it does not fit.
class ScreenTitle extends StatelessWidget {
  const ScreenTitle(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    // A long one stops short of the buttons.
    padding: const EdgeInsetsDirectional.only(end: 8),
    child: FittedBox(
      fit: BoxFit.scaleDown,
      alignment: AlignmentDirectional.centerStart,
      child: Text(text),
    ),
  );
}

/// A gold, letter-spaced, uppercase section eyebrow (e.g. "ORDERED BY
/// PROXIMITY", "STEP 1 OF 2").
class Eyebrow extends StatelessWidget {
  const Eyebrow(this.text, {this.color, super.key});

  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Text(
      text.toUpperCase(),
      style: TextStyle(
        fontFamily: AppTheme.bodyFontFamily,
        fontWeight: FontWeight.w600,
        fontSize: 12,
        letterSpacing: 1.6,
        color: color ?? context.brand.eyebrow,
      ),
    );
  }
}

/// A Playfair section header (the 19px serif titles between content blocks).
class SectionHeader extends StatelessWidget {
  const SectionHeader(this.text, {this.padding, super.key});

  final String text;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final child = Text(
      text,
      style: TextStyle(
        fontFamily: AppTheme.displayFontFamily,
        fontWeight: FontWeight.w600,
        fontSize: 19,
        color: Theme.of(context).colorScheme.onSurface,
      ),
    );
    // Announced as a HEADING (#771, FR-AX-1, D-18). This is the app's one
    // section-header mechanism, so this single line is what lets a
    // screen-reader user skim by jumping header to header instead of reading
    // a long screen top to bottom. `Semantics` merges the child `Text`'s
    // label into this node, so the flag and the words stay together — a
    // heading node with no label would announce as an empty heading followed
    // by a stray line of text.
    //
    // Deliberately NOT applied to [LabeledField]'s label: that also renders
    // bold above its content, but it names an input rather than titling a
    // section, and marking it would put every form field into the screen
    // reader's heading list.
    final heading = Semantics(header: true, child: child);
    return padding == null
        ? heading
        : Padding(padding: padding!, child: heading);
  }
}

/// A form field with its label sitting *above* it (the prototype's field
/// pattern) rather than a floating Material label.
///
/// This is the ONE field-label pattern the app uses (#629, FR-UX-1): every
/// form field wears its label above the box, so a column of fields keeps a
/// single baseline rhythm instead of stuttering between static headings and
/// labels that animate into a border.
///
/// Moving the label out of [InputDecoration] would otherwise cost the field
/// its accessible NAME — `labelText` puts the label on the input's own
/// semantics node, while a bare `Text` sibling is a separate node a screen
/// reader focused on the input never reads, and Playwright's
/// `getByLabel(...)` in `client/e2e` never finds. So by default
/// ([labelsChild]) the label is ALSO annotated onto the wrapped control and
/// excluded from the visible `Text`, which reproduces exactly the one
/// labelled node `labelText` produced (FR-AX-1). This is the same fix
/// `apiary_detail_screen.dart`'s counter editor already carries by hand for
/// the same reason (#393).
///
/// Pass `labelsChild: false` when [child] is a GROUP rather than a single
/// control — a search box plus select-all/clear buttons, a picker's field
/// plus its result list, a read-only value that supplies its own combined
/// label. Annotating a group would fold the label into whichever descendant
/// node happens to come first and nest the group's other controls under it.
class LabeledField extends StatelessWidget {
  const LabeledField({
    required this.label,
    required this.child,
    this.labelsChild = true,
    super.key,
  });

  final String label;
  final Widget child;

  /// Whether [label] also becomes the wrapped control's accessible name.
  final bool labelsChild;

  @override
  Widget build(BuildContext context) {
    final labelText = Padding(
      padding: const EdgeInsets.only(bottom: 6, left: 2),
      child: Text(
        label,
        style: TextStyle(
          fontFamily: AppTheme.bodyFontFamily,
          fontWeight: FontWeight.w600,
          fontSize: 13,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Excluded once the control itself announces the label: leaving both
        // in makes a screen reader read the name twice — once as loose text,
        // then again with the field.
        if (labelsChild) ExcludeSemantics(child: labelText) else labelText,
        if (labelsChild) Semantics(label: label, child: child) else child,
      ],
    );
  }
}

/// The plum hero card that heads detail/settings screens (radius 20, white
/// foreground). [padding] defaults to the hero padding.
class HeroCard extends StatelessWidget {
  const HeroCard({required this.child, this.padding, super.key});

  final Widget child;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: padding ?? const EdgeInsets.all(BrandDimens.padHero),
      decoration: BoxDecoration(
        color: context.brand.heroSurface,
        borderRadius: BrandDimens.borderHero,
      ),
      child: child,
    );
  }
}

/// No tint stands out enough from a dark card, so on the dark theme a tile or a
/// badge takes an edge (FR-AX-1).
BoxBorder? darkEdge(BuildContext context) {
  final scheme = Theme.of(context).colorScheme;
  return scheme.brightness == Brightness.dark
      ? Border.all(color: scheme.outline)
      : null;
}

/// The ground of a small count or status badge.
BoxDecoration badgeDecoration(BuildContext context, Color background) =>
    BoxDecoration(
      color: background,
      borderRadius: BorderRadius.circular(BrandDimens.radiusBadge),
      border: darkEdge(context),
    );

/// A rounded leading icon tile (the sand/tinted square behind a row's icon).
class LeadingIconTile extends StatelessWidget {
  const LeadingIconTile({
    required this.icon,
    required this.color,
    required this.tint,
    this.size = BrandDimens.sizeLeadingTile,
    super.key,
  });

  final IconData icon;
  final Color color;
  final Color tint;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: tint,
        borderRadius: BrandDimens.borderTile,
        border: darkEdge(context),
      ),
      child: Icon(icon, color: color, size: size * 0.54),
    );
  }
}

/// A white content card on the 1px hairline. Tappable when [onTap] is given
/// (with a matching ink ripple), otherwise a static container. Use for list
/// rows and grouped content.
///
/// **[semanticLabel] is the card's WHOLE announcement.** When it is set the
/// card speaks as one node and its [child]'s own semantics are excluded, so a
/// screen reader reads the row exactly once, in the order the label spells
/// out. Before #662 (FR-AX-1) the label merely *added* to the node the child's
/// `Text` widgets were already merging into, so every row on the apiaries,
/// journeys, todos and Home lists announced its title and subtitle three times
/// over. Two consequences for callers:
///
/// - anything the child shows that the label doesn't say — a badge, a status
///   pill — is silent unless it is spelled into [semanticLabel]
///   ([BrandRowCard.trailingSemanticLabel] is that seam for rows);
/// - a card whose child has its OWN focusable controls must not pass
///   [semanticLabel] at all, or assistive tech loses them. Every such use
///   today (detail-screen panels, `MenuListCard` rows) already leaves it null
///   and announces its children directly.
class BrandCard extends StatelessWidget {
  const BrandCard({
    required this.child,
    this.onTap,
    this.padding = const EdgeInsets.all(BrandDimens.padCard),
    this.radius = BrandDimens.borderCard,
    this.semanticLabel,
    super.key,
  });

  final Widget child;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry padding;
  final BorderRadius radius;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final brand = context.brand;
    // The exclusion wraps [child] ALONE, not the whole decorated card: the
    // [InkWell] below it must keep contributing its tap action and its
    // focusable/focused flags to the annotated node (a card excluded whole
    // announces as a button that nothing can focus or activate). What has to
    // stop merging is only the caller's content — the `Text`s [semanticLabel]
    // already spells out (#662).
    final content = semanticLabel == null
        ? child
        : ExcludeSemantics(child: child);
    final decorated = DecoratedBox(
      decoration: BoxDecoration(
        color: brand.cardColor,
        borderRadius: radius,
        border: Border.all(color: brand.cardBorder),
      ),
      child: onTap == null
          ? Padding(padding: padding, child: content)
          : Material(
              type: MaterialType.transparency,
              child: InkWell(
                borderRadius: radius,
                onTap: onTap,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: kMinTapTarget),
                  child: Padding(padding: padding, child: content),
                ),
              ),
            ),
    );
    if (semanticLabel == null) return decorated;
    return Semantics(
      button: onTap != null,
      label: semanticLabel,
      child: decorated,
    );
  }
}

/// A standard tappable list row: leading tile · title + subtitle · optional
/// trailing widget, then a disclosure chevron. Mirrors the prototype's apiary
/// / activity / menu rows.
class BrandRowCard extends StatelessWidget {
  const BrandRowCard({
    required this.title,
    this.subtitle,
    this.leading,
    this.trailing,
    this.trailingSemanticLabel,
    this.onTap,
    this.showChevron = true,
    this.wrapTitle = false,
    this.footer,
    super.key,
  });

  final String title;
  final String? subtitle;

  /// Whether a long [title] takes as many lines as it needs instead of being
  /// cut after the second.
  final bool wrapTitle;

  /// Below the subtitle: what would squeeze the words as [trailing]. Like
  /// [trailing], it is spoken only through [trailingSemanticLabel].
  final Widget? footer;
  final Widget? leading;
  final Widget? trailing;

  /// What [trailing] contributes to the row's announcement, when it carries
  /// information [title]/[subtitle] don't already say — a "5 days overdue"
  /// badge, an open/closed status pill.
  ///
  /// [BrandCard] speaks a row as one composed label and excludes its
  /// children's own semantics (#662, FR-AX-1), so a badge that matters has to
  /// be spelled out here. Leave it null for a badge that merely restates the
  /// subtitle in shorter words — announcing it too would say the same
  /// sentence twice, which is the defect this seam exists to avoid, not to
  /// reintroduce.
  final String? trailingSemanticLabel;

  final VoidCallback? onTap;
  final bool showChevron;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final brand = context.brand;
    // At large text the words take the lines they need, and what stands beside
    // them goes below: a badge there left "R…" of a title.
    final large = isLargeText(context);
    final wrap = wrapTitle || large;
    return BrandCard(
      onTap: onTap,
      // Blank parts are dropped, not joined: a caller computing the trailing
      // label from a collection that came back empty would otherwise have the
      // row announce a dangling "Title. Subtitle. ".
      semanticLabel: [
        title,
        ?subtitle,
        ?trailingSemanticLabel,
      ].where((part) => part.isNotEmpty).join('. '),
      child: Row(
        children: [
          if (leading != null) ...[leading!, const SizedBox(width: 14)],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  maxLines: wrap ? null : 2,
                  overflow: wrap ? null : TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: AppTheme.bodyFontFamily,
                    fontWeight: FontWeight.w700,
                    fontSize: 17,
                    color: scheme.onSurface,
                  ),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 3),
                  Text(
                    subtitle!,
                    maxLines: large ? null : 2,
                    overflow: large ? null : TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: AppTheme.bodyFontFamily,
                      fontSize: 14,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
                if (large && trailing != null) ...[
                  const SizedBox(height: 8),
                  trailing!,
                ],
                if (footer != null) ...[const SizedBox(height: 8), footer!],
              ],
            ),
          ),
          if (!large && trailing != null) ...[
            const SizedBox(width: 10),
            trailing!,
          ],
          if (showChevron && onTap != null)
            Padding(
              padding: const EdgeInsets.only(left: 6),
              child: Icon(Icons.chevron_right, color: brand.trailingIcon),
            ),
        ],
      ),
    );
  }
}

/// The head of a card about one record: its name, whole, and a badge, which
/// goes below the name at large text.
class BrandNameRow extends StatelessWidget {
  const BrandNameRow({
    required this.icon,
    required this.visual,
    required this.name,
    required this.badge,
    super.key,
  });

  final IconData icon;
  final ActivityTypeVisual visual;
  final String name;
  final Widget badge;

  @override
  Widget build(BuildContext context) {
    final large = isLargeText(context);
    return Row(
      children: [
        LeadingIconTile(
          icon: icon,
          color: visual.color,
          tint: visual.tint,
          size: BrandDimens.sizeLeadingTileSmall,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                name,
                style: TextStyle(
                  fontFamily: AppTheme.bodyFontFamily,
                  fontWeight: FontWeight.w700,
                  fontSize: 16,
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
              if (large) ...[const SizedBox(height: 8), badge],
            ],
          ),
        ),
        if (!large) ...[const SizedBox(width: 8), badge],
      ],
    );
  }
}

/// The sand "sticky note" callout used for apiary/org notes and offline
/// hints.
class NotesCard extends StatelessWidget {
  const NotesCard({
    required this.text,
    this.icon = Icons.sticky_note_2_outlined,
    super.key,
  });

  final String text;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final brand = context.brand;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: brand.notesBg,
        border: Border.all(color: brand.notesBorder),
        borderRadius: BrandDimens.borderCard,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: brand.notesIcon),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontFamily: AppTheme.bodyFontFamily,
                fontSize: 14,
                height: 1.5,
                color: brand.notesText,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// What an empty list shows: an icon of the thing, a sentence and, where no
/// button is near, an [action] (FR-UX-1). [compact] is for inside a card or a
/// sheet.
class EmptyState extends StatelessWidget {
  const EmptyState({
    required this.message,
    required this.icon,
    this.action,
    this.compact = false,
    super.key,
  });

  final String message;
  final IconData icon;
  final Widget? action;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final content = Padding(
      padding: EdgeInsets.symmetric(
        horizontal: 20,
        vertical: compact ? 16 : 40,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: compact ? 32 : 40, color: scheme.onSurfaceVariant),
          const SizedBox(height: 12),
          Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontFamily: AppTheme.bodyFontFamily,
              fontSize: 15,
              color: scheme.onSurfaceVariant,
            ),
          ),
          if (action != null) ...[const SizedBox(height: 16), action!],
        ],
      ),
    );
    if (compact) return Center(heightFactor: 1, child: content);

    // Centred when it fits, scrollable when it does not (#797, FR-AX-1).
    //
    // A plain `Center > Padding > Column` overflowed by 181px at the 200%
    // text scale D-18 commits to: the message wraps to many more lines, the
    // 80px of vertical padding stays, and a bounded parent — an `Expanded`,
    // a `SliverFillRemaining` — has no more room to give. A `RenderFlex`
    // overflow is a hard error in tests, so this also made the shell
    // untestable at 200%, because its `IndexedStack` builds every tab and any
    // empty one threw during layout.
    //
    // The constraint check matters: this widget is also dropped straight into
    // unbounded `Column`s, where a `SingleChildScrollView` would itself throw
    // for want of a bounded height. Bounded, it scrolls and stays centred via
    // the `minHeight`; unbounded, it behaves exactly as before.
    return LayoutBuilder(
      builder: (context, constraints) {
        if (!constraints.hasBoundedHeight) return Center(child: content);
        return SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: Center(child: content),
          ),
        );
      },
    );
  }
}

/// A selectable pill chip (type/period/sort filters). Selected fills with
/// [accent]; unselected is an outlined pill. [accent] defaults to the plum
/// secondary so plain filters read as brand-selected.
class BrandChip extends StatelessWidget {
  const BrandChip({
    required this.label,
    required this.selected,
    required this.onTap,
    this.accent,
    this.height = BrandDimens.heightChip,
    super.key,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Color? accent;
  final double height;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final accentColor = accent ?? scheme.secondary;
    // The default accent has its own on-colour; a caller's is judged by
    // how dark it is.
    final onAccent = accent == null
        ? scheme.onSecondary
        : ThemeData.estimateBrightnessForColor(accentColor) == Brightness.dark
        ? Colors.white
        : scheme.onSurface;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: Material(
        color: selected ? accentColor : context.brand.cardColor,
        shape: StadiumBorder(
          side: BorderSide(
            color: selected ? accentColor : scheme.outline,
            width: 1.5,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: height, minWidth: height),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Center(
                widthFactor: 1,
                child: Text(
                  label,
                  style: TextStyle(
                    fontFamily: AppTheme.bodyFontFamily,
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                    color: selected ? onAccent : scheme.onSurface,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A grouped settings/menu card: a rounded card wrapping [rows] separated by
/// hairline dividers (the prototype's Account / Settings lists).
class MenuListCard extends StatelessWidget {
  const MenuListCard({required this.rows, super.key});

  final List<Widget> rows;

  @override
  Widget build(BuildContext context) {
    final brand = context.brand;
    final children = <Widget>[];
    for (var i = 0; i < rows.length; i++) {
      children.add(rows[i]);
      if (i != rows.length - 1) {
        children.add(Divider(height: 1, thickness: 1, color: brand.cardBorder));
      }
    }
    return Container(
      decoration: BoxDecoration(
        color: brand.cardColor,
        border: Border.all(color: brand.cardBorder),
        borderRadius: BrandDimens.borderCardLarge,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(children: children),
    );
  }
}

/// A single row inside a [MenuListCard]: leading icon · label · optional
/// trailing (defaults to a disclosure chevron when [onTap] is set).
class MenuRow extends StatelessWidget {
  const MenuRow({
    required this.label,
    this.icon,
    this.trailing,
    this.onTap,
    this.showChevron = true,
    super.key,
  });

  final String label;
  final IconData? icon;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool showChevron;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final brand = context.brand;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: kMinTapTarget),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
            child: Row(
              children: [
                if (icon != null) ...[
                  Icon(icon, color: scheme.secondary),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontFamily: AppTheme.bodyFontFamily,
                      fontWeight: FontWeight.w600,
                      fontSize: 16,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
                ?trailing,
                if (trailing == null && showChevron && onTap != null)
                  Icon(Icons.chevron_right, color: brand.trailingIcon),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
