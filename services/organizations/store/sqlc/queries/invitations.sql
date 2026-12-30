-- name: CreateInvitation :one
-- Invites an email address to join organization_id (admin-only, FR-ONB-3).
-- The partial unique index (organization_id, lower(email)) WHERE status =
-- 'pending' rejects a second pending invite to the same address with a
-- unique_violation, which api/invitations.go maps to 409.
--
-- delivery_status starts at its 'pending' DEFAULT and is NOT set here: the row
-- must commit before the email is attempted (#641), so "created but not yet
-- sent" is a real, observable state for the duration of one send. The handler
-- claims the attempt with ClaimInvitationDeliverySlot in this same transaction
-- (#854 -- the attempt is charged before the mail leaves, never after) and
-- follows up with RecordInvitationDeliveryOutcome once the send has finished.
--
-- created_at is clock_timestamp(), not the default now(): now() is when the
-- transaction began, so an invitation that waited for the organization lock
-- behind a removal would be dated before it and never work (#459).
--
-- No query here names delivery_attempt_times in its column list: new pods take
-- traffic before migration 00009 has run (ADR-0023), so only the send path,
-- which writes and counts the column, may depend on it.
INSERT INTO organizations.invitations (id, organization_id, email, role, invited_by, created_at, updated_at)
VALUES ($1, $2, lower(sqlc.arg(email)), $3, $4, clock_timestamp(), clock_timestamp())
RETURNING id, organization_id, email, role, status, delivery_status, delivery_error,
          delivery_attempts, last_delivery_at, invited_by, created_at, updated_at;

-- name: ListInvitations :many
-- Keyset-paginated by id, newest first (most-actionable invites surface
-- first for the admin) — same sqlc.narg nullable-cursor idiom as apiaries'
-- ListApiaries, just descending instead of ascending.
SELECT id, organization_id, email, role, status, delivery_status, delivery_error,
       delivery_attempts, last_delivery_at, invited_by, created_at, updated_at
FROM organizations.invitations
WHERE organization_id = $1
  AND (sqlc.narg('cursor')::uuid IS NULL OR id < sqlc.narg('cursor')::uuid)
ORDER BY id DESC
LIMIT $2;

-- name: GetInvitation :one
SELECT id, organization_id, email, role, status, delivery_status, delivery_error,
       delivery_attempts, last_delivery_at, invited_by, created_at, updated_at
FROM organizations.invitations
WHERE id = $1 AND organization_id = $2;

-- name: RevokeInvitation :one
-- Only a still-pending invitation can be revoked (admin-only). Returns the
-- updated row so the handler can distinguish "already resolved" (0 rows,
-- because the WHERE status='pending' guard excluded it) from "not found".
UPDATE organizations.invitations
SET status = 'revoked', updated_at = now()
WHERE id = $1 AND organization_id = $2 AND status = 'pending'
RETURNING id, organization_id, email, role, status, delivery_status, delivery_error,
          delivery_attempts, last_delivery_at, invited_by, created_at, updated_at;

-- name: RevokePendingInvitationsByEmail :many
-- A removal withdraws this organization's pending invitation to the removed
-- member's address (#970). clock_timestamp(), not now(), as RemoveMembership:
-- now() can be earlier than the created_at of an invitation the removal
-- waited for.
UPDATE organizations.invitations
SET status = 'revoked', updated_at = clock_timestamp()
WHERE organization_id = $1 AND lower(email) = lower(sqlc.arg(email)) AND status = 'pending'
RETURNING id, organization_id, email, role, status, delivery_status, delivery_error,
          delivery_attempts, last_delivery_at, invited_by, created_at, updated_at;

-- name: GetPendingInvitationByEmail :one
-- The accept-on-login lookup (FR-ONB-3 AC 2): does this verified profile
-- email have a pending invitation anywhere? v1 is single-org-per-user (C-1),
-- so the first (oldest) pending invite wins if more than one org somehow
-- invited the same address.
--
-- Deliberately NOT filtered on delivery_status (#641): an invitation whose
-- email failed to send is still a real invitation the admin made, and if the
-- invitee learns of it another way (the admin phones them) they must still be
-- able to join. Delivery state drives what the ADMIN sees, never who may
-- accept.
--
-- One that was waiting when the address left another organization is accepted
-- only explicitly (#506, requires_acceptance).
--
-- An invitation made before this user was removed from its organization never
-- matches (#459): it must not bring them back. The test belongs here, not only
-- in the accept transaction: the oldest invitation wins, so a stale one would
-- otherwise hide a valid one from another organization.
SELECT id, organization_id, email, role, status, delivery_status, delivery_error,
       delivery_attempts, last_delivery_at, invited_by, created_at, updated_at
FROM organizations.invitations
WHERE lower(email) = lower(sqlc.arg(email)) AND status = 'pending'
  AND NOT requires_acceptance
  AND NOT EXISTS (
    SELECT 1
    FROM organizations.memberships m
    WHERE m.organization_id = invitations.organization_id
      AND m.user_id = sqlc.arg(user_id)
      AND m.status = 'removed'
      AND m.updated_at >= invitations.created_at
  )
ORDER BY created_at
LIMIT 1;

-- name: AcceptInvitation :one
-- Marks the invitation accepted. Called in the same transaction as the
-- membership insert (api/invitations.go acceptPendingInvitation) so an
-- invitation is never left pending after its membership exists, or vice
-- versa (mirrors CreateOrganization+CreateMembership's D-3 atomicity).
UPDATE organizations.invitations
SET status = 'accepted', updated_at = now()
WHERE id = $1 AND status = 'pending'
RETURNING id, organization_id, email, role, status, delivery_status, delivery_error,
          delivery_attempts, last_delivery_at, invited_by, created_at, updated_at;

-- name: ClaimInvitationDeliverySlot :one
-- Claims ONE outbound-email attempt for an invitation, atomically (#854,
-- NFR-SEC-1). This single conditional UPDATE *is* the rate limit: it charges
-- the attempt and restarts the cooldown clock in the same statement that
-- checks them, so there is no window between reading the limits and acting on
-- them.
--
-- Zero rows means the attempt was REFUSED — the invitation is no longer
-- pending, its lifetime cap is spent, or it is still inside its cooldown — and
-- the caller must not open an SMTP conversation. One row means the slot is the
-- caller's and the returned row already reflects it.
--
-- It also resets delivery_status to 'pending' and clears delivery_error, so the
-- row reads "an attempt is in flight" for the duration of the send instead of
-- still advertising the PREVIOUS attempt's outcome beside an already-incremented
-- counter. If the outcome write is then lost, the admin sees an unknown result
-- rather than a stale one -- the honest state, and the same reasoning as #641's
-- "the screen must not say something that is not true".
--
-- Called by BOTH send paths: right after CreateInvitation inside the create
-- transaction, and at the top of a resend. Before #854 the resend path read
-- these two columns on the pool and let MarkInvitationDelivery increment them
-- after the send, which is a read-then-act pair in two directions at once:
-- concurrent resends of one invitation all saw the same pre-attempt state, and
-- an outcome write that failed left the attempt uncharged although the mail had
-- gone out (bookkeeping that failed OPEN).
--
-- Scoped by (id, organization_id) like every other write in this file
-- (ADR-0002).
UPDATE organizations.invitations
SET delivery_attempts = delivery_attempts + 1,
    last_delivery_at  = sqlc.arg(attempted_at)::timestamptz,
    delivery_attempt_times = array_append(delivery_attempt_times, sqlc.arg(attempted_at)::timestamptz),
    delivery_status   = 'pending',
    delivery_error    = ''
WHERE id = $1
  AND organization_id = $2
  AND status = 'pending'
  AND delivery_attempts < sqlc.arg(max_attempts)
  AND (last_delivery_at IS NULL OR last_delivery_at <= sqlc.arg(cooldown_cutoff))
RETURNING id, organization_id, email, role, status, delivery_status, delivery_error,
          delivery_attempts, last_delivery_at, invited_by, created_at, updated_at;

-- name: RecordInvitationDeliveryOutcome :one
-- Records what ONE outbound-email attempt DID (#641, FR-ONB-3), after
-- ClaimInvitationDeliverySlot has already charged the attempt and stamped
-- last_delivery_at. Outcome only: neither delivery_attempts nor
-- last_delivery_at is touched here, so losing this write costs the admin an
-- accurate status line — never a spent attempt or a cooldown (#854).
--
-- `updated_at` is deliberately NOT touched: it is the invitation's LWW/ETag
-- version stamp for the domain row (data-model.md §4.3), and a delivery
-- retry is not a change to the invitation itself. last_delivery_at is the
-- delivery axis's own clock.
--
-- Scoped by (id, organization_id) like every other write in this file
-- (ADR-0002) — the handler has already asserted the caller is an admin of
-- exactly this org, and the scope here makes that structural rather than
-- merely conventional.
UPDATE organizations.invitations
SET delivery_status   = sqlc.arg(delivery_status),
    delivery_error    = sqlc.arg(delivery_error)
WHERE id = $1 AND organization_id = $2
RETURNING id, organization_id, email, role, status, delivery_status, delivery_error,
          delivery_attempts, last_delivery_at, invited_by, created_at, updated_at;

-- name: CountInvitationDeliveryBudgetSince :one
-- The organization's outbound-mail budget for one rolling window (#641
-- security review, extended to resends by #854): how many MESSAGES has this
-- organization caused since `since`, and when the oldest of them left (NULL if
-- none). An org admin can otherwise point the service's relay at an unbounded
-- list of arbitrary addresses -- a spam/abuse amplifier wearing a legitimate
-- admin's credentials, and a reputation risk for the sending domain (#417).
--
-- Counts one per recorded attempt time (#864), so a resend of an old
-- invitation costs one slot, and creation and resend share one budget.
--
-- Counts every invitation regardless of status or delivery outcome: revoking or
-- failing to deliver must not reset the budget.
SELECT count(*) AS used, min(a.at)::timestamptz AS oldest
FROM organizations.invitations i
CROSS JOIN LATERAL unnest(i.delivery_attempt_times) AS a(at)
WHERE i.organization_id = $1 AND a.at >= sqlc.arg(since)::timestamptz;

-- name: DatabaseNow :one
-- The send path's clock: one source across replicas, read after the
-- organization lock so it is never older than a stamp already committed.
SELECT clock_timestamp()::timestamptz;

-- name: LockInvitationDailyCeiling :exec
-- Serializes every organization's sends while the environment ceiling is checked
-- and spent (#417). Released at the end of the transaction.
SELECT pg_advisory_xact_lock(hashtext('organizations.invitation_daily_ceiling'));

-- name: CountAllInvitationDeliveriesSince :one
-- The whole environment's outbound mail (#417, NFR-SEC-1). Counts across
-- organizations on purpose and returns a number only, no organization's data.
-- ClaimInvitationDeliverySlot writes last_delivery_at with every attempt time, so
-- no row last used before `since` has a time to count, and none is unnested.
-- Deleted organizations' sends still count (#506).
SELECT ((
    SELECT count(*)
    FROM organizations.invitations i
    CROSS JOIN LATERAL unnest(i.delivery_attempt_times) AS a(at)
    WHERE i.last_delivery_at >= sqlc.arg(since)::timestamptz
      AND a.at >= sqlc.arg(since)::timestamptz
) + (
    SELECT count(*)
    FROM organizations.deleted_delivery_times d
    WHERE d.attempted_at >= sqlc.arg(since)::timestamptz
))::bigint AS used;

-- name: GetInvitationForAddress :one
-- One pending invitation to a verified address, not older than this user's
-- removal from its organization (#459, #506).
SELECT id, organization_id, email, role, status, delivery_status, delivery_error,
       delivery_attempts, last_delivery_at, invited_by, created_at, updated_at
FROM organizations.invitations
WHERE invitations.id = $1 AND lower(email) = lower(sqlc.arg(email)) AND invitations.status = 'pending'
  AND NOT EXISTS (
    SELECT 1
    FROM organizations.memberships m
    WHERE m.organization_id = invitations.organization_id
      AND m.user_id = sqlc.arg(user_id)
      AND m.status = 'removed'
      AND m.updated_at >= invitations.created_at
  );

-- name: ListInvitationsForAddress :many
-- The same invitations, for the person to choose from, without their own
-- organization's (#506). Crosses organizations by the verified address only.
SELECT i.id, o.name AS organization_name, i.role, i.created_at
FROM organizations.invitations i
JOIN organizations.organizations o ON o.id = i.organization_id
WHERE lower(i.email) = lower(sqlc.arg(email)) AND i.status = 'pending'
  AND NOT EXISTS (
    SELECT 1
    FROM organizations.memberships m
    WHERE m.organization_id = i.organization_id
      AND m.user_id = sqlc.arg(user_id)
      AND (m.status = 'active' OR (m.status = 'removed' AND m.updated_at >= i.created_at))
  )
  AND (sqlc.narg('cursor')::uuid IS NULL OR i.id < sqlc.narg('cursor')::uuid)
ORDER BY i.id DESC
LIMIT sqlc.arg('limit');

-- name: RequireAcceptanceElsewhere :exec
-- On a leave or a deletion: what was already waiting at other organizations must
-- be accepted explicitly (#506). updated_at stays: the invitation did not change.
UPDATE organizations.invitations
SET requires_acceptance = true
WHERE organization_id <> $1 AND lower(email) = lower(sqlc.arg(email)) AND status = 'pending';

-- name: KeepDeliveryTimes :exec
INSERT INTO organizations.deleted_delivery_times (attempted_at)
SELECT a.at
FROM organizations.invitations i
CROSS JOIN LATERAL unnest(i.delivery_attempt_times) AS a(at)
WHERE i.organization_id = $1 AND a.at >= sqlc.arg(since)::timestamptz;

-- name: PruneDeletedDeliveryTimes :exec
DELETE FROM organizations.deleted_delivery_times
WHERE attempted_at < sqlc.arg(before)::timestamptz;

-- name: DeleteOrganizationInvitations :exec
DELETE FROM organizations.invitations WHERE organization_id = $1;
