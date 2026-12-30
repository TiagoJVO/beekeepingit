# Data export (FR-IE-1, as built)

Any member of an organization saves a copy of its data from **Account → Export data**
(`/organization/export`), in CSV or JSON, for backup or analysis
([#69](https://github.com/TiagoJVO/beekeepingit/issues/69),
[#294](https://github.com/TiagoJVO/beekeepingit/issues/294)). It is online only and holds what the
server has: a change still waiting on a device is not in it, and the screen says so, or says that it
could not check.

## What is in it

| In the file                                  | Not in the file                                     |
| -------------------------------------------- | --------------------------------------------------- |
| Apiaries and their counters                  | Todos                                               |
| Activities, with `lot_batch` and the rest    | Members, and who did each activity (`Q-EXPORT-PII`) |
| Journeys and their planned apiaries          | Change history and refused or superseded changes    |
| Stock declarations                           | Organization id, user ids, the organization address |
| The organization's name and registration no. |                                                     |

Deleted apiaries and journeys are included, with `deleted_at` set, because live activities still
refer to them. A deleted apiary's `notes` is empty. Deleted activities and stock declarations are not
included.

## Server

Each owning service exports its own schema (D-6): `GET /v1/apiaries/export` (apiaries and stock
declarations), `GET /v1/activities/export` and `GET /v1/journeys/export`. The schemas are in
`contracts/openapi/`.

- Any active member (`admin` or `user`). The organization comes from the token's membership, never
  from the request (ADR-0002).
- `X-Expected-Organization` names the organization meant; if it is not the caller's, the answer is
  `409 organization.mismatch`. Each service caches the membership for up to 60 seconds, so a member
  moved or removed less than a minute ago can still get the old organization's data, as with every
  other read.
- Unpaginated, read in one read-only repeatable-read transaction per service, encoded before it is
  sent, `Cache-Control: no-store`.
- Each body is `{"format_version": 1, ...}`, ordered by `created_at` then `id`, with null written as
  null.

The three answers are not one point in time: the client reads the activities first, so every apiary
and journey they refer to is in the later two.

## The file

`beekeepingit-export-YYYY-MM-DD.zip` (the device's date). The client builds it, all or nothing: if a
request fails, takes over 60 seconds or the organization changed, there is no file. The
organization's name and registration number are read from the server at that moment, never from the
offline cache.

- **JSON:** `apiaries.json`, `activities.json` and `journeys.json` are the server's bytes, unchanged.
  `organization.json` is `{"format_version": 1, "name", "registration_number"}`.
- **CSV:** `organization.csv`, `apiaries.csv`, `activities.csv`, `journeys.csv` and
  `stock_declarations.csv`.

Saving takes a second tap. An app installed on iOS shares the file; elsewhere the browser downloads
it. The app cannot tell whether it was saved, so it asks the person to check.
A file built and not yet saved is dropped when changes are sent meanwhile: it lacks them, and the
warning no longer counts them.

## CSV encoding

- UTF-8 with a BOM. CRLF between rows, none after the last one. Line breaks inside a cell are kept as
  they are.
- A cell with the separator, a quote or a line break is in quotes, and its quotes are doubled.
- With the app in **Portuguese** the separator is `;` and decimals use a comma, which is what a
  Portuguese spreadsheet opens with a double tap. In **English**: `,` and `.`.
- A column marked JSON holds JSON text in one cell, always with `.` for decimals.
- An empty cell is null, absent or an empty text (a stock declaration's `registration_number` is
  `''` when unset). The JSON tells them apart.
- **Formula guard.** A text cell that starts with `=`, `+`, `-`, `@`, a tab, a carriage return or
  `'` has one `'` put before it. **To get the exact value back, remove one leading `'`** from a text
  cell. Numbers are not guarded.

A reader of these files, the apiary import
([#70](https://github.com/TiagoJVO/beekeepingit/issues/70)) included, has to handle both separators,
the decimal comma and the leading `'`.

## Columns

Dates are `YYYY-MM-DD`; times are RFC 3339 in UTC; ids are UUIDs.

### `organization.csv`

| Column                | Type | Notes                               |
| --------------------- | ---- | ----------------------------------- |
| `name`                | text |                                     |
| `registration_number` | text | The organization's beekeeper number |

### `apiaries.csv`

| Column                                 | Type    | Notes                                                    |
| -------------------------------------- | ------- | -------------------------------------------------------- |
| `id`                                   | UUID    |                                                          |
| `name`                                 | text    |                                                          |
| `latitude`, `longitude`                | number  | WGS84. The JSON has a GeoJSON Point, longitude first     |
| `place_label`                          | text    |                                                          |
| `notes`                                | text    | Empty for a deleted apiary                               |
| `registration_number`                  | text    | This apiary's own number; empty means the organization's |
| `registration_number_in_use`           | text    | The apiary's own, else the organization's                |
| `hive`, `super`, `empty_hive`, `swarm` | integer | Current counts. Empty when none was ever recorded        |
| `counters`                             | JSON    | Every stored counter type and its value                  |
| `created_at`, `updated_at`             | time    |                                                          |
| `deleted_at`                           | time    | Set for a deleted apiary                                 |

### `activities.csv`

| Column                       | Type       | Notes                                            |
| ---------------------------- | ---------- | ------------------------------------------------ |
| `id`                         | UUID       |                                                  |
| `apiary_id`, `apiary_name`   | UUID, text |                                                  |
| `journey_id`, `journey_name` | UUID, text | Empty outside a journey                          |
| `type`                       | text       | `harvest`, `feeding`, `treatment`, `generic`     |
| `occurred_at`                | date       |                                                  |
| `honey_supers`               | integer    | Harvest                                          |
| `honey_kg`                   | number     | Harvest                                          |
| `lot_batch`                  | text       | Harvest: the lot/batch traceability identifier   |
| `feed_type`                  | text       | Feeding                                          |
| `feed_amount`                | number     | Feeding                                          |
| `treatment_context`          | text       | Treatment                                        |
| `treatment_type`, `disease`  | text       | Treatment                                        |
| `hives_involved`             | integer    |                                                  |
| `notes`                      | text       |                                                  |
| `attributes`                 | JSON       | The complete attributes: unknown or old keys too |
| `created_at`, `updated_at`   | time       |                                                  |

The attribute columns are named as in `attributes` (`activity_attributes.dart`), and their order is
that registry's: read them by name. The values are the stored ones, not translated labels. In JSON,
`lot_batch` is `activities[].attributes.lot_batch`.

### `journeys.csv`

| Column                     | Type | Notes                                        |
| -------------------------- | ---- | -------------------------------------------- |
| `id`                       | UUID |                                              |
| `name`                     | text |                                              |
| `main_activity_type`       | text |                                              |
| `status`                   | text | `open` or `closed`                           |
| `default_attributes`       | JSON | Empty when there are none                    |
| `apiary_ids`               | JSON | The planned apiaries, in no particular order |
| `created_at`, `updated_at` | time |                                              |
| `deleted_at`               | time | Set for a deleted journey                    |

### `stock_declarations.csv`

| Column                     | Type    | Notes                              |
| -------------------------- | ------- | ---------------------------------- |
| `id`                       | UUID    |                                    |
| `registration_number`      | text    | The number it was declared under   |
| `declared_on`              | date    |                                    |
| `total_hive_count`         | integer |                                    |
| `breakdown`                | JSON    | The per-apiary snapshot, as stored |
| `notes`                    | text    |                                    |
| `created_at`, `updated_at` | time    |                                    |

## Tests

The services' `export_test.go` (real Postgres: every field, another organization, roles, the 409),
`client/test/features/export/` (both formats read back, byte for byte JSON) and
`client/e2e/tests/export.spec.ts` (saved in a browser).
