# Brand guide

The one page to open before making anything a person sees: a screen, an email, an icon, a page on
the sign-in server. It says what the brand **is**; the files it links say how each surface builds it.

Each rule is marked:

- **Settled** — decided by the product owner, or already enforced in this repository.
- **Proposed** — a gap filled in when this guide was written. It binds nobody until the product owner
  accepts it.

| File                       | What                                                            |
| -------------------------- | --------------------------------------------------------------- |
| This page                  | Names, logo, type, shape, voice, and the rules per surface      |
| [palette.md](palette.md)   | Every brand colour, its role, and the pairs that may carry text |
| [palette.svg](palette.svg) | The same palette as swatches                                    |
| [icons.md](icons.md)       | One icon for each meaning                                       |
| [logos/](logos/)           | The product logo and the approved Melargil logo                 |

Related: [as-built Flutter design system](../design/melargil-flutter-style.md) ·
[prototype](../design/prototype.md) ·
[accessibility checklist](../design/accessibility-field-ux-checklist.md).

## Names

| Name             | What it is                                                             | Status                              |
| ---------------- | ---------------------------------------------------------------------- | ----------------------------------- |
| **BeekeepingIT** | The product. One word, capital B, I and T, in EN and PT                | Settled (`appTitle`, every surface) |
| **Melargil**     | Our honey brand: "Mel de Montargil, Portugal". Not the name of the app | Settled by the product owner        |

- The product is always called **BeekeepingIT**. Never "Beekeeping IT", "BeeKeepingIT" or
  "beekeepingit" in text a person reads. — Proposed
- The full form is **BeekeepingIT by Melargil**: the app's name leads and "by Melargil" is smaller,
  never the other way round. Today only the installed app's long name shows it. — Settled by the
  product owner; how it is laid out on each surface is Proposed, below
- The product follows the Melargil colours. — Settled by the product owner
- "Melargil" also names the design system in code and docs. That is internal; it is not a second
  product name. — Settled

## Logo

| Asset            | Source                                                                                                                                                       | Use                                                                                                                    |
| ---------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------ | ---------------------------------------------------------------------------------------------------------------------- |
| Melargil logo    | [`melargil-white`](logos/melargil-white.svg) for dark grounds; [`melargil-black`](logos/melargil-black.svg) for light ones                                   | The honey brand only, never as the name of the app                                                                     |
| Product logo     | [`beekeepingit-on-dark.svg`](logos/beekeepingit-on-dark.svg) for plum grounds; [`beekeepingit-on-light.svg`](logos/beekeepingit-on-light.svg) for light ones | Wherever the full name is shown. The sign-in server's account page; its sign-in pages show the lettering under the bee |
| App icon         | [`app-icon-512.png`](../../client/assets/brand/app-icon-512.png), made by the [generator][gen]                                                               | The installed app, the browser tab, the app login                                                                      |
| Bee alone        | [`bee`](logos/bee.svg), amber, no ground                                                                                                                     | Where the bee stands without a name                                                                                    |
| Product wordmark | Text: "BeekeepingIT" in Playfair Display 700 (Proposed: today the app login uses 600, the sign-in pages and emails 700)                                      | Beside or under the mark                                                                                               |

Every logo is an SVG with a transparent PNG of the same name beside it. Use the SVG; use the PNG where an SVG
does not work, such as email. The repository holds no PDF. After changing an SVG, run `task web:icons` to
redraw the PNGs.

[gen]: ../../client/tool/icons/README.md

**Settled**

- The approved Melargil logo is the amber bee over "Melargil", with no producer name under it.
- The product logo carries **both** names: BeekeepingIT leads, "by Melargil" supports it. The Melargil
  logo alone does not identify the app.
