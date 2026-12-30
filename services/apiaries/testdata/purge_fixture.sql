-- A row of one organization in every table with an organization_id, for the
-- purge proof (#506): Go test and helm-e2e. {{org}} is replaced.
WITH apiary AS (
  INSERT INTO apiaries.apiaries (id, organization_id, name, updated_at, location)
  VALUES (gen_random_uuid(), '{{org}}', 'Purge fixture', now(), 'SRID=4326;POINT(-8 40)')
  RETURNING id
)
INSERT INTO apiaries.apiary_counters (id, organization_id, apiary_id, counter_type, value)
SELECT gen_random_uuid(), '{{org}}', id, 'hive', 1 FROM apiary;
INSERT INTO apiaries.stock_declarations (id, organization_id, declared_on, total_hive_count, updated_at)
VALUES (gen_random_uuid(), '{{org}}', current_date, 1, now());
INSERT INTO apiaries.audit_log (id, organization_id, entity_type, entity_id, change_type, occurred_at, change)
VALUES (gen_random_uuid(), '{{org}}', 'fixture', gen_random_uuid(), 'create', now(), '{}');
INSERT INTO apiaries.sync_conflict_log (id, organization_id, entity_type, entity_id, winning_payload, losing_payload, winner)
VALUES (gen_random_uuid(), '{{org}}', 'fixture', gen_random_uuid(), '{}', '{}', 'server');
