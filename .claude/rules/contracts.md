---
paths:
  [
    "contracts/**",
    "services/**/api/**",
    "services/*/main.go",
    "services/shared/syncvalidation/**",
    "client/lib/core/validation/**",
  ]
---

# Rule: API contracts

- **The spec comes first** (ADR-0003) for a new or changed client-facing route. The activities,
  journeys, todos and apiary history routes have no spec yet, so the breaking-change check does not
  cover them.
- **Breaking changes** fail `task openapi:breaking-diff`. An entry in `.oasdiff-ignore` needs the
  user's confirmation, a date and a reason in the file (D-28), and must match only that change.
- **`contracts/openapi/_shared/` is used by every spec.** `breaking-diff` skips a
  change made only there, so compare every spec by hand.
- **Sync rules have one definition**, `contracts/validation/sync-ops.validation.json` (ADR-0025).
  After changing it, run `scripts/gen-sync-validation.sh`, update the Go constants the parity tests
  check, and add cases to `sync-ops.corpus.json`.
- **Errors** use the shared RFC 9457 `Problem` schema, with a stable `code`.
