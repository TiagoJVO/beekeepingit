# Palette

The colours of **BeekeepingIT by Melargil**, taken from the approved
[Melargil logo](logos/melargil-white.svg).

- **Settled by the product owner:** the product follows the Melargil colours, in the exact shades below,
  which [`brand_tokens.dart`](../../client/lib/theming/brand_tokens.dart) holds.

The admin app cannot read that file, so
[`admin/src/styles.css`](../../admin/src/styles.css) repeats the values it uses, under the same names
in CSS form (`--plum-700`), and `admin/src/styles.test.ts` compares them with `brand_tokens.dart`.

The amber is read from the approved logo. The plum is the one in the logo set from the same designer; the
approved file has no ground of its own.

![Swatches of the new palette](palette.svg)

## Brand — read from the logo

| Token     | Value     | Use                                                                                                       |
| --------- | --------- | --------------------------------------------------------------------------------------------------------- |
| `honey`   | `#FCAE1A` | The primary action; highlights on plum                                                                    |
| `plum700` | `#50446D` | Headers, hero cards, sign-in pages (app and server, which move together, #1078); the light theme’s accent |
| `paper`   | `#FFFFFF` | Cards, inputs; lettering on plum                                                                          |

## Plum — shades of the brand plum

| Token     | Value     | Use                                    |
| --------- | --------- | -------------------------------------- |
| `plum950` | `#221D31` | Dark theme background                  |
| `plum800` | `#3D3454` | Bottom navigation, banners, dark cards |
| `plum600` | `#63567F` | Raised or selected plum                |
| `plum500` | `#8A7FA8` | Control borders in the dark theme      |

## Honey — shades of the brand amber

| Token        | Value     | Use                                           |
| ------------ | --------- | --------------------------------------------- |
| `honeyHover` | `#FFC24D` | Honey, hovered or pressed                     |
| `onHoney`    | `#3A2E14` | Text and icons on honey                       |
| `gold`       | `#96690F` | Hive and harvest icons, small labels on white |

## Neutrals

| Token           | Value     | Use                                                            |
| --------------- | --------- | -------------------------------------------------------------- |
| `cream`         | `#F6F3EC` | App background                                                 |
| `sand`          | `#F4EDDB` | Tinted tiles, notes                                            |
| `ink`           | `#2B2438` | Body text                                                      |
| `muted`         | `#524B60` | Secondary text                                                 |
| `stone`         | `#8B8270` | Control borders                                                |
| `hairline`      | `#E7E1D3` | Card borders                                                   |
| `trailingMuted` | `#B7AFC7` | Chevrons; control borders on plum; selection in the dark theme |

## Status

| Token        | Value     | Use                                             |
| ------------ | --------- | ----------------------------------------------- |
| `info`       | `#2A6FDB` | “You are here” on the map                       |
| `danger`     | `#B3423A` | Destructive actions and errors on light grounds |
| `dangerDark` | `#F2A8A2` | The same on plum, in both themes                |
| `online`     | `#7BC98A` | Synced dot on plum                              |

## Activity types

| Token           | Value     | Use                               |
| --------------- | --------- | --------------------------------- |
| `feedingGreen`  | `#3E7D53` | Feeding                           |
| `feedingTint`   | `#E2EEE4` | Feeding tile                      |
| `treatmentRed`  | `#B3564D` | Treatment                         |
| `treatmentTint` | `#F6E4E1` | Treatment tile                    |
| `genericTint`   | `#ECE8F0` | Other activities tile, with muted |

Harvest uses `gold` on `sand`. Shades that only support a theme role (error containers, notes card) stay
in the theme files and are not brand colours.

## Pairs

WCAG 2.2 AA (`D-18`) asks 4.5:1 for text, and 3:1 for large text, icons and control borders. Ratios are
computed from the values above.

| Foreground      | Ground          | Ratio   | May carry                          |
| --------------- | --------------- | ------- | ---------------------------------- |
| `ink`           | `cream`         | 13.42:1 | Text                               |
| `ink`           | `paper`         | 14.87:1 | Text                               |
| `muted`         | `cream`         | 7.48:1  | Text                               |
| `plum700`       | `cream`         | 7.93:1  | Text                               |
| `paper`         | `plum700`       | 8.79:1  | Text                               |
| `cream`         | `plum800`       | 10.43:1 | Text                               |
| `cream`         | `plum950`       | 14.71:1 | Text                               |
| `onHoney`       | `honey`         | 7.09:1  | Text                               |
| `onHoney`       | `honeyHover`    | 8.27:1  | Text                               |
| `honey`         | `plum700`       | 4.69:1  | Text                               |
| `honey`         | `plum950`       | 8.70:1  | Text                               |
| `gold`          | `paper`         | 4.86:1  | Text                               |
| `gold`          | `cream`         | 4.38:1  | Large text, icons, borders         |
| `gold`          | `sand`          | 4.16:1  | Large text, icons, borders         |
| `danger`        | `cream`         | 5.04:1  | Text                               |
| `dangerDark`    | `plum700`       | 4.56:1  | Text                               |
| `dangerDark`    | `plum800`       | 6.00:1  | Text                               |
| `online`        | `plum700`       | 4.42:1  | Large text, icons, borders         |
| `info`          | `paper`         | 4.78:1  | Text                               |
| `plum500`       | `plum950`       | 4.41:1  | Large text, icons, borders         |
| `plum500`       | `plum800`       | 3.13:1  | Large text, icons, borders         |
| `trailingMuted` | `plum700`       | 4.17:1  | Large text, icons, borders         |
| `plum950`       | `trailingMuted` | 7.74:1  | Text (the dark selection colour)   |
| `ink`           | `trailingMuted` | 7.06:1  | Text (a range of days, light)      |
| `stone`         | `cream`         | 3.43:1  | Large text, icons, borders         |
| `feedingGreen`  | `feedingTint`   | 4.12:1  | Large text, icons, borders         |
| `treatmentRed`  | `treatmentTint` | 3.93:1  | Large text, icons, borders         |
| `paper`         | `honey`         | 1.87:1  | Only the bee mark, which is a logo |
| `honey`         | `cream`         | 1.69:1  | Nothing: use honey as a fill       |
