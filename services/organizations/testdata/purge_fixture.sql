-- A row of one organization in every table with an organization_id but
-- pending_purges, which the deletion itself writes, for the purge proof (#506):
-- Go test and helm-e2e. {{org}} is replaced.
INSERT INTO organizations.organizations (id, name) VALUES ('{{org}}', 'Purge fixture') ON CONFLICT DO NOTHING;
INSERT INTO organizations.memberships (id, organization_id, user_id, role, status)
VALUES (gen_random_uuid(), '{{org}}', gen_random_uuid(), 'user', 'removed');
INSERT INTO organizations.invitations (id, organization_id, email, invited_by)
VALUES (gen_random_uuid(), '{{org}}', gen_random_uuid() || '@fixture.test', gen_random_uuid());
INSERT INTO organizations.audit_log (id, organization_id, entity_type, entity_id, change_type, occurred_at, change)
VALUES (gen_random_uuid(), '{{org}}', 'organization', '{{org}}', 'create', now(), '{}');
