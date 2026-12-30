-- Whole-organization reads for GET /v1/apiaries/export (#69, FR-IE-1).

-- name: ExportApiaries :many
-- Deleted apiaries included: live activities still refer to them.
SELECT a.id, a.name, a.notes, a.place_label, a.registration_number, a.created_at, a.updated_at, a.deleted_at,
       COALESCE(public.ST_AsGeoJSON(a.location, 15), '')::text AS location_geojson
FROM apiaries.apiaries a
WHERE a.organization_id = $1
ORDER BY a.created_at, a.id;

-- name: ExportApiaryCounters :many
SELECT apiary_id, counter_type, value
FROM apiaries.apiary_counters
WHERE organization_id = $1;

-- name: ExportStockDeclarations :many
SELECT id, registration_number, declared_on, total_hive_count, breakdown, notes, created_at, updated_at
FROM apiaries.stock_declarations
WHERE organization_id = $1 AND deleted_at IS NULL
ORDER BY created_at, id;
