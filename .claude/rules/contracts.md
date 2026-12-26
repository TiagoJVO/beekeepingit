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

- **The spec comes first** (ADR-0003) for a new or changed client-facing route.
- **Breaking changes** fail `task openapi:breaking-diff`. An entry in `.oasdiff-ignore` needs the
  user's confirmation, a date and a reason in the file (D-28), and must match only that change.
- **`contracts/openapi/_shared/` is used by every spec**, so a change there makes `breaking-diff`
  compare them all.
- **Sync rules have one definition**, `contracts/validation/sync-ops.validation.json` (ADR-0025).
  After changing it, run `scripts/gen-sync-validation.sh`, update the Go constants the parity tests
  check, and add cases to `sync-ops.corpus.json`.
- **Errors** use the shared RFC 9457 `Problem` schema, with a stable `code`.
