-- A row of one organization in every table with an organization_id, for the
-- purge proof (#506): Go test and helm-e2e. {{org}} is replaced.
WITH journey AS (
  INSERT INTO journeys.journeys (id, organization_id, name, main_activity_type, updated_at)
  VALUES (gen_random_uuid(), '{{org}}', 'Purge fixture', 'inspection', now())
  RETURNING id
)
INSERT INTO journeys.journey_plan_items (id, organization_id, journey_id, apiary_id)
SELECT gen_random_uuid(), '{{org}}', id, gen_random_uuid() FROM journey;
INSERT INTO journeys.audit_log (id, organization_id, entity_type, entity_id, change_type, occurred_at, change)
VALUES (gen_random_uuid(), '{{org}}', 'fixture', gen_random_uuid(), 'create', now(), '{}');
INSERT INTO journeys.sync_conflict_log (id, organization_id, entity_type, entity_id, winning_payload, losing_payload, winner)
VALUES (gen_random_uuid(), '{{org}}', 'fixture', gen_random_uuid(), '{}', '{}', 'server');
