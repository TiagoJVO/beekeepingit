-- +goose Up
-- #864 (FR-ONB-3, NFR-SEC-1): when each delivery attempt happened, so the
-- organization's hourly send budget counts the messages of that hour exactly.
-- At most ten entries per row (the lifetime attempt cap).
--
-- invitations is already in the PowerSync publication, so the column enters it
-- too, but no sync rule selects the table and it reaches no device.
--
-- Rollout (ADR-0023): new pods take traffic before this has run, and until it
-- has, creating and resending an invitation fail (sign-in, list and revoke do
-- not name the column). Pods still running the old code after it has run record
-- no times, so their sends are not counted, for at most an hour; the
-- per-invitation attempt cap and cooldown still hold.
ALTER TABLE organizations.invitations
    ADD COLUMN delivery_attempt_times TIMESTAMPTZ[] NOT NULL DEFAULT '{}';

-- Earlier attempts have no recorded time. Dating them all at the last one can
-- only over-charge, and clears within an hour.
UPDATE organizations.invitations
SET delivery_attempt_times = array_fill(last_delivery_at, ARRAY[delivery_attempts])
WHERE delivery_attempts > 0 AND last_delivery_at IS NOT NULL;

-- +goose Down
ALTER TABLE organizations.invitations
    DROP COLUMN delivery_attempt_times;
