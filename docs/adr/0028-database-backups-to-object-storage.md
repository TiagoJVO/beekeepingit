# ADR-0028: Database backups go to object storage through the Barman Cloud plugin, switched off by default

- **Status:** accepted
- **Date:** 2026-12-27
- **Related:** `NFR-DR-1`, `NFR-SEC-1`, `D-40`, `D-26`, `#92`, `#990`, `#1024`, `#1035`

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
- **A database's key reads and writes its own path, and cannot delete.** So the plugin has no retention policy:
  the bucket expires objects after 7 or 14 days, and versioning keeps an overwritten or expired one
  as many days again. The setup script tries a delete and discards a key that succeeds.
- **One switch**, `global.backups.enabled`, and a **folder** that is used once: raised for a new
  database and at every switch-on. CloudNativePG does not catch a reused folder.
- **A bucket policy narrows each key.** IAM scopes a key to a whole project, so the policy says
  what each application may do: each database has a storage key of its own, which may list the
  bucket and read and write under its own path, with no delete; the watch's key only lists.
  Listing has no prefix condition: every backup command makes a HeadBucket, which carries no
  prefix, and the policy has no operator for "this prefix or none". So each database's key can list
  the other's file names (ids, WAL names, sizes, times) and can neither read nor write them. The names
  hold no data, and the watch's key lists them already.
- **Each database's files are encrypted with a key of ours** (`#1035`, decided by the owner on
  2026-12-29): S3 server-side encryption with a customer key (SSE-C). Scaleway encrypts a file as it
  arrives and does not keep the key. One key per database, the same in every folder, replaced only
  after a leak or a lost copy; a key per folder could not reach the cluster before the databases are
  deleted at a restore. The owner keeps a copy of both outside the cluster and outside GitHub: the
  setup script writes each to a file before it stores it, and bring-up never replaces the key of a
  database that is being backed up.
- **The backups are watched from outside the cluster** (`#1024`). An hourly workflow lists the
  bucket with its own key and opens an issue when a base backup or the WAL is late, or a key ends.
  It does not ask the cluster, so it also sees a cluster that is gone or lies.
- **A restore keeps devices away**: no service, sync or PowerSync pods and no public sign-in while
  `global.backups.restore` is set.
- **Bring-up never starts empty by accident**: `scaleway-up.sh` refuses to create a database over
  backups without a restore or a confirmation.

The steps are in [operations/backups.md](../operations/backups.md).

## Consequences

- A leaked storage key reads nothing. It gives the names of the files, and lets its holder add or
  overwrite files in one database's path, not destroy them: what it overwrites stays as an old
  version for 7 or 14 days, long enough to notice and get it back. The Scaleway owner account can
  still delete everything.
- A leak of the cluster's Secrets or of the GitHub environment still gives everything: both hold the
  storage keys and the encryption keys. Recovering then means new keys and replacing the sign-in data
  (runbook, "After a leak").
- The provider sees the key and the data while it handles each request: this protects against a
  leaked storage key and against files read where they are stored, not against the provider.
- **Without an encryption key its database's backups cannot be read by anybody.**
- Scaleway's bucket policy cannot require the encryption. `first-backup` and `restored` count a
  backup only when it opens with the key and not without one.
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

- **The plugin's `encryption` setting** (the provider encrypts with a key it keeps): a leaked
  storage key would still read the files.
- **One cluster for both databases:** `D-40` keeps them apart, and one could not be restored or lost
  without the other.
- **`pg_dump` on a timer:** no point-in-time restore, a thin margin on 1 hour, and an own image.
- **Volume snapshots:** tied to the provider and the cluster, against `NFR-ARC-2`.
- **Retention applied by the plugin:** needs a key that can delete the backups.
- **The bucket in the cluster's own project:** its key would be one permission change from the
  backups.
