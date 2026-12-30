-- A row of one organization in every table with an organization_id, for the
-- purge proof (#506): Go test and helm-e2e. {{org}} is replaced.
INSERT INTO todos.todos (id, organization_id, title, priority, updated_at)
VALUES (gen_random_uuid(), '{{org}}', 'Purge fixture', 'low', now());
INSERT INTO todos.audit_log (id, organization_id, entity_type, entity_id, change_type, occurred_at, change)
VALUES (gen_random_uuid(), '{{org}}', 'fixture', gen_random_uuid(), 'create', now(), '{}');
INSERT INTO todos.sync_conflict_log (id, organization_id, entity_type, entity_id, winning_payload, losing_payload, winner)
VALUES (gen_random_uuid(), '{{org}}', 'fixture', gen_random_uuid(), '{}', '{}', 'server');
