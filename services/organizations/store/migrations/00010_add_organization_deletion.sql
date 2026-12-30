-- +goose Up
-- #506 (FR-ONB-3, FR-TEN-2, D-3): leaving and deleting an organization.
--
-- Rollout (ADR-0023): new pods take traffic before this has run. Until it has,
-- creating an organization, joining one at sign-in and counting the daily
-- invitation ceiling fail.

-- One row per deleted organization until the nightly purge has erased its data
-- in every schema (history.md §7.1).
CREATE TABLE organizations.pending_purges (
    organization_id UUID PRIMARY KEY,
    deleted_at      TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);

-- When each nightly job last finished, for the daily check (NFR-OBS-1).
-- Seeded, so that a new environment is not late.
CREATE TABLE organizations.nightly_runs (
    job         TEXT PRIMARY KEY,
    finished_at TIMESTAMPTZ NOT NULL
);
INSERT INTO organizations.nightly_runs (job, finished_at)
VALUES ('organization-purge', now()), ('powersync-compact', now());

-- Send times of deleted organizations' invitation emails, so that deleting one
-- does not free the daily ceiling. Times only, pruned after 24 hours. The key is
-- what lets the publication replicate the delete.
CREATE TABLE organizations.deleted_delivery_times (
    id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    attempted_at TIMESTAMPTZ NOT NULL
);

-- An invitation that was waiting when its address left another organization is
-- accepted only explicitly, never at sign-in.
ALTER TABLE organizations.invitations
    ADD COLUMN requires_acceptance BOOLEAN NOT NULL DEFAULT false;

-- +goose Down
ALTER TABLE organizations.invitations
    DROP COLUMN requires_acceptance;
DROP TABLE organizations.deleted_delivery_times;
DROP TABLE organizations.nightly_runs;
DROP TABLE organizations.pending_purges;
