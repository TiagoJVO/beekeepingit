-- +goose Up
-- #864 (FR-ONB-3, NFR-SEC-1): when each delivery attempt happened, so the
-- organization's hourly send budget counts the messages of that hour exactly.
-- At most ten entries per row (the lifetime attempt cap).
--
-- invitations is already in the PowerSync publication, so the column enters it
-- too, but no sync rule selects the table and it reaches no device.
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
