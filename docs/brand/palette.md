# Palette

The colours of **BeekeepingIT by Melargil**, taken from the approved
[Melargil logo](logos/melargil-white.svg).

- **Settled by the product owner:** the product follows the Melargil colours, in the exact shades below.
- "New" is the value to move to; "Today" is what
  [`brand_tokens.dart`](../../client/lib/theming/brand_tokens.dart) holds. Until that file changes, the
  product shows "Today". Where the two are the same, there is one value.

The amber is read from the approved logo. The plum is the one in the logo set from the same designer; the
approved file has no ground of its own.

![Swatches of the new palette](palette.svg)

## Brand — read from the logo

| Token     | New       | Today     | Use                                                                                                       |
| --------- | --------- | --------- | --------------------------------------------------------------------------------------------------------- |
| `honey`   | `#FCAE1A` | `#F0A81F` | The primary action; highlights on plum                                                                    |
| `plum700` | `#50446D` | `#4A3F63` | Headers, hero cards, sign-in pages (app and server, which move together, #1078); the light theme’s accent |
| `paper`   | `#FFFFFF` | same      | Cards, inputs; lettering on plum                                                                          |

## Plum — shades of the brand plum

| Token     | New       | Today     | Use                                    |
| --------- | --------- | --------- | -------------------------------------- |
| `plum950` | `#221D31` | same      | Dark theme background                  |
| `plum800` | `#3D3454` | same      | Bottom navigation, banners, dark cards |
| `plum600` | `#63567F` | `#574B73` | Raised or selected plum                |
| `plum500` | `#8A7FA8` | `#7A6E99` | Control borders in the dark theme      |

## Honey — shades of the brand amber

| Token        | New       | Today     | Use                                           |
| ------------ | --------- | --------- | --------------------------------------------- |
| `honeyHover` | `#FFC24D` | `#F7B637` | Honey, hovered or pressed                     |
| `onHoney`    | `#3A2E14` | same      | Text and icons on honey                       |
| `gold`       | `#96690F` | `#B0862B` | Hive and harvest icons, small labels on white |

## Neutrals

| Token      | New       | Today | Use                 |
| ---------- | --------- | ----- | ------------------- |
| `cream`    | `#F6F3EC` | same  | App background      |
| `sand`     | `#F4EDDB` | same  | Tinted tiles, notes |
| `ink`      | `#2B2438` | same  | Body text           |
| `muted`    | `#524B60` | same  | Secondary text      |
| `stone`    | `#8B8270` | same  | Control borders     |
| `hairline` | `#E7E1D3` | same  | Card borders        |

## Status

| Token        | New       | Today     | Use                                             |
| ------------ | --------- | --------- | ----------------------------------------------- |
| `info`       | `#2A6FDB` | same      | “You are here” on the map (gold today)          |
| `danger`     | `#B3423A` | same      | Destructive actions and errors on light grounds |
| `dangerDark` | `#F2A8A2` | `#E88A84` | The same on plum, in both themes                |
| `online`     | `#7BC98A` | same      | Synced dot on plum                              |

## Activity types

| Token           | New       | Today | Use                               |
| --------------- | --------- | ----- | --------------------------------- |
| `feedingGreen`  | `#3E7D53` | same  | Feeding                           |
| `feedingTint`   | `#E2EEE4` | same  | Feeding tile                      |
| `treatmentRed`  | `#B3564D` | same  | Treatment                         |
| `treatmentTint` | `#F6E4E1` | same  | Treatment tile                    |
| `genericTint`   | `#ECE8F0` | same  | Other activities tile, with muted |

Harvest uses `gold` on `sand`. Shades that only support a theme role (error containers, notes card) stay
in the theme files and are not brand colours.

## Pairs

WCAG 2.2 AA (`D-18`) asks 4.5:1 for text, and 3:1 for large text, icons and control borders. Ratios are
computed from the **new** values.

| Foreground     | Ground          | Ratio   | May carry                          |
| -------------- | --------------- | ------- | ---------------------------------- |
| `ink`          | `cream`         | 13.42:1 | Text                               |
| `ink`          | `paper`         | 14.87:1 | Text                               |
| `muted`        | `cream`         | 7.48:1  | Text                               |
| `plum700`      | `cream`         | 7.93:1  | Text                               |
| `paper`        | `plum700`       | 8.79:1  | Text                               |
| `cream`        | `plum800`       | 10.43:1 | Text                               |
| `cream`        | `plum950`       | 14.71:1 | Text                               |
| `onHoney`      | `honey`         | 7.09:1  | Text                               |
| `onHoney`      | `honeyHover`    | 8.27:1  | Text                               |
| `honey`        | `plum700`       | 4.69:1  | Text                               |
| `honey`        | `plum950`       | 8.70:1  | Text                               |
| `gold`         | `paper`         | 4.86:1  | Text                               |
| `gold`         | `cream`         | 4.38:1  | Large text, icons, borders         |
| `gold`         | `sand`          | 4.16:1  | Large text, icons, borders         |
| `danger`       | `cream`         | 5.04:1  | Text                               |
| `dangerDark`   | `plum700`       | 4.56:1  | Text                               |
| `dangerDark`   | `plum800`       | 6.00:1  | Text                               |
| `online`       | `plum700`       | 4.42:1  | Large text, icons, borders         |
| `info`         | `paper`         | 4.78:1  | Text                               |
| `plum500`      | `plum950`       | 4.41:1  | Large text, icons, borders         |
| `plum500`      | `plum800`       | 3.13:1  | Large text, icons, borders         |
| `stone`        | `cream`         | 3.43:1  | Large text, icons, borders         |
| `feedingGreen` | `feedingTint`   | 4.12:1  | Large text, icons, borders         |
| `treatmentRed` | `treatmentTint` | 3.93:1  | Large text, icons, borders         |
| `paper`        | `honey`         | 1.87:1  | Only the bee mark, which is a logo |
| `honey`        | `cream`         | 1.69:1  | Nothing: use honey as a fill       |

## What the new shades fix

- `gold` passes on `sand` for icons. Today it measures 2.86:1, below the 3:1 minimum.
- `dangerDark` can be read on a plum header. Today it measures 3.85:1.
- `plum500` borders show on dark cards. Today they measure 2.49:1.
