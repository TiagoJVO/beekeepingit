-- Whole-organization reads for GET /v1/journeys/export (#69, FR-IE-1).

-- name: ExportJourneys :many
-- Deleted journeys included: live activities still refer to them.
SELECT id, name, main_activity_type, status, default_attributes, created_at, updated_at, deleted_at
FROM journeys.journeys
WHERE organization_id = $1
ORDER BY created_at, id;

-- name: ExportJourneyPlanItems :many
SELECT journey_id, apiary_id
FROM journeys.journey_plan_items
WHERE organization_id = $1 AND deleted_at IS NULL
ORDER BY created_at, id;
