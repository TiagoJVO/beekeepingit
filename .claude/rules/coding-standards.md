# Rule: Coding standards & testing

- **Go** services start from the shared service template (`services/servicetemplate/`).
- **APIs** are REST + OpenAPI, contract-first.
- **SQL** is parameterized, every owned table carries `organization_id`, locations use PostGIS and
  per-activity-type attributes use JSONB.
- **Client screens** work offline, in EN and PT, and are accessible.

## Testing (NFR-TST)

- **There is no coverage threshold.** A change is done when tests were added or updated for what it
  changed and they pass in CI. This overrides any coverage rule from a user or tool ruleset.
- Cover offline and sync paths, and the **AI write-safety guarantees**: the AI never writes
  directly, and a change it proposes needs the user's confirmation and goes through the owning
  service's validated, audited API.

## Security & data (NFR-SEC, NFR-CMP)

- No secrets in the repo. Validate all input.
- Cloud AI goes through the consent/GDPR path (D-22): no organization data leaves the device
  without consent.

## Before every push

Run `task lint`; CI fails on one unformatted file. It skips the deployable parts, so also run
`task go:lint -- services/<name>`, or `flutter analyze` in `client/`, for what you changed.
