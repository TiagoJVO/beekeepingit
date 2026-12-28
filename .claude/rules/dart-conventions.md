---
paths: ["client/**/*.dart"]
---

# Rule: Dart conventions (client)

- **Offline is the normal case.** Writes go through the local PowerSync store (`lib/core/sync/`),
  and a failed network call falls back to it instead of reaching the widgets as an exception.
- **Text** comes from the ARB files in EN and PT. Interactive elements carry a semantics label and
  a target large enough for gloves (WCAG 2.2 AA).
- **Business logic** lives in providers and services, not widgets.
- **Imports** inside `client/lib/` are relative. Importing one file both ways makes Dart treat it
  as two libraries.
- **Generated files** (`client/lib/l10n/gen/`, `client/lib/core/validation/gen/`) are committed and
  never edited by hand. Change the source and re-run `flutter gen-l10n && dart format lib/l10n/gen` in `client/`, or
  `scripts/gen-sync-validation.sh` in the same commit.
- **A column kept as JSON text is decoded before upload.** The local store has no JSON type, and
  the connector (`lib/core/sync/powersync_connector.dart`) uploads a change as it is stored, so the
  owning service would get a string and refuse it. Decode the column to an object in `_toOp`, as
  `decodeActivityAttributes` does, and add a connector test that the field is sent as a map.
- **`task dart:test` skips `client/`.** Run `flutter test` inside `client/`.
