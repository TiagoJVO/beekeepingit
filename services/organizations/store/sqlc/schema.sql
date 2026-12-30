-- sqlc's virtual schema for codegen only — NOT a bootstrap baseline, and never
-- applied to a database. It mirrors the cumulative "up" state of ../migrations/,
-- which since #541's squash is the single 00006_baseline.sql (plus any migration
-- added after it).
--
-- Keep in sync BY HAND when a migration changes a shape sqlc generates from. The
-- migrations are the real schema; this file only teaches sqlc the column types, so
-- drift surfaces as wrong generated Go types rather than as a failed migration —
-- which is exactly why it is worth stating here.

CREATE SCHEMA IF NOT EXISTS organizations;

CREATE TABLE organizations.organizations (
    id                       UUID PRIMARY KEY,
    name                     TEXT NOT NULL,
    address                  TEXT NOT NULL DEFAULT '',
    -- FR-AP-9 (#296, migration 00007): the beekeeper registration number the
    -- local authority issues, one per beekeeper (DGAV's in Portugal). This is
    -- the organization-wide DEFAULT; apiaries carry an optional override
    -- (apiaries.apiaries.registration_number).
    registration_number      TEXT NOT NULL DEFAULT '',
    -- #641 (migration 00008): the org's own language, the fallback the
    -- invitation email uses when the invited address has no known profile
    -- locale of its own (FR-ONB-3 AC 3, NFR-I18N-1). Seeded from the creating
    -- admin's locale (D-3).
    locale                   TEXT NOT NULL DEFAULT 'en-GB'
                             CHECK (locale IN ('en-GB', 'pt-PT')),
    created_by               UUID,
    created_at               TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at               TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE organizations.memberships (
    id              UUID PRIMARY KEY,
    organization_id UUID NOT NULL REFERENCES organizations.organizations (id),
    user_id         UUID NOT NULL,
    role            TEXT NOT NULL DEFAULT 'user' CHECK (role IN ('admin', 'user')),
    status          TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'invited', 'removed')),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (organization_id, user_id)
);

CREATE TABLE organizations.invitations (
    id              UUID PRIMARY KEY,
    organization_id UUID NOT NULL REFERENCES organizations.organizations (id),
    email           TEXT NOT NULL,
    role            TEXT NOT NULL DEFAULT 'user' CHECK (role IN ('admin', 'user')),
    status          TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'accepted', 'expired', 'revoked')),
    -- #641 (migration 00008) — the OUTBOUND-EMAIL axis, orthogonal to `status`
    -- above (which is the invitee-driven lifecycle). See the migration's own
    -- comment for why the two are separate columns.
    delivery_status   TEXT NOT NULL DEFAULT 'pending' CHECK (delivery_status IN ('pending', 'sent', 'failed')),
    delivery_error    TEXT NOT NULL DEFAULT '',
    delivery_attempts INTEGER NOT NULL DEFAULT 0,
    last_delivery_at  TIMESTAMPTZ,
    invited_by      UUID NOT NULL,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    -- #864 (migration 00009): one entry per delivery attempt.
    delivery_attempt_times TIMESTAMPTZ[] NOT NULL DEFAULT '{}',
    -- 00010 (#506): set on a leave, never accepted at sign-in.
    requires_acceptance BOOLEAN NOT NULL DEFAULT false
);

-- 00010 (#506): deleted organizations waiting for the nightly purge.
CREATE TABLE organizations.pending_purges (
    organization_id UUID PRIMARY KEY,
    deleted_by      UUID NOT NULL,
    deleted_at      TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);

-- 00010 (#506): when each nightly job last finished.
CREATE TABLE organizations.nightly_runs (
    job         TEXT PRIMARY KEY,
    finished_at TIMESTAMPTZ NOT NULL
);

-- 00010 (#506): send times kept from deleted organizations for the daily ceiling.
CREATE TABLE organizations.deleted_delivery_times (
    id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    attempted_at TIMESTAMPTZ NOT NULL
);

-- organizations.audit_log (00003, #165) — append-only history for
-- organization/membership/invitation changes. entity_type distinguishes the
-- three entities sharing this table (history.md §3, §9). actor_scope (00005,
-- #470) distinguishes an ordinary member/admin write from a verified
-- platform-operator write (ADR-0021) -- see 00005's migration comment.
CREATE TABLE organizations.audit_log (
    id              UUID PRIMARY KEY,
    organization_id UUID NOT NULL,
    entity_type     TEXT NOT NULL CHECK (entity_type IN ('organization', 'membership', 'invitation')),
    entity_id       UUID NOT NULL,
    change_type     TEXT NOT NULL CHECK (change_type IN ('create', 'update', 'delete')),
    actor_user_id   UUID,
    actor_scope     TEXT NOT NULL DEFAULT 'member' CHECK (actor_scope IN ('member', 'platform_operator')),
    occurred_at     TIMESTAMPTZ NOT NULL,
    recorded_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    changed_fields  TEXT[],
    change          JSONB NOT NULL
);
