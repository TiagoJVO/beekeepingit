---
paths:
  [
    "client/lib/**",
    "client/web/**",
    "client/assets/**",
    "client/tool/icons/**",
    "admin/src/**",
    "admin/index.html",
    "infra/helm/beekeepingit/charts/authentik/files/**",
    "services/**/*email*",
    "docs/brand/**",
  ]
---

# Rule: Branding (anything a person sees)

Read [`docs/brand/README.md`](../../docs/brand/README.md) before you design or change a screen, an email,
a sign-in page, an icon or a logo. It wins over any design skill's own taste.

- **Every surface follows it**, the admin app included: app, sign-in pages, emails and admin.
- **Name.** The app is **BeekeepingIT**, in full **BeekeepingIT by Melargil**. Melargil is the honey
  brand, never the name of the app.
- **Logo.** Use the files in [`docs/brand/logos/`](../../docs/brand/logos/): `beekeepingit-on-dark` on
  plum, `beekeepingit-on-light` on light grounds. Never redraw, recolour or retype one. SVG first, its PNG
  where SVG does not work (email). No PDF in the repository.
- **Colour.** By token name, from [`palette.md`](../../docs/brand/palette.md). In the app write
  `BrandTokens.*` or the theme, never a hex value. Use the "Today" values until `brand_tokens.dart` moves to
  the "New" ones; then every surface moves together. The logo files already have their final colours and are
  the one exception.
- **One honey-filled action per screen.** Honey is never text on a light ground.
- **Contrast.** Text 4.5:1, icons and borders 3:1. The Pairs table is computed from the "New" values, so
  measure a pair again when you use "Today" ones.
- **Icons.** One per meaning, from [`icons.md`](../../docs/brand/icons.md). Add a new meaning there first.
- **Type.** Playfair Display for the name and titles, Archivo for everything else.
- **Look at it.** Render the change in light, dark and phone width before calling it done.