- In the product logo the bee is amber with no tile, on the left. It sits 5 units
  (4% of the logo's height) above the exact middle of the two lines, because its body is heavier than its
  antennae and would otherwise look low. "Melargil" keeps its own lettering and
  the ® from the Melargil logo; it is never typed in another face. All the lettering, "by" included, is
  one colour: white on dark grounds, `plum700` on light ones. Only the bee is amber. "by" is drawn in
  Playfair Display 600, on the same baseline and at the same letter height as "Melargil".
- One app icon everywhere: the white bee on honey. It is `#F0A81F` today and moves to the brand
  amber `#FCAE1A` when the icons are next generated
  ([#686](https://github.com/TiagoJVO/beekeepingit/issues/686),
  [#692](https://github.com/TiagoJVO/beekeepingit/issues/692)).
- Never redraw the bee. Generate icons from the master; draw it in the app with `BrandMark`.
- The icon carries its own ground, so it has no dark version.
- The generator's fill setting is 86% for a plain icon, 62% for a maskable one and 92% for the
  favicon. The setting includes a small margin, so the bee itself measures slightly less.
- In the app its corners are 28 px at 96 px, scaled with the size.

**Proposed**

- "by Melargil" goes under the wordmark on the app login, the sign-in pages and the email footer. It
  stays out of app headers, the browser tab and the name under the installed icon.
- Clear space: a quarter of the mark's width on every side.
- Smallest size: 16 px for the favicon, 24 px for the mark anywhere else, 190 px wide for the product
  logo. Below that, use the mark or the wordmark alone.
- Do not stretch, rotate, mirror, outline, add a shadow, change either colour, or put the bee on a
  photograph without its honey tile.

## Colour

See [palette.md](palette.md), settled by the product owner. The three rules that matter most:

1. **Honey is the one primary action.** One honey-filled control per screen. — Settled
2. **Honey is a fill, not text, on a light ground.** It measures 1.69:1 on cream. — Settled
   ([#627](https://github.com/TiagoJVO/beekeepingit/issues/627))
3. **Plum is the frame**: headers, hero cards, navigation and the dark theme. — Settled

## Typography

| Role                                  | Face             | Weights            | Fallback                        |
| ------------------------------------- | ---------------- | ------------------ | ------------------------------- |
| Brand name, screen and section titles | Playfair Display | 600, 700           | Georgia, Times New Roman, serif |
| Everything else                       | Archivo          | 400, 500, 600, 700 | Segoe UI, system sans-serif     |

- Proposed: on the sign-in server's pages the titles use the sans stack at 600, not Playfair Display,
  until the face is served there; the name keeps the logo's lettering.
- Settled: controls, labels and body are never in Playfair Display
  ([#628](https://github.com/TiagoJVO/beekeepingit/issues/628)).
- Settled: fonts are bundled, never fetched from a third party.
- Settled: Roboto and Noto Emoji ship only as technical fallbacks. They are not brand faces.
- Proposed: the letters in the Melargil logo are artwork. Do not imitate them with Playfair Display.

## Shape, icons and motion

- Settled: radii 12–20 px (badges 8 px, pills fully round), controls 52–60 px tall, chips 44 px; no tap target under 44 px
  ([`brand_dimens.dart`](../../client/lib/theming/brand_dimens.dart), `D-18`).
- Settled: white cards on a 1 px hairline, not on shadows.
- Settled by the product owner: one outlined Material icon for each meaning, as listed in [icons.md](icons.md).
- Proposed: motion only explains a change of state, and stops when the system asks for reduced motion.
- Proposed: photographs show real apiaries and real work. No stock pictures, no cartoon bees.

## Voice

The reader is a beekeeper in the field, often with gloves on and no signal.

All three are Proposed:

- **Plain.** Say what happened and what to do next. No jargon, codes or raw errors.
- **Calm.** Being offline is normal, not a failure. No blame, no exclamation marks.
- **Exact.** Use the beekeeper's words, and one word per thing.

| Rule       | EN (`en-GB`)                                 | PT (`pt-PT`)                                              | Status                  |
| ---------- | -------------------------------------------- | --------------------------------------------------------- | ----------------------- |
| Address    | "you", "your"                                | Third person, formal: "Introduza o seu nome"              | Settled in the app text |
| Buttons    | Verb first, sentence case: "Add apiary"      | Infinitive: "Adicionar apiário"                           | Settled in the app text |
| Spelling   | British: "organisation"                      | European: "utilizador", "guardar"                         | Settled (`D-34`)        |
| Gender     | —                                            | Avoid guessing: "Recebeu um convite", not "Foi convidado" | Proposed                |
| Core words | apiary, hive, super, activity, journey, todo | apiário, colmeia, alça, atividade, jornada, tarefa        | Proposed                |

## Rules per surface

| Surface                       | Must show                                                                                                                               | Built in                                                                                                |
| ----------------------------- | --------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------- |
| App                           | Full system, light and dark                                                                                                             | [`client/lib/theming/`](../../client/lib/theming/)                                                      |
| Installed app, browser tab    | Bee mark, honey theme colour, product name                                                                                              | [`client/web/`](../../client/web/)                                                                      |
| Sign-in and sign-up           | Mark and wordmark on plum 950, honey primary button, nothing from the provider's own brand                                              | [Authentik blueprint](../../infra/helm/beekeepingit/charts/authentik/files/beekeepingit.blueprint.yaml) |
| Email from the sign-in server | Text wordmark, cream ground, white card, honey button                                                                                   | [`files/email/`](../../infra/helm/beekeepingit/charts/authentik/files/email/)                           |
| Email from our services       | The same frame as above — Proposed                                                                                                      | [`invitation_email.go`](../../services/organizations/api/invitation_email.go)                           |
| Admin app                     | The same palette, faces, icons and logo as the app — Settled by the product owner, not built yet. A denser layout is allowed — Proposed | [`admin/src/styles.css`](../../admin/src/styles.css)                                                    |

Proposed: every email also needs a plain-text part, the sender name "BeekeepingIT" and wording that makes sense
with images and fonts blocked.

## Trademark

Melargil® is a registered trademark for honey and natural bee products. Only the owners of the trademark may
use its name and logo, the bee included. The licence of the code gives no right to them; the
[README](../../README.md#licence-and-trademark) says so to anyone who copies the project. — Settled by the
product owner

## Changing the brand

Change the value where it is defined, then this guide in the same pull request. Colours are defined in
[`brand_tokens.dart`](../../client/lib/theming/brand_tokens.dart); the logo in
[`logos/`](logos/).

Agents load the short version of this guide by themselves when they touch a screen, an email, a sign-in page
or an icon: [`.claude/rules/branding.md`](../../.claude/rules/branding.md). Keep the two in step.
