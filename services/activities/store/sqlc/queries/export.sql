-- Whole-organization read for GET /v1/activities/export (#69, FR-IE-1).
-- performed_by stays out: whether an export names people is open (Q-EXPORT-PII).

-- name: ExportActivities :many
SELECT id, apiary_id, journey_id, type, occurred_at, attributes, created_at, updated_at
FROM activities.activities
WHERE organization_id = $1 AND deleted_at IS NULL
ORDER BY created_at, id;
