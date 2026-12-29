# App icon generator

**Issue:** [#682](https://github.com/TiagoJVO/beekeepingit/issues/682) (this tool) ·
[#233](https://github.com/TiagoJVO/beekeepingit/issues/233) /
[#681](https://github.com/TiagoJVO/beekeepingit/issues/681) (the shipped set) ·
**Requirements:** FR-PL-1 · **Decisions:**
[D-10](../../../requirements/decisions.md) (PWA-first)

Regenerates the branded PWA icon set, and a PNG of every logo, from the SVG files in
[`docs/brand/logos/`](../../../docs/brand/logos/), so a future size
change (a new maskable size, an iOS splash set, a store listing asset) is a re-run rather
than a redraw. Before this, the PNGs in `client/web/` were the only artefact — the master
and the script that rasterised them lived outside the repo.

## Run it

```sh
cd client/tool/icons
npm ci
npm run generate     # rewrite the icons, the favicon and docs/brand/logos/*.png
npm run check        # regenerate in memory; fail if the committed PNGs differ
```

Or from the repo root, without changing directory:

```sh
task web:icons         # generate
task web:icons-check   # verify
```

## What it produces

| File                              | Size    | Bee fills | Why                                                               |
| --------------------------------- | ------- | --------- | ----------------------------------------------------------------- |
| `web/icons/Icon-192.png`          | 192²    | 86%       | `purpose: any` — drawn as-is, so it can fill the tile             |
| `web/icons/Icon-512.png`          | 512²    | 86%       | as above; also the splash-screen source                           |
| `web/icons/Icon-maskable-192.png` | 192²    | 62%       | `purpose: maskable` — must survive Android's circle/squircle crop |
| `web/icons/Icon-maskable-512.png` | 512²    | 62%       | as above                                                          |
| `web/favicon.png`                 | 32²     | 92%       | browser tab — tiny, so it needs every pixel it can get            |
| `web/brand/email-logo.png`        | 512×121 | —         | the emails' logo, the one for light grounds on its own cream      |

It also writes one transparent PNG beside each logo SVG in `docs/brand/logos/`, for places that
cannot show an SVG, such as email. A file whose pixels did not change is left untouched.

All five icons are a **white bee on the brand amber `#FCAE1A`**, which is also the manifest's
`background_color` — so the icon and the splash screen agree rather than the icon being the odd
one out. The browser and status bar are plum, like the header
([#1088](https://github.com/TiagoJVO/beekeepingit/issues/1088)).

That amber is `BrandTokens.honey` (`client/lib/theming/brand_tokens.dart`), the colour of every
primary action in the app. The icons used a second, slightly different amber until the product
owner chose one (2026-12-26, [#692](https://github.com/TiagoJVO/beekeepingit/issues/692)): honey
won because it only meant regenerating this set, while changing honey meant re-checking the
contrast pairs pinned against it. `client/test/brand_mark_asset_test.dart` fails if the manifest's
`background_color` or this generator drifts from it.

**One copy is made by hand elsewhere**: the sign-in server's tab icon,
`infra/helm/beekeepingit/charts/authentik/files/beekeepingit-mark.png`, a copy of
`web/icons/Icon-192.png` (a chart cannot read files outside itself). After regenerating, re-copy
it; `task repo:authentik-brand-posture` fails if the two differ.

## The master

[`melargil-black.svg`](../../../docs/brand/logos/melargil-black.svg) is the **Melargil brand master**: the
wordmark with the amber bee above it. It is the exact vector drawing of the PDF the project owner supplied
(#682), converted once so the repository holds only SVG and PNG. The icons drawn from it look the same as the ones
drawn from the PDF: at most one step in one colour channel, on two values of the whole set.

> It is **brand artwork**, not a generic asset: it carries the Melargil identity and only
> the owners of the trademark may use it (see the
> [brand guide](../../../docs/brand/README.md#trademark)). Treat a change to it as a brand
> change, not a code change.

## How the bee is extracted

The master is the whole logo, but the app icon is the bee alone:

1. **Draw only the paths filled with `#FCAE1A`**, at `scale: 24`, on a transparent 5323 × 2409 px
   canvas. The bee is the only artwork with that fill. The size is far above any output size.
2. **Find its box** (845 × 723) and **pad it by 2%** of the longest side (879 × 757).
3. **Recolour to flat white**, alpha preserved, and centre on an amber tile. The bee is halved
   repeatedly towards the output size before the last draw: one big reduction leaves jagged edges.

## Pinned, and reproducible

The committed PNGs are the output of this script at these constants with **`@napi-rs/canvas` 1.0.8**, the
Skia canvas that draws them, pinned to an exact version with a lockfile. `npm run check` compares pixels,
not bytes, because the PNG encoder differs slightly between systems, and allows a difference of 2 in 255 per
channel for rounding. The `app icons` workflow runs it when
the artwork or the generator changes ([#687](https://github.com/TiagoJVO/beekeepingit/issues/687)).

Treat every constant in the script as load-bearing: change one and the icon set changes, so
`npm run generate` and the resulting PNGs belong in the same commit.

## Why it lives here

`client/tool/` is where client build-time tooling lives (`build_app_shell_cache.dart`), and
this is client tooling that writes into `client/web/`. It is Node rather than Dart because drawing the
artwork needs a Skia canvas with a lockfile, not an unpinned program on each machine.

This package is deliberately **excluded** from `task web:lint` / `test` / `build`'s package
discovery (like `client/e2e/`): it pulls a large platform-specific native binary and is
design-time tooling, not part of the build.
