-- A row of one organization in every table with an organization_id, for the
-- purge proof (#506): Go test and helm-e2e. {{org}} is replaced.
INSERT INTO activities.activities (id, organization_id, apiary_id, performed_by, type, occurred_at, updated_at)
VALUES (gen_random_uuid(), '{{org}}', gen_random_uuid(), gen_random_uuid(), 'inspection', current_date, now());
INSERT INTO activities.audit_log (id, organization_id, entity_type, entity_id, change_type, occurred_at, change)
VALUES (gen_random_uuid(), '{{org}}', 'fixture', gen_random_uuid(), 'create', now(), '{}');
INSERT INTO activities.sync_conflict_log (id, organization_id, entity_type, entity_id, winning_payload, losing_payload, winner)
VALUES (gen_random_uuid(), '{{org}}', 'fixture', gen_random_uuid(), '{}', '{}', 'server');
