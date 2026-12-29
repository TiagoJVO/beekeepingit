# ADR-0028: Database backups go to object storage through the Barman Cloud plugin, switched off by default

- **Status:** accepted
- **Date:** 2026-12-27
- **Related:** `NFR-DR-1`, `D-40`, `D-26`, `#92`, `#990`, `#1024`

## Context

The databases live on one block volume each, on one node. `D-40` asks for at most 1 hour of data
lost and 4 hours to be back, backups outside the cluster's reach to delete, and a switch that is off
while there are no users.

## Decision

- **CloudNativePG's Barman Cloud plugin** (pinned): continuous WAL archiving and a nightly base
  backup to Scaleway Object Storage, with point-in-time restore. The operator is already there.
- **Two databases, two backups.** Authentik's database is a CloudNativePG cluster of its own,
  `authentik-db`, instead of the Postgres bundled with its chart, behind
  `global.authentikCnpgCluster`. It reuses the app cluster's templates and backup values, and writes
  to its own path of the bucket. A restore takes both to the same time.
- **A Scaleway project and bucket per environment**, apart from the cluster's. One project for both
  would let staging's key reach production's backups.
- **The cluster's key reads and writes, and cannot delete.** So the plugin has no retention policy:
  the bucket expires objects after 7 or 14 days, and versioning keeps an overwritten or expired one
  as many days again. The setup script tries a delete and discards a key that succeeds.
- **One switch**, `global.backups.enabled`, and a **folder** that is used once: raised for a new
  database and at every switch-on. CloudNativePG does not catch a reused folder.
- **A bucket policy narrows each key.** IAM scopes a key to a whole project, so the policy says
  what each application may do: the cluster's key has no delete, the watch's key only lists.
- **The backups are watched from outside the cluster** (`#1024`). An hourly workflow lists the
  bucket with its own key and opens an issue when a base backup or the WAL is late, or a key ends.
  It does not ask the cluster, so it also sees a cluster that is gone or lies.
- **A restore keeps devices away**: no service, sync or PowerSync pods and no public sign-in while
  `global.backups.restore` is set.
- **Bring-up never starts empty by accident**: `scaleway-up.sh` refuses to create a database over
  backups without a restore or a confirmation.

The steps are in [operations/backups.md](../operations/backups.md).

## Consequences

- A leaked cluster key can read the backups and add or overwrite files, not destroy them: what it
  overwrites stays as an old version for 7 or 14 days, long enough to notice and get it back. The
  Scaleway owner account can still delete everything.
- **The files are compressed, not encrypted by us, and one key serves both databases.** A leaked
  cluster key therefore gives away the sign-in data too (password hashes, signing keys, tokens),
  and recovering means replacing them all (runbook, "After a leak"). Whether that stays so is
  decided in `#1035`, before production.
- `authentik-db` is kept when its value goes off or the chart is rolled back, so Helm never deletes
  the accounts; the chart refuses to start it empty beside the bundled volume.
- The price of that: the files, personal data included, are removed after 14 days (staging) or 28
  (prod), twice the time they can be restored from, and take about twice the storage.
- Backups expire also while off, paused or destroyed. Nothing has to be purged, and after 7 or 14
  days without backups none is left.
- Switching on or off restarts both databases, and their first base backups are taken by hand.
- A second Postgres runs in place of the bundled one, plus its backup sidecar while backups are on.
  Its memory has not been measured.
- The move copies nothing: it is made where Authentik's database is new.
- The alert can be hours late, because GitHub starts scheduled runs late. It shows that files
  arrive, not that they can be restored: the drill and the real restore do that. Accepted while there
  are no users; before production something outside GitHub has to start it on time (`#993`).
- Files that a leaked key overwrote are got back into a new folder, from the old versions, with the
  owner's key ([runbook](../operations/backups.md#get-back-overwritten-files)).
- The plugin is pre-1.0 and has wide rights: in the whole cluster it can read, create and delete
  Secrets and create and change Roles and RoleBindings. So it is installed only on a cluster that was
  given a backup key, and nothing is installed before the owner runs the setup.

## Alternatives

- **One cluster for both databases:** `D-40` keeps them apart, and one could not be restored or lost
  without the other.
- **`pg_dump` on a timer:** no point-in-time restore, a thin margin on 1 hour, and an own image.
- **Volume snapshots:** tied to the provider and the cluster, against `NFR-ARC-2`.
- **Retention applied by the plugin:** needs a key that can delete the backups.
- **The bucket in the cluster's own project:** its key would be one permission change from the
  backups.
