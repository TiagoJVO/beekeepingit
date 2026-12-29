-- name: ListApiaries :many
-- Org-scoped, live-row keyset page ordered by id (UUIDv7 ⇒ chronological).
-- Pass a null cursor for the first page; fetch limit+1 to detect a next page.
-- Used when the contract's `near` param is absent (FR-AP-2/#33);
-- ListApiariesByProximity below is the `near`-supplied, distance-ordered
-- variant.
--
-- hive_count (#256): LEFT JOIN'd from apiary_counters rather than a column on
-- this table — one JOIN over the page (not one query per row, avoiding N+1)
-- resolves every row's hive count in the same round trip; COALESCE(...,0)
-- gives the "0 when no counter row exists" default every read path shares
-- (FR-AP-7 AC), matching how apiaries.hive_count's own NOT NULL DEFAULT 0
-- behaved before the column was retired.
--
-- place_label (#252): a plain nullable text column, selected alongside notes
-- — no join/derivation needed, unlike location (GeoJSON) or hive_count
-- (counters join).
SELECT a.id, a.organization_id, a.name, a.notes, a.place_label, a.registration_number, a.created_at, a.updated_at,
       COALESCE(hc.value, 0)::integer AS hive_count,
       COALESCE(public.ST_AsGeoJSON(a.location), '')::text AS location_geojson
FROM apiaries.apiaries a
LEFT JOIN apiaries.apiary_counters hc
    ON hc.apiary_id = a.id AND hc.counter_type = 'hive'
WHERE a.organization_id = $1
  AND a.deleted_at IS NULL
  AND (sqlc.narg('cursor')::uuid IS NULL OR a.id > sqlc.narg('cursor')::uuid)
ORDER BY a.id
LIMIT $2;

-- name: ListApiariesByProximity :many
-- Org-scoped list ordered by ascending distance to the `near` reference
-- point (FR-AP-2, #33; D-6/PostGIS). Not keyset-paginated like ListApiaries
-- above: proximity order has no stable monotonic key to page on (a
-- distance tie, or simply re-issuing the same page, doesn't have the "id
-- always increases" property keyset pagination relies on), so this variant
-- is offset-paginated — acceptable given the contract's default page size
-- (50) already covers a realistic per-org apiary count and proximity
-- listing isn't expected to page deeply. Rows without a location sort last
-- (NULLS LAST) rather than being dropped, so an apiary missing a location
-- still appears (with a null distance_m) instead of silently vanishing
-- from the list. `public.geography`/`public.ST_MakePoint` follow
-- 00008_baseline.sql (previously 00003_add_apiary_location.sql)'s schema-qualification note (bare
-- `geography` fails to resolve under the service's restricted
-- search_path) — and per #221, every PostGIS *function* call
-- (ST_AsGeoJSON/ST_Distance/ST_SetSRID/ST_MakePoint) needs the same
-- `public.` qualification: the functions themselves live in `public`, not
-- just the type, so an unqualified call also fails to resolve
-- (SQLSTATE 42883) under the service's restricted search_path. The `<->`
-- KNN *operator* below needs the same treatment (also `public`'s, also
-- 42883 unqualified — "operator does not exist") but takes different
-- syntax: `OPERATOR(public.<->)`, not a plain `public.` prefix (operators
-- aren't schema-qualified the way functions/types are).
--
-- ORDER BY uses the `<->` KNN distance operator rather than `distance_m`
-- itself: cheaper to evaluate (an index-accelerated bounding-box distance,
-- not the exact geodesic calculation), though the `organization_id`
-- equality filter here still forces a sequential scan over the org's own
-- rows rather than an index-only KNN traversal via idx_apiaries_location
-- (00008_baseline.sql (previously 00003_add_apiary_location.sql)) — confirmed with EXPLAIN: Postgres can't
-- combine "top-N nearest" index access with an arbitrary equality filter on
-- a different column without a matching partial/composite index, which
-- isn't worth adding for the realistic per-org apiary count this query
-- already assumes (see above). `<->` on `geography` is a fast
-- *approximate* distance (a few tenths of a percent off geodesic truth —
-- verified: ST_Distance and `<->` differ by ~0.1% at ~100km), fine for
-- ordering; the selected `distance_m` column still uses the exact
-- ST_Distance for the value actually returned to the client.
--
-- hive_count (#256): same LEFT JOIN as ListApiaries above. place_label
-- (#252): same plain column as ListApiaries above.
WITH ranked AS (
    SELECT a.id, a.organization_id, a.name, a.notes, a.place_label, a.registration_number, a.created_at, a.updated_at,
           COALESCE(hc.value, 0)::integer AS hive_count,
           COALESCE(public.ST_AsGeoJSON(a.location), '')::text AS location_geojson,
           public.ST_Distance(a.location, public.ST_SetSRID(public.ST_MakePoint(sqlc.arg('lon')::double precision, sqlc.arg('lat')::double precision), 4326)::public.geography) AS distance_m,
           -- The KNN operator itself is schema-qualified the same way the
           -- functions above are (#221): `<->` is also defined by the
           -- postgis extension in `public`, not just its functions/types, so
           -- a bare `<->` fails to resolve under the restricted search_path
           -- too (SQLSTATE 42883 "operator does not exist"). Postgres
           -- operators use OPERATOR(schema.op) to schema-qualify, unlike
           -- functions/types which take a plain schema. prefix.
           a.location OPERATOR(public.<->) public.ST_SetSRID(public.ST_MakePoint(sqlc.arg('lon')::double precision, sqlc.arg('lat')::double precision), 4326)::public.geography AS knn_distance
    FROM apiaries.apiaries a
    LEFT JOIN apiaries.apiary_counters hc
        ON hc.apiary_id = a.id AND hc.counter_type = 'hive'
    WHERE a.organization_id = $1
      AND a.deleted_at IS NULL
)
SELECT id, organization_id, name, notes, place_label, registration_number, created_at, updated_at, hive_count, location_geojson, distance_m
FROM ranked
ORDER BY knn_distance ASC NULLS LAST, id
LIMIT $2
OFFSET $3;

-- name: GetApiary :one
-- hive_count (#256): LEFT JOIN'd from apiary_counters, same convention as
-- ListApiaries above. place_label (#252): same plain column as ListApiaries
-- above.
SELECT a.id, a.organization_id, a.name, a.notes, a.place_label, a.registration_number, a.created_at, a.updated_at,
       COALESCE(hc.value, 0)::integer AS hive_count,
       COALESCE(public.ST_AsGeoJSON(a.location), '')::text AS location_geojson
FROM apiaries.apiaries a
LEFT JOIN apiaries.apiary_counters hc
    ON hc.apiary_id = a.id AND hc.counter_type = 'hive'
WHERE a.organization_id = $1 AND a.id = $2 AND a.deleted_at IS NULL;

-- name: GetApiaryDistance :one
-- Distance endpoint (GET /v1/apiaries/{apiaryId}/distance, #37/FR-AP-5):
-- both apiaries must be live rows in the caller's org (a self-join, both
-- sides org-scoped and deleted_at IS NULL — a missing/cross-org/soft-deleted
-- `to` id yields zero rows, handled as 404 by the caller). has_locations
-- reports whether BOTH rows have a location set — ST_Distance on a NULL
-- geography returns NULL, which the caller also treats as "can't compute,
-- 404" (a location-less apiary has no distance to report). ST_Distance on
-- `geography` is already great-circle/spheroidal (not planar), matching
-- D-15's "straight-line" method — no ::public.geography *cast* is needed
-- here since `location` is already that column type (unlike write.go's
-- ST_MakePoint(...)::public.geography, which builds one from scratch and
-- must qualify the target type it casts to). The function call itself
-- (public.ST_Distance) is still schema-qualified regardless (#221): the
-- function, like the type, lives in `public`, not the service's own
-- restricted search_path.
-- COALESCE(...,0) avoids a NULL distance_m (ST_Distance returns NULL when
-- either side is NULL) so the Go row type can stay a plain, non-pointer
-- float64 — has_locations is the caller's actual "can I trust this value"
-- signal, not the mere presence/absence of a numeric distance_m.
SELECT
    a.id AS from_id,
    b.id AS to_id,
    COALESCE(public.ST_Distance(a.location, b.location), 0)::float8 AS distance_m,
    (a.location IS NOT NULL AND b.location IS NOT NULL) AS has_locations
FROM apiaries.apiaries a
CROSS JOIN apiaries.apiaries b
WHERE a.organization_id = $1 AND a.id = $2 AND a.deleted_at IS NULL
  AND b.organization_id = $1 AND b.id = $3 AND b.deleted_at IS NULL;

-- name: GetApiaryForUpdate :one
-- Locks the row (or reports its absence) for the LWW apply / REST
-- create-or-update transaction. hive_count (#256): LEFT JOIN'd the same way
-- as GetApiary — FOR UPDATE only locks apiaries.apiaries itself (the row
-- being written); the counter row is separately locked/upserted by
-- UpsertApiaryCounter's own ON CONFLICT (atomic per-row, no extra lock
-- needed for a single-row upsert). place_label (#252): same plain column as
-- GetApiary above.
SELECT a.id, a.organization_id, a.name, a.notes, a.place_label, a.registration_number, a.created_at, a.updated_at, a.deleted_at,
       COALESCE(hc.value, 0)::integer AS hive_count,
       COALESCE(public.ST_AsGeoJSON(a.location), '')::text AS location_geojson
FROM apiaries.apiaries a
LEFT JOIN apiaries.apiary_counters hc
    ON hc.apiary_id = a.id AND hc.counter_type = 'hive'
WHERE a.organization_id = $1 AND a.id = $2
FOR UPDATE OF a;

-- name: InsertApiary :exec
-- Sync-apply create. Historically this omitted location entirely (the sync
-- wire shape carried only name/hive_count/notes) — #252 closes that gap: the
-- field client's offline-created apiary now writes its map-pin/current-
-- location coordinates through this same path, matching the REST path's
-- InsertApiaryWithLocation (both write the same apiaries.apiaries table and
-- must apply the same rules, write.go's package doc comment). Location
-- shape/params match InsertApiaryWithLocation exactly (both-or-neither
-- lon/lat; api/geo.go's geoPointInput.lon/lat already produce this for
-- either caller). hive_count (#256) is still not a column here — the caller
-- (sync.go's applyOp) upserts it into apiary_counters via UpsertApiaryCounter
-- in the same transaction, mirroring how the REST path (write.go's
-- createApiary) does the same. place_label (#252): plain nullable text,
-- alongside notes.
INSERT INTO apiaries.apiaries (id, organization_id, name, notes, place_label, registration_number, updated_at, deleted_at, location)
VALUES (
    $1, $2, $3, $4, $5, sqlc.narg('registration_number')::text, $6, $7,
    CASE WHEN sqlc.narg('lon')::double precision IS NULL THEN NULL
         ELSE public.ST_SetSRID(public.ST_MakePoint(sqlc.narg('lon')::double precision, sqlc.narg('lat')::double precision), 4326)::public.geography
    END
);

-- name: InsertApiaryWithLocation :one
-- REST create (POST /v1/apiaries, #31): full row including the optional
-- GeoJSON location. sqlc.narg('lon')/sqlc.narg('lat') are both-or-neither —
-- callers pass either both valid or both NULL (api/apiaries.go's toPoint).
-- hive_count (#256): returned as a literal 0 here (COALESCE over a join that
-- can never match yet — the row was just inserted, so no counter row exists
-- until the caller's follow-up UpsertApiaryCounter call in the same
-- transaction) rather than a real join, since there is nothing to join
-- against for a brand-new id; the caller (write.go's createApiary) always
-- upserts the real value immediately after and uses ITS result, not this
-- one, for hive_count in the response it builds. place_label (#252): plain
-- nullable text, alongside notes — no join/derivation, so it's read back
-- straight from the just-inserted row like every other scalar column here.
INSERT INTO apiaries.apiaries (id, organization_id, name, notes, place_label, registration_number, updated_at, location)
VALUES (
    $1, $2, $3, $4, $5, sqlc.narg('registration_number')::text, $6,
    CASE WHEN sqlc.narg('lon')::double precision IS NULL THEN NULL
         ELSE public.ST_SetSRID(public.ST_MakePoint(sqlc.narg('lon')::double precision, sqlc.narg('lat')::double precision), 4326)::public.geography
    END
)
RETURNING id, organization_id, name, notes, place_label, registration_number, created_at, updated_at,
          COALESCE(public.ST_AsGeoJSON(location), '')::text AS location_geojson;

-- name: UpdateApiary :exec
-- Sync-apply update. Historically name/notes/tombstone only — #252 adds
-- location here too (same both-or-neither lon/lat shape as
-- UpdateApiaryWithLocation below), closing the same sync-apply location gap
-- InsertApiary's doc comment describes: an offline edit that moves an
-- apiary's pin now applies through this path exactly like a name/notes edit
-- already did. hive_count (#256) is still upserted separately into
-- apiary_counters by the caller in the same transaction. place_label (#252):
-- plain nullable text, alongside notes.
UPDATE apiaries.apiaries
SET name = $3,
    notes = $4,
    place_label = $5,
    registration_number = sqlc.narg('registration_number')::text,
    updated_at = $6,
    deleted_at = $7,
    location = CASE WHEN sqlc.narg('lon')::double precision IS NULL THEN NULL
                     ELSE public.ST_SetSRID(public.ST_MakePoint(sqlc.narg('lon')::double precision, sqlc.narg('lat')::double precision), 4326)::public.geography
               END,
    recorded_at = now()
WHERE organization_id = $1 AND id = $2;

-- name: UpdateApiaryWithLocation :one
-- REST update (PATCH /v1/apiaries/{id}, #31): the caller computes the full
-- desired row first (matching sync.go's mergeOp pattern), so this always
-- sets every mutable column. hive_count (#256) is upserted separately by the
-- caller (write.go's updateApiary) via UpsertApiaryCounter in the same
-- transaction — not returned here (the caller already has the value it
-- wants to write and uses that for the response, not a re-read). place_label
-- (#252): plain nullable text, alongside notes.
UPDATE apiaries.apiaries
SET name = $3,
    notes = $4,
    place_label = $5,
    registration_number = sqlc.narg('registration_number')::text,
    updated_at = $6,
    location = CASE WHEN sqlc.narg('lon')::double precision IS NULL THEN NULL
                     ELSE public.ST_SetSRID(public.ST_MakePoint(sqlc.narg('lon')::double precision, sqlc.narg('lat')::double precision), 4326)::public.geography
               END,
    recorded_at = now()
WHERE organization_id = $1 AND id = $2 AND deleted_at IS NULL
RETURNING id, organization_id, name, notes, place_label, registration_number, created_at, updated_at,
          COALESCE(public.ST_AsGeoJSON(location), '')::text AS location_geojson;

-- name: SoftDeleteApiary :execrows
-- REST delete (DELETE /v1/apiaries/{id}, #31): tombstone, matching the sync
-- path's deleted_at convention so the delete propagates to devices
-- (data-model.md). :execrows so the caller can distinguish "already gone"
-- (0 rows) from success without a separate SELECT. Counter rows are left in
-- place (not cascaded) — soft-delete is not a real DELETE, so the FK's ON
-- DELETE CASCADE never fires; they simply stop being reachable through any
-- read path once the apiary itself is filtered out by deleted_at IS NULL,
-- matching apiaries.audit_log/sync_conflict_log's own "orphaned but inert"
-- treatment of a soft-deleted entity's history.
UPDATE apiaries.apiaries
SET deleted_at = $3, updated_at = $3, recorded_at = now()
WHERE organization_id = $1 AND id = $2 AND deleted_at IS NULL;

-- name: InsertConflict :exec
INSERT INTO apiaries.sync_conflict_log
    (id, organization_id, entity_type, entity_id, winning_payload, losing_payload, winner, actor_user_id, occurred_at, recorded_at)
VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, clock_timestamp());

-- name: InsertAuditLog :exec
-- Append-only history row (history.md §3-§4, #59): one row per applied
-- create/update/delete, written in the same local transaction as the domain
-- write. changed_fields is null for create/delete (only update carries it).
INSERT INTO apiaries.audit_log
    (id, organization_id, entity_type, entity_id, change_type, actor_user_id, occurred_at, changed_fields, change, recorded_at)
-- clock_timestamp(), not the column's now(): a change that waited for a row lock
-- is dated after the one it waited for (#979).
VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, clock_timestamp());

-- name: ListAuditLog :many
-- The per-entity timeline read (FR-HIS-1, history.md §8): every history row
-- for one entity, oldest first. Not yet exposed via HTTP (no AC in this
-- milestone requires the view screens, history.md §8/§10) — kept as typed
-- groundwork for the entity-detail "history" screen.
SELECT id, organization_id, entity_type, entity_id, change_type, actor_user_id, occurred_at, recorded_at, changed_fields, change
FROM apiaries.audit_log
WHERE organization_id = $1 AND entity_type = $2 AND entity_id = $3
ORDER BY recorded_at, id;

-- name: ListEntityTimeline :many
-- The combined per-entity timeline (#61 AC, history.md §6): UNIONs
-- apiaries.audit_log (applied create/update/delete rows, event_kind =
-- change_type) with apiaries.sync_conflict_log (LWW-loss rows, event_kind
-- hardcoded 'superseded' — mirrors history.EventSuperseded — history.md §6
-- "LWW losers... surfaced as a superseded timeline event, not silently
-- overwritten"), ordered chronologically. change carries the audit delta for
-- audit_log rows and the {winning_payload, losing_payload, winner} conflict
-- payload for sync_conflict_log rows — the two tables' change shapes differ
-- by design (§3 vs §4.2), so callers branch on event_kind to interpret it.
-- Exposed via HTTP since #60 (GET /v1/apiaries/{apiaryId}/history, api/
-- history.go), which is what the entity-detail "history" screen
-- (history.md §8) reads when a device has no local slice to render from.
-- It was typed groundwork with no HTTP surface between #61 and #60;
-- ListAuditLog still is.
-- An apiary's timeline asks for its counters' rows too (#642): they are stored
-- under entity_type 'apiary_counter' with the apiary's id.
SELECT timeline.id, timeline.organization_id, timeline.entity_type, timeline.entity_id,
       timeline.event_kind, timeline.actor_user_id, timeline.occurred_at, timeline.recorded_at,
       timeline.changed_fields, timeline.change
FROM (
    SELECT al.id, al.organization_id, al.entity_type, al.entity_id, al.change_type AS event_kind,
           al.actor_user_id, al.occurred_at, al.recorded_at, al.changed_fields, al.change
    FROM apiaries.audit_log al
    WHERE al.organization_id = sqlc.arg(organization_id) AND al.entity_type = ANY(sqlc.arg(entity_types)::text[]) AND al.entity_id = sqlc.arg(entity_id)

    UNION ALL

    SELECT scl.id, scl.organization_id, scl.entity_type, scl.entity_id, 'superseded' AS event_kind,
           scl.actor_user_id, scl.occurred_at, scl.recorded_at, NULL::text[] AS changed_fields,
           jsonb_build_object('winning_payload', scl.winning_payload, 'losing_payload', scl.losing_payload, 'winner', scl.winner) AS change
    FROM apiaries.sync_conflict_log scl
    WHERE scl.organization_id = sqlc.arg(organization_id) AND scl.entity_type = ANY(sqlc.arg(entity_types)::text[]) AND scl.entity_id = sqlc.arg(entity_id)
) timeline
ORDER BY timeline.recorded_at, timeline.id;

-- name: ListExistingApiaryIDs :many
-- Which of these ids the organization has a row for, and which are deleted (#990).
-- Locked, so that inside an apply no delete lands before the write.
SELECT id, (deleted_at IS NOT NULL)::boolean AS deleted FROM apiaries.apiaries WHERE organization_id = $1 AND id = ANY(sqlc.arg(ids)::uuid[])
ORDER BY id FOR NO KEY UPDATE;

-- name: ListTakenApiaryIDs :many
-- Which of these ids another organization has a row for, live or deleted, so
-- that a put of one is refused (#1014). Ids only, and no row lock: a caller
-- never locks another organization's rows.
SELECT id FROM apiaries.apiaries WHERE organization_id <> $1 AND id = ANY(sqlc.arg(ids)::uuid[]);
