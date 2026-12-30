# Maintenance

What has to happen again and again, what runs it, and what to do when an issue arrives (`#997`,
`#540`, `D-39`, [ADR-0027](../adr/0027-maintenance-through-github-issues.md)). Nothing here depends
on somebody remembering: it runs in GitHub and reaches the owner as an assigned issue.

## What is watched

One person, the repository owner, does or approves everything here. **Who** says what starts the
work. Dates that only a live system knows are looked up as the linked section says.

### What expires

| What                                                                            | Who                | How often                                               | How we notice                                                              | What to do                                                                                                                                                |
| ------------------------------------------------------------------------------- | ------------------ | ------------------------------------------------------- | -------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------- |
| TLS certificates                                                                | cert-manager       | When a third of the lifetime is left                    | [`maintenance.yml`][maintenance], daily: one issue per environment         | [Steps](#a-certificate-or-a-site-fails)                                                                                                                   |
| Domain `melargil.pt`                                                            | Owner              | The date in [the table][table]                          | `maintenance.yml`: an issue 30 days before                                 | [Steps](#renew-the-domain)                                                                                                                                |
| DNSSEC record at the registrar                                                  | Owner              | When the DNS provider or its key moves                  | `maintenance.yml`: the sites do not answer                                 | [Steps](#a-certificate-or-a-site-fails)                                                                                                                   |
| Email key                                                                       | Owner              | Yearly                                                  | [`email-check.yml`][email], daily: an issue 30 days before                 | [Steps](../../infra/README.md#replace-the-key)                                                                                                            |
| Token for the release pull request                                              | Owner              | Yearly                                                  | `maintenance.yml`, daily: an issue 30 days before                          | [Steps](#replace-keys-and-passwords)                                                                                                                      |
| Token of the gitops repository (`DEPLOY_NOTIFY_TOKEN`)                          | Owner              | Yearly                                                  | `maintenance.yml`: an issue when `deploy-token.yml` there fails            | [Steps](#replace-keys-and-passwords)                                                                                                                      |
| Other keys, tokens and passwords we store                                       | Owner              | Yearly                                                  | `maintenance.yml`: an issue when due; before that, only what they do fails | [Steps](#replace-keys-and-passwords)                                                                                                                      |
| Sync token's signing key                                                        | The `sync` service | A new one at every start                                | Nothing to notice: devices ask for a new token                             | Nothing                                                                                                                                                   |
| Authentik's signing key, and the passwords and certificates made in the cluster | Owner              | Only after a leak                                       | Not watched                                                                | [Accounts and keys](backups.md#after-a-leak), [passwords](backups.md#replace-the-clusters-passwords), [certificates](backups.md#replace-the-certificates) |
| Storage keys of the database backups, once there are some                       | Owner              | Every 400 days                                          | [`backup-watch.yml`][watch], hourly: an issue 30 days before               | [Steps](backups.md#replace-the-key)                                                                                                                       |
| Agreements on personal data                                                     | Owner              | Every 3 months, and when a supplier is added or changes | `maintenance.yml`: an issue when due                                       | [Steps](#agreements-on-personal-data)                                                                                                                     |

### What must be updated

| What                                                       | Who                             | How often                                             | How we notice                                                        | What to do                                                        |
| ---------------------------------------------------------- | ------------------------------- | ----------------------------------------------------- | -------------------------------------------------------------------- | ----------------------------------------------------------------- |
| Security fixes in the images that run                      | Owner                           | Critical in 7 days, high in 30 (`D-39`)               | [`image-rescan.yml`][rescan], weekly: one issue with deadlines       | [Steps](#a-fix-with-a-deadline)                                   |
| Libraries, languages, tools, base images, charts           | [Dependabot and Renovate][bots] | [Weekly or monthly][bots]                             | Pull requests; a monthly issue to merge them                         | [Steps](#merge-the-updates)                                       |
| Authentik                                                  | Owner                           | Monthly                                               | `image-rescan.yml`; Renovate pull requests in gitops                 | [Steps](../../infra/README.md#updating-authentik-1003)            |
| CloudNativePG and its backup plugin, cert-manager, Traefik | Renovate                        | Monthly; the CloudNativePG operator held until `#890` | Pull requests                                                        | [Merge](#merge-the-updates), [failed](#a-failed-operator-upgrade) |
| Flux                                                       | Renovate                        | Monthly                                               | Pull requests; `image-rescan.yml` scans its controllers              | [Merge](#merge-the-updates), [failed](#a-failed-operator-upgrade) |
| Kubernetes                                                 | Owner                           | Every 3 months                                        | `maintenance.yml`: an issue when due                                 | [Steps](#update-kubernetes)                                       |
| Postgres, same major version                               | Renovate                        | Weekly                                                | Pull requests; the PostGIS extension follows the image (`#1034`)     | [Steps](#merge-the-updates)                                       |
| Postgres, new major version                                | Renovate                        | Before the running one loses support                  | A pull request, which `task lint` fails until the steps are followed | [Steps](#move-postgres-to-a-new-major-version)                    |

### What must be checked

| What                                                                 | Who                                        | How often                                                                               | How we notice                                                             | What to do                                           |
| -------------------------------------------------------------------- | ------------------------------------------ | --------------------------------------------------------------------------------------- | ------------------------------------------------------------------------- | ---------------------------------------------------- |
| Backups run                                                          | CloudNativePG, once switched on            | Nightly, and the WAL all day                                                            | [`backup-watch.yml`][watch], hourly: one issue per environment            | [Steps](backups.md#when-the-watch-reports-a-problem) |
| A backup can be restored                                             | [`backup-drill.yml`][drill]                | Weekly, on a throwaway cluster                                                          | `maintenance.yml`, daily: an issue when it fails or stops                 | [Steps](#a-weekly-check-fails-or-is-off)             |
| The MinIO image can still be downloaded                              | `minio-image.yml` in `beekeepingit-gitops` | Weekly                                                                                  | `maintenance.yml`, daily: an issue when it fails or stops                 | [Steps](#a-weekly-check-fails-or-is-off)             |
| Restore of a real one                                                | Owner                                      | Once before production; then every 3 months, and before a new major version of Postgres | `#993`; then `maintenance.yml`: an issue when due                         | [Steps](#restore-a-real-backup)                      |
| Email reputation                                                     | Owner                                      | Every 3 months                                                                          | `maintenance.yml`: an issue when due; Scaleway also mails bounces         | [Steps](#email-reputation)                           |
| Deleted organizations are erased, and PowerSync's old copies cleared | Two CronJobs in the cluster                | Nightly                                                                                 | `maintenance.yml`, daily: an issue per environment when late for 36 hours | [Steps](#a-nightly-job-is-late)                      |

[maintenance]: ../../.github/workflows/maintenance.yml
[table]: ../../.github/maintenance.json
[email]: ../../.github/workflows/email-check.yml
[rescan]: ../../.github/workflows/image-rescan.yml
[drill]: ../../.github/workflows/backup-drill.yml
[watch]: ../../.github/workflows/backup-watch.yml
[bots]: ../development/tooling.md#dependency-updates

### How it reaches the owner

**Issues.** For a task with a date, close the issue when the work is done: the next one is due one
interval after that day. A task with a fixed date comes back until the date in the table changes.
The other issues close by themselves when the check is good again. Every issue gets one comment when
it is still open 14 days after it was opened.

**A paused cluster is not checked.** It is paused when its latest `cluster-ops` run is `scale-down`
or `down` and succeeded. Prod is skipped while its hosts in gitops end in `.example`. A cluster paused or
started from a workstation is not seen.

**Not watched yet** (known gaps):

- Nothing outside GitHub notices if the daily run itself stops (`#993`).
- Nothing outside GitHub starts the backup watch on time, so it can warn hours late (`#993`).
- What Scaleway runs in the cluster is not scanned.
- Metrics and logs are kept in no environment that runs all the time (`#610`).
- What the tables above call "not watched".
- PowerSync replication stopping without a failing probe
  ([powersync-service#1003](https://github.com/powersync-ja/powersync-service/issues/1003)), or a
  copy that is stuck. By hand
  [after a config release](../../infra/README.md#changing-what-devices-download-1056), and
  [what to do](#powersync-stopped-replicating).

**Before production** the list of what must be in place, and done at least once, is `#993`. Until it
is closed, a release without `-rc` fails ([ADR-0018](../adr/0018-release-triggered-deploy-pipeline.md)).

## A fix with a deadline

The issue of the image scan says what to update and by when. Do not wait for the monthly update:

1. Merge the fix. MinIO is fixed by a pull request in gitops and what `scw-cluster-prereqs.sh` pins
   by `cluster-ops` `up` (Flux: the version in `mise.toml`), both without a release. Authentik has
   [its own steps](../../infra/README.md#updating-authentik-1003).
2. For the rest, publish a release: there is no faster path, and the scan inside it blocks an image
   that still has the problem. First an `-rc` for staging
   ([steps](../../.claude/skills/deploy-and-operate/SKILL.md)), then the same commit without `-rc`
   for production, which the owner approves (`D-27`).
3. If `main` holds something that must not go out yet, make a branch at the tag that runs, put only
   the fix on it, push it and publish the release from that commit (`gh release create --target`).
4. Run **image-rescan**: the issue closes itself.

## A third-party image is vulnerable

What runs is scanned, and where it has findings, the newest version of the same image too (for
Postgres and PostGIS, the newest of the same major). A finding gets a deadline only if that newest
version no longer has it. The issue has one line per image to move; the run summary lists each
finding. Move the version where it is pinned: the chart values here, the cluster script, `mise.toml`
(Flux), or `beekeepingit-gitops`. Everything else is listed as waiting for the vendor, end-of-life
systems with nothing newer included. The CloudNativePG operator is listed as held until `#890`, with
no deadline. Moving the database image restarts the database once. When a hold ends, remove it from
`HOLDS` in `scripts/image-rescan.py`. The backup plugin is scanned also while backups are off and it
is not installed.

## Merge the updates

Merge or close the open pull requests of the update bots, in this repository and in
`beekeepingit-gitops`. Dependabot pauses after about 90 days without that. A merge changes no
environment: our images and chart need a release, and what `scw-cluster-prereqs.sh` pins needs
`cluster-ops` `up`.

An Authentik update starts with the pull request in this repository, one feature line at a time; the
gitops version then goes into the release's promotion pull request.

A newer database image can bring a newer PostGIS. CloudNativePG then updates the extension of the app
database by itself (the chart's `Database` resource, `#1034`). Going back to an older image leaves
the extension at the newer version: the `Database` then says `APPLIED` `false` and `helm test` fails
until the image is newer again, but the data is untouched.

## Update Kubernetes

Look up the version of the cluster (`scw k8s cluster list name=beekeepingit-<env> region=fr-par`)
and check it against
[Scaleway's supported versions](https://www.scaleway.com/en/docs/kubernetes/reference-content/version-support-policy/).
Upgrade one minor version at a time in the Scaleway console: the control plane first, then the node
pool. Then check the sites and run **Email check**.

## Email reputation

In the Scaleway console, open Transactional Email and look at the sending domain: bounce rate,
reputation score and blocked addresses. See [When email fails](../../infra/README.md#when-email-fails).

## Restore a real backup

`backup-drill.yml` proves the mechanism every week, on a throwaway cluster with made-up data. This
one restores a backup kept at Scaleway into a real environment. It uses staging's backup, so it does
not prove that production's own is good.

Do it on **staging**, with backups on. Restoring destroys the running databases of that environment
and loses what came after the chosen time, so the owner confirms it right before. Follow
[Restore](backups.md#restore) and note how long it takes: the goal is 4 hours (`D-40`). Then sign in,
and check that the data of the chosen time is there. Before the restore, check that your copies of the
[encryption keys](backups.md#the-encryption-keys), put back from the password manager, open the
backups: `scw-backup-setup.sh staging key-check <folder>`. Write the time and what went wrong in the
issue before closing it.

If backups are off everywhere, there is nothing to restore: close the issue with a comment that says
so. If only staging's are off, [switch them on](backups.md#switch-on) first.

## Agreements on personal data

For each supplier that handles personal data for us, check that the agreement is still valid, that
the data still stays where it says, and that its list of sub-processors holds nothing new that
matters. Today these are Scaleway (servers, email, backups), Cloudflare (DNS) and Google (sign-in
with Google). The map suppliers, Esri (in the US) and OpenStreetMap, get each user's IP address and
the area they look at (`D-36`). There is no agreement with them on record: check their terms, and
that the privacy policy names them. Do the same at once when a supplier is added or changes what it
does for us. A supplier that changes also changes the privacy policy (`#487`).

## Replace keys and passwords

Once a year, and at once if one may have leaked. Create the new one, store it, check it, then delete
the old one.

| What                                                         | Where it is stored                                                           | How to check it                                                     |
| ------------------------------------------------------------ | ---------------------------------------------------------------------------- | ------------------------------------------------------------------- |
| Email key                                                    | `staging-gate`, see [Replace the key](../../infra/README.md#replace-the-key) | **Email check**                                                     |
| Scaleway API key, Cloudflare token                           | gate environments, see below                                                 | `cluster-ops` `up`                                                  |
| Google client secret                                         | gate environments                                                            | `cluster-ops` `up`, then sign in                                    |
| Platform operator, and `akadmin` if you changed its password | [Authentik](../../infra/README.md#the-platform-operator-account-899)         | Sign in, with the second step                                       |
| Backup storage keys, once there are some                     | gate environments, see [Replace the key](backups.md#replace-the-key)         | `cluster-ops` `up`                                                  |
| `GITOPS_PR_TOKEN`                                            | this repository's secrets                                                    | Run **maintenance**                                                 |
| `DEPLOY_NOTIFY_TOKEN`                                        | `beekeepingit-gitops` secrets                                                | Run `deploy-token.yml` there; the next release records a deployment |

A token is a fine-grained one, limited to one repository
([ADR-0018](../adr/0018-release-triggered-deploy-pipeline.md)).

## Renew the domain

Renew `melargil.pt` at its registrar, or confirm that it renews by itself. Check the new date at
[whois.dns.pt](https://whois.dns.pt) and write it in `.github/maintenance.json`.

## A certificate or a site fails

The issue names the host and what is wrong. cert-manager renews when a third of the lifetime is left,
so a certificate with a quarter or less left has failed to renew.

- **No DNS record.** Run `cluster-ops` `up` or `scale-up`; it writes the records
  ([DNS records](../../infra/README.md#dns-records-on-teardown-614)). If the environment is meant to
  be off, pause it with `cluster-ops` `scale-down`.
- **DNS did not answer.** If the records are right in Cloudflare, look for an old DNSSEC record at the
  registrar: the header of [`scaleway-up.sh`](../../infra/cluster/scaleway-up.sh) says how to see it
  and what to change.
- **Certificate.** Find the failing order, then read its reason:

  ```sh
  kubectl get certificate,order,challenge -A
  kubectl -n <namespace> describe challenge <name>
  ```

  One host that fails HTTP-01 fails the whole order. After fixing the cause, delete the failed
  `order` so that cert-manager tries again. Let's Encrypt limits repeated failures: wait an hour.

- **No answer, or an error status.** `kubectl -n traefik get pods,svc`, then the pods of the
  namespace.
- **`/sync-stream`: PowerSync is down or not ready.** Devices neither send nor receive; their changes
  wait on them. Read the pod and its log
  (`kubectl -n <ns> logs deployment/beekeepingit-powersync --tail=100`), then
  [PowerSync stopped replicating](#powersync-stopped-replicating).

## PowerSync compaction

PowerSync keeps the operations it sends to devices in the database `powersync_storage`, and
self-hosted it never tidies them: the data of a deleted row stays there until `compact` runs
([Compacting buckets](https://docs.powersync.com/maintenance-ops/compacting-buckets)). The CronJob
`beekeepingit-powersync-compact` runs it at 03:30 UTC (`powersync.compact` in the chart), off during a
restore. To run it now:

```sh
kubectl -n <ns> create job compact-now --from=cronjob/beekeepingit-powersync-compact
kubectl -n <ns> logs -f job/compact-now -c compact
```

**A run that fails or stops running is [late](#a-nightly-job-is-late) after 36 hours.** Look:

```sh
kubectl -n <ns> get cronjob beekeepingit-powersync-compact   # LAST SCHEDULE
kubectl -n <ns> get jobs                                     # a failed run stays, the last three
kubectl -n <ns> logs job/<name> -c compact
```

A run can also succeed and leave data behind:

- **PowerSync is still copying** (a new sync config, a new replication slot). The log says
  `Skipping compacting`, then `Successfully compacted storage` all the same. The next night covers it.
  With no copy at all, it does nothing and says nothing.
- **A bucket with more rows than it can track.** It skips the least recently changed ones without a
  word: some 700,000 rows of one organization fit. Raise `powersync.compact.maxOldSpaceMb`, with the
  memory limit.

What `compact` does not remove: PowerSync's own copy of every row that is still in its table. A row
deleted in the app stays in its table as a tombstone, so that copy stays until the row is removed
from the database. The database also frees the old bytes only later (vacuum, WAL, and backups until
they expire).

## PowerSync stopped replicating

PowerSync reads the database's changes through a replication slot, and Postgres keeps the WAL that
the slot has not read. It keeps at most `max_slot_wal_keep_size`: 40% of the database volume, 512MB
at least (the `postgres` chart). That protects a volume of 10Gi or more. A slot further behind is
`lost` at the next checkpoint. The limit does not cover WAL that waits for a failing backup.

The daily check sees only that PowerSync is down. Its probe stays good when replication has stopped,
so the first sign can be that nothing new reaches the devices. Look at the slots and at PowerSync's
copies:

```sh
kubectl -n <ns> exec beekeepingit-postgres-1 -c postgres -- psql -U postgres -c \
  'SELECT slot_name, active, wal_status, pg_size_pretty(pg_current_wal_lsn() - restart_lsn)
   FROM pg_replication_slots'
kubectl -n <ns> exec beekeepingit-postgres-1 -c postgres -- psql -U postgres -d powersync_storage -c \
  'SELECT slot_name, state, snapshot_done FROM powersync.sync_rules ORDER BY id'
```

- **A slot is `lost` and PowerSync had finished its copy.** It heals by itself: its log says
  `PSYNC_S1146`, it copies everything again into a new slot and serves the old data meanwhile. Every
  device then downloads everything once. Check after some minutes that one slot is left, `active`.
- **A slot is `lost` and its copy is `PROCESSING`, `snapshot_done` `f`.** The copy is stuck, and a
  restart does not help. Drop that slot, and PowerSync starts again:

  ```sh
  kubectl -n <ns> exec beekeepingit-postgres-1 -c postgres -- psql -U postgres -c \
    "SELECT pg_drop_replication_slot('<slot_name>')"
  ```

  If it is lost again, the copy writes more WAL than the limit: give the database a bigger volume
  (`postgres.storageSize`), and the limit grows with it.

- **No slot is `lost` and nothing new arrives.** Restart it:
  `kubectl -n <ns> rollout restart deployment/beekeepingit-powersync`.

## A weekly check fails or is off

The issue covers `backup-drill.yml` here, or `minio-image.yml` or `deploy-token.yml` in
`beekeepingit-gitops`. It opens when the check is switched off, has not run for more than 10 days, or
its last run did not pass. Only scheduled runs and runs started by hand count. Open the workflow from
the issue.

- **Switched off.** Enable it on its page in the Actions tab.
- **Backup drill.** Fix the cause, then **Run workflow**.
- **MinIO image check.** It cannot be started by hand. If the cause was outside the repository, rerun
  the failed run. Otherwise fix it: the issue closes after the next Monday run.
- **Deploy token check.** The run says why. Replace `DEPLOY_NOTIFY_TOKEN`
  ([steps](#replace-keys-and-passwords)) unless GitHub did not answer, then **Run workflow**.

## A nightly job is late

The answer of `/v1/organizations/purge-status` is `overdue` while a deleted organization has waited
more than 36 hours to be erased, or while `organization-purge` (the erasure, `#506`) or PowerSync's
compaction has not finished for as long. It names neither: look in the cluster. A paused cluster is
not asked, nor one that `cluster-ops` started that day.

```sh
kubectl -n <namespace> get cronjobs,jobs
kubectl -n <namespace> logs job/<job> --all-containers --prefix
```

The erasure's pod runs one container per service, in sequence: the first that failed is the cause,
and the orders stay until a run succeeds. After the repair, run it now rather than wait for the
night:

```sh
kubectl -n <namespace> create job purge-now --from=cronjob/organization-purge
```

**A paused environment misses its night.** `cluster-ops` `scale-up` therefore runs both jobs once the
release answers: a Job from `organization-purge`, then one from the compaction CronJob. It starts
neither while the CronJobs are not there yet or are suspended, never fails the start because of them,
and says so in its log.

More than 20 deletions waiting: each run takes 20 and ends as failed until none are left.

**Deletions that nobody asked for** mean the `organizations` service may be compromised. Stop the
erasure before looking further, in this order: the release first, because the chart says
`suspend: false` and the next upgrade would resume the CronJob.

```sh
flux suspend hr beekeepingit -n flux-system
kubectl -n <namespace> patch cronjob organization-purge -p '{"spec":{"suspend":true}}'
```

Before resuming the release, remove the false rows from `organizations.pending_purges`. The
organizations they name have already lost their members and invitations, so they need a
[restore](backups.md#restore).

## The backup watch does not run

[`backup-watch.yml`](../../.github/workflows/backup-watch.yml) completed no scheduled run since
yesterday (a cancelled one, or one that never started, does not count), or is switched off. Until it runs, late backups go unnoticed. Enable it in the Actions tab
if it is off, and run it by hand to see whether it passes. A run by hand does not close the issue:
only a scheduled one does.

## An expired Scaleway or Cloudflare key

`cluster-ops` fails with an authentication error. The running environment keeps serving; pausing,
resuming and DNS updates stop.

1. Create the new key: in Scaleway, an IAM API key; in Cloudflare, an API token that can edit the
   DNS of the one zone.
2. `gh secret set SCW_ACCESS_KEY --env staging-gate`, and the same for `SCW_SECRET_KEY` or
   `CF_API_TOKEN`. Repeat for `production-gate` if prod uses it.
3. Run `cluster-ops` `up` and check that it succeeds. Then delete the old key.

## A failed operator upgrade

The operators are CloudNativePG (`cnpg-operator` in `cnpg-system`), its backup plugin
(`plugin-barman-cloud`, same namespace), Traefik (`traefik`) and cert-manager (`cert-manager`),
installed by
[`scw-cluster-prereqs.sh`](../../infra/cluster/scw-cluster-prereqs.sh).

```sh
helm history <release> -n <namespace>
helm rollback <release> <revision> -n <namespace>
```

Then put the old version back in the script, or the next `up` installs the new one again. A rollback
takes the custom resource definitions back too, except Traefik's: Helm installs those once and never
changes them. Do not raise CloudNativePG without reading `#890`.

Flux is not a Helm release: put the old version back in `mise.toml` and run `cluster-ops` `up`.

## Move Postgres to a new major version

**Never done yet**, so rehearse it first on a local cluster that holds data, then on staging.
CloudNativePG does it in place when the image changes ([its
guide](https://cloudnative-pg.io/documentation/current/postgres_upgrades/)). Where Authentik has
[its own database](backups.md#authentiks-own-database), both use the same image, so sign-in and the
API stop together. Elsewhere these steps move only the app's database: leave out `authentik-db`. The
end of support is on [postgresql.org](https://www.postgresql.org/support/versioning/).

1. [Restore a real backup](#restore-a-real-backup), if backups are on. Check that PowerSync,
   Authentik and the pinned operator support the new version, and that there is a PostGIS image for
   it on the same system (`trixie`, the end of the tag).
2. Change `image` in `infra/helm/beekeepingit/values.yaml` and in its `charts/postgres/values.yaml`,
   and `major` in `scripts/check-postgres-major.sh`, and publish a release.
3. With backups on, take a full one of both databases
   (`mise exec -- infra/cluster/scw-backup-switch.sh <env> first-backup`), and put the next
   unused [folder](backups.md#the-folder) in the promotion pull request: the old backups and the new
   database do not go together. With backups off, take a `pg_dump` of each database.
4. The upgrade stops with an error if PowerSync's replication slot is behind. Just before merging,
   compare the two positions; they must be almost equal. No slot may be `lost` either: the upgrade
   refuses it, so [drop it](#powersync-stopped-replicating).

   ```sh
   kubectl -n <ns> exec beekeepingit-postgres-1 -c postgres -- psql -U postgres -c \
     'SELECT slot_name, wal_status, confirmed_flush_lsn, pg_current_wal_lsn()
      FROM pg_replication_slots'
   ```

5. Merge the promotion pull request and wait until both are healthy:
   `kubectl -n <ns> get clusters.postgresql.cnpg.io`. If the release failed because its Jobs found no
   database: `flux reconcile helmrelease beekeepingit -n flux-system --force`.
6. Check that the PostGIS extension followed the image (`APPLIED` is `true`), then update the
   statistics of `beekeepingit-postgres-1` and `authentik-db-1`:

   ```sh
   kubectl -n <ns> get databases.postgresql.cnpg.io
   kubectl -n <ns> exec <pod> -c postgres -- vacuumdb -U postgres --all --analyze-only
   ```

7. With backups on, run `first-backup` again: until it is done, the new databases cannot be restored.
   Then check sign-in, and that a change on one device reaches another.

**If the upgrade fails**, the data of that database is untouched. If none was upgraded, put the old
image back (revert the promotion pull request; with backups on, with one more unused folder, then run
`first-backup` again), and CloudNativePG starts the old version again. If only one was upgraded, do
not put the image back, because that one cannot go back: fix the cause of the other.

**After it has worked** there is no way back but, with backups on, a [restore](backups.md#restore)
with the old image or, with backups off, new databases filled from the `pg_dump`s. Both destroy the
running databases and lose what came after.

## The check is broken

The issue lists what could not be checked. Open the latest
[maintenance run](../../.github/workflows/maintenance.yml) in the Actions tab and fix the cause.
Run it again from the Actions tab: the issue closes itself.
