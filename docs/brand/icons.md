# Icons

One icon for each meaning, everywhere in the product. The style is outlined Material icons, which Flutter
already ships. The bottom navigation shows the filled version of the selected tab.

This list is **Settled by the product owner**. "To change" says where the app differs today; an empty cell means it already
follows the list.

![The icon set](icons.png)

## Things

| Meaning           | Icon                      | To change                       |
| ----------------- | ------------------------- | ------------------------------- |
| Home              | `home_outlined`           |                                 |
| Apiary, hive      | `hive_outlined`           |                                 |
| Activity          | `event_note_outlined`     |                                 |
| Journey           | `route_outlined`          |                                 |
| Todo              | `task_alt_outlined`       | The empty list uses `checklist` |
| Map               | `map_outlined`            |                                 |
| Member            | `group_outlined`          |                                 |
| Account           | `account_circle_outlined` |                                 |
| Stock declaration | `fact_check_outlined`     |                                 |

## Activity types

| Meaning   | Icon                   | To change                                                  |
| --------- | ---------------------- | ---------------------------------------------------------- |
| Harvest   | `agriculture_outlined` | Uses `hive_outlined`, the same as an apiary                |
| Feeding   | `restaurant_outlined`  |                                                            |
| Treatment | `healing_outlined`     |                                                            |
| Other     | `edit_note_outlined`   | Uses `event_note_outlined`, the same as the Activities tab |

## Actions

| Meaning                | Icon             | To change                                                                       |
| ---------------------- | ---------------- | ------------------------------------------------------------------------------- |
| Create                 | `add`            | Activity and todo buttons use their own icon; history uses `add_circle_outline` |
| Edit                   | `edit_outlined`  |                                                                                 |
| Delete, remove, revoke | `delete_outline` | Revoking an invitation uses `close`                                             |
| Search                 | `search`         |                                                                                 |
| Close, clear           | `close`          | Also `clear`                                                                    |

## States

| Meaning                     | Icon                     | To change                                                   |
| --------------------------- | ------------------------ | ----------------------------------------------------------- |
| Offline                     | `cloud_off_outlined`     | The banner uses the filled version                          |
| Syncing                     | `sync`                   |                                                             |
| Synced                      | `cloud_done_outlined`    |                                                             |
| Waiting for a better signal | `hourglass_empty`        |                                                             |
| Change rejected             | `sync_problem_outlined`  |                                                             |
| Replaced by a newer change  | `swap_horiz`             | Uses `sync_problem_outlined`, the same as a rejected change |
| Overdue, needs care         | `warning_amber_outlined` | Dialogs use the rounded version                             |
| Error                       | `error_outline`          |                                                             |
| You are here                | `my_location`            |                                                             |

## Rules

- An icon never stands alone for an action that is not obvious; it has a label or a tooltip.
- Colour never carries the meaning by itself: harvest and apiary share a colour but not an icon.
- The bee is the logo, not an icon. Do not use it for hives or apiaries.
- A new meaning is added here first, with an icon no other row uses.
