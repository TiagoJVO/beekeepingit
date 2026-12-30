# Icons

One icon for each meaning, everywhere in the product. The style is outlined Material icons, which Flutter
already ships. The bottom navigation shows the filled version of the selected tab.

This list is **Settled by the product owner**. In the app each row is one constant of
`client/lib/theming/brand_icons.dart`, and a test keeps the two together.

![The icon set](icons.png)

## Things

| Meaning               | Icon                      |
| --------------------- | ------------------------- |
| Home                  | `home_outlined`           |
| Apiary, hive          | `hive_outlined`           |
| Activity              | `event_note_outlined`     |
| Journey               | `route_outlined`          |
| Todo                  | `task_alt_outlined`       |
| Map                   | `map_outlined`            |
| Member                | `group_outlined`          |
| Account               | `account_circle_outlined` |
| Stock declaration     | `fact_check_outlined`     |
| History               | `history`                 |
| Two-step verification | `verified_user_outlined`  |

## Activity types

| Meaning   | Icon                   |
| --------- | ---------------------- |
| Harvest   | `agriculture_outlined` |
| Feeding   | `restaurant_outlined`  |
| Treatment | `healing_outlined`     |
| Other     | `edit_note_outlined`   |

## Actions

| Meaning                | Icon                     |
| ---------------------- | ------------------------ |
| Create                 | `add`                    |
| Edit                   | `edit_outlined`          |
| Delete, remove, revoke | `delete_outline`         |
| Search                 | `search`                 |
| Export                 | `file_download_outlined` |
| Close, clear           | `close`                  |

## States

| Meaning                     | Icon                     |
| --------------------------- | ------------------------ |
| Offline                     | `cloud_off_outlined`     |
| Syncing                     | `sync`                   |
| Synced                      | `cloud_done_outlined`    |
| Waiting for a better signal | `hourglass_empty`        |
| Change rejected             | `sync_problem_outlined`  |
| Replaced by a newer change  | `swap_horiz`             |
| Overdue, needs care         | `warning_amber_outlined` |
| Error                       | `error_outline`          |
| You are here                | `my_location`            |

## Rules

- An icon never stands alone for an action that is not obvious; it has a label or a tooltip.
- Colour never carries the meaning by itself: harvest and apiary share a colour but not an icon.
- The bee is the logo, not an icon. Do not use it for hives or apiaries.
- A new meaning is added here first, with an icon no other row uses.
