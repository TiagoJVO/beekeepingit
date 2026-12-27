# Database backups and restore

For the app database and Authentik's (`NFR-DR-1`, `D-40`,
[ADR-0028](../adr/0028-database-backups-to-object-storage.md)). Aim: at most 1 hour of server data
lost, and back in service within 4 hours of the alert. Backups are **off** unless gitops turns them
on.

| Database              | CNPG `Cluster`          | Path in the bucket         |
| --------------------- | ----------------------- | -------------------------- |
| App (and PowerSync's) | `beekeepingit-postgres` | `<env>/app/<folder>`       |
| Authentik's           | `authentik-db`          | `<env>/authentik/<folder>` |

Each has a backup of its own; one switch, folder name and restore time cover both.

What an environment keeps: its Scaleway project and bucket, both `beekeepingit-backups-<env>`, with
a full backup of each database every night and its WAL about every 5 minutes, for 7 days (staging)
or 14 (prod). Data on a device is not backed up: it reaches the server by sync. Authentik's secret
key is not in it either: a rebuilt cluster makes a new one, which only signs everyone out.

Commands run in WSL (bash) from the repository root; start the scripts with `mise exec --`, which
gives them the pinned tools. Below, `<env>` is `staging` or `prod`, `<ns>` is `beekeepingit-<env>`, and "gitops" is
`apps/<env>/beekeepingit-helmrelease.yaml` in `beekeepingit-gitops`, under `spec.values.global`.

## Authentik's own database

`global.authentikCnpgCluster: true` puts Authentik on the `authentik-db` cluster; without it,
Authentik uses the Postgres bundled with its Helm chart, which **has no backup**. Turn it on only
where Authentik's database is new (a new or wiped environment), in one gitops change:

- `spec.values.global.authentikCnpgCluster: true` in the `beekeepingit` release;
- `spec.values.postgresql.enabled: false` in the `authentik` release;
- `spec.values.postgres.authentikDatabase.storageSize: 10Gi` in the `beekeepingit` release.

Nothing is copied from the bundled database: on a running environment every account would seem gone.

## The folder

`backups.folder` names the place in the bucket the database writes to. It is used **once**: take the
next number for a new database (restore, rebuild) **and every time backups are switched on**.
Nothing in the database catches a reused folder, and reusing one can spoil what is in it.

## Set up an environment, once

1. With your own Scaleway key (`scw init`) and `gh` signed in:
   `mise exec -- infra/cluster/scw-backup-setup.sh <env>`. It ends by saying that the key can write
   and cannot delete.
2. Run `cluster-ops` `up`. With the key set, it installs the plugin and writes the cluster's Secret.
3. Make both database volumes at least 10Gi in gitops (`postgres.storageSize` and
   `postgres.authentikDatabase.storageSize` under `spec.values`) and wait for Flux. A volume cannot
   be made smaller again.

## Switch on

Both changes of the switch restart the databases: about a minute without sign-in and API. Do it
off-hours.

1. `mise exec -- infra/cluster/scw-backup-switch.sh <env> check <folder>`. Go on only if it says `ok`.
2. In gitops set `backups: {enabled: true, folder: "<folder>"}` and merge.
3. `mise exec -- infra/cluster/scw-backup-switch.sh <env> first-backup`. Until it says `completed` for both
   `beekeepingit-postgres` and `authentik-db`, they cannot be restored.
4. The first time, also remove the hold on the Postgres image in `renovate.json` (`#996`).

Nothing watches the backups yet (`#1024`). Look now and then:

```bash
kubectl -n <ns> get backups.postgresql.cnpg.io
for pod in beekeepingit-postgres-1 authentik-db-1; do
  kubectl -n <ns> exec "$pod" -c postgres -- \
    psql -U postgres -c 'SELECT last_archived_time, last_failed_time FROM pg_stat_archiver'
done
```

A failing archive keeps the WAL on the volume until it is full, and then that database stops.

While an environment is paused (`scale-down`) nothing is backed up, and pausing takes no last full
backup.

## Switch off

In gitops set `backups.enabled: false`, keep `folder`, and merge. Nothing needs deleting: the files
expire. So **after 7 days (staging) or 14 (prod) no backup is left to restore from**. Their old
versions stay as long again, so the files are gone after 14 days (staging) or 28 (prod).

## Replace the key

In this order, or the database is left with a key that no longer works:

1. Delete one of the two secrets (`gh secret delete BACKUP_ACCESS_KEY --env <env>-gate`;
   `production-gate` for prod), then run the setup script again. It makes a new key.
2. Run `cluster-ops` `up`, which puts the new key into the cluster.
3. Delete the old key in the Scaleway console (IAM application `beekeepingit-backups-<env>`).

After a leak, the files the old key overwrote are old versions in the bucket for 7 or 14 days: get
them back with your own key before then.

## Restore

The clock starts at the alert. Before a restore with real users, the app on their devices must hold
the fix for `#990` (`#1015`): without it, a server that is unavailable can make a device erase its
unsent work.

### Reach the cluster

`kubectl` and `flux` need the kubeconfig, again after every rebuild:

```bash
mise exec -- scw k8s cluster list name=beekeepingit-<env> region=fr-par
mise exec -- scw k8s kubeconfig install <cluster id> region=fr-par
kubectl config current-context # go on only if it names beekeepingit-<env>
```

### Choose the time

**Both databases are restored, to the same `targetTime`**, also when only one is damaged: accounts
and people have to agree. It is in UTC, like `2026-01-02T03:04:05Z`: just before the damage, and in
any case at least **10 minutes** before the newest file of **both** `<env>/app/<from>/wals` and
`<env>/authentik/<from>/wals` (Scaleway console, project `beekeepingit-backups-<env>`), where
`<from>` is the folder the databases wrote to. So the one that stopped being archived first sets the
limit, and the other loses that much too. A time with no commit after it makes the restore fail.

**Before anything is destroyed**, each database must have a base backup that ended before
`targetTime`:

- in the console, `<env>/app/<from>/base/` and `<env>/authentik/<from>/base/` each hold a backup
  (named by its start time) with a `backup.info`, well before `targetTime`;
- with the cluster alive, also this shows one of each of folder `<from>` as `completed`, `ENDED`
  before `targetTime`:

  ```bash
  kubectl -n <ns> get backups.postgresql.cnpg.io \
    -o custom-columns=NAME:.metadata.name,CLUSTER:.spec.cluster.name,PHASE:.status.phase,ENDED:.status.stoppedAt
  ```

Without one, do not delete the databases: there is nothing to restore them from.

### The change

In gitops, with a `folder` never used before:

```yaml
backups:
  enabled: true
  folder: "2" # new: the restored databases write here
  restore:
    from: "1" # the folder to read
    targetTime: "2026-01-02T03:04:05Z"
```

While `restore` is set, the services, `sync` and PowerSync have no pods, the sign-in host has no
public route and the grants and migration Jobs do not run. Both databases are restored side by side.

### If the cluster is gone

1. Merge the change **first**.
2. Run `cluster-ops` `up`. It refuses a `folder` that is already used.
3. [Reach the cluster](#reach-the-cluster).

### If the cluster is still there

1. `mise exec -- infra/cluster/scw-backup-switch.sh <env> check <new folder>`
2. Do the check for a base backup above.
3. `flux suspend hr beekeepingit -n flux-system`
4. Delete the databases. **This destroys them**, so be sure of the folder and time:
   `kubectl -n <ns> delete clusters.postgresql.cnpg.io beekeepingit-postgres authentik-db`
5. Check they are gone:
   `kubectl -n <ns> get pods,pvc -l 'cnpg.io/cluster in (beekeepingit-postgres,authentik-db)'` shows
   nothing.
6. Merge the change, and have Flux take it in now:
   `flux reconcile kustomization beekeepingit-<env> -n flux-system --with-source`
7. Go on **only** when this shows `restore` and the new `folder`. Resuming with the old values can
   create an empty database that is open to devices:
   `kubectl -n flux-system get helmrelease beekeepingit -o jsonpath='{.spec.values.global.backups}'`
8. `flux resume hr beekeepingit -n flux-system`

### If the restore fails

CloudNativePG **does not try again**: the `Cluster` stays unrecoverable, and changing gitops does not
restart it. The logs of the recovery Job say why. Correct the change, give it another new `folder`,
and follow steps 3 to 8 (both databases, also when one of them was restored) of [the cluster that is still there](#if-the-cluster-is-still-there), also
when the restore started from a lost cluster.

### Then, in both cases

1. Wait until both databases are ready and each has a `completed` backup in the new folder:
   `kubectl -n <ns> get clusters.postgresql.cnpg.io,backups.postgresql.cnpg.io`
2. Restart Authentik, which kept running or started before its database was there:
   `kubectl -n <ns> rollout restart deploy/authentik-server deploy/authentik-worker`. If
   `flux get helmrelease authentik` shows it failed for having waited too long:
   `flux reconcile helmrelease authentik -n flux-system --force`
3. Check the data: the newest records and accounts you expect are there.
4. Make accounts and people agree (below).
5. Remove `restore` from gitops (keep `enabled` and `folder`) and merge. The grants and migration
   Jobs run, the services and sign-in come back, and devices send what they had kept.
6. Tell the users which period is lost.

## Accounts and people after a restore

A person in the app database is tied to their Authentik account only by `oidc_sub`, the account's
`upn`. Both databases were restored to `targetTime`, so they should differ in little or nothing;
each commits on its own, so a sign-up or change just before it can be in one only. Where Authentik
uses its bundled Postgres, it was not restored at all (and after a lost cluster it is new and empty).
Sign-in has no public route now, so reach Authentik with
`kubectl -n <ns> port-forward svc/authentik-server 9000:80`. Compare the two lists:

```bash
kubectl -n <ns> exec beekeepingit-postgres-1 -c postgres -- psql -U postgres -d beekeepingit \
  -c 'SELECT oidc_sub, email FROM identity.users ORDER BY 1'
kubectl -n <ns> exec deploy/authentik-server -- ak shell -c \
  "from authentik.core.models import User; [print(u.attributes['upn'], u.email) for u in User.objects.all() if u.attributes.get('upn')]"
```

- **In the app only:** create the Authentik account with that email and set its `upn` attribute to
  the `oidc_sub`; the person then sets a password by email. They must **not** sign up again: that
  gives a new `upn`, and their organization is left without them.
- **In Authentik only:** delete the account or invite the person again, before reopening.
- **Emails differ:** correct one side, or invitations reach the wrong address.

Then [end every session](../../infra/README.md#end-every-session-980), set new passwords for the
admin and the platform operator, and redo any deactivation or erasure made after `targetTime`. After
a lost cluster the passwords of these two in the cluster's Secrets are new ones that the restored
accounts do not have.

## Rehearsal

`backup-drill.yml` backs up and restores both databases on a throwaway cluster every week, with or
without a switched-on environment. It does not try Scaleway, a running Authentik on a restored
database or the size of real data.
