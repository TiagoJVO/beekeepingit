# Database backups and restore

For the app database (`NFR-DR-1`, `D-40`,
[ADR-0028](../adr/0028-database-backups-to-object-storage.md)). Aim: at most 1 hour of server data
lost, and back in service within 4 hours of the alert. Backups are **off** unless gitops turns them
on. Authentik's database is not backed up yet (`#92`).

What an environment keeps: its Scaleway project and bucket, both `beekeepingit-backups-<env>`, with
a full backup every night and the database's WAL about every 5 minutes, for 7 days (staging) or 14
(prod). Data on a device is not backed up: it reaches the server by sync.

Below, `<env>` is `staging` or `prod`, `<ns>` is `beekeepingit-<env>`, and "gitops" is
`apps/<env>/beekeepingit-helmrelease.yaml` in `beekeepingit-gitops`, under `spec.values.global`.

## The folder

`backups.folder` names the place in the bucket the database writes to. It is used **once**: take the
next number for a new database (restore, rebuild) **and every time backups are switched on**.
Nothing in the database catches a reused folder, and reusing one can spoil what is in it.

## Set up an environment, once

1. With your own Scaleway key and `gh` signed in: `infra/cluster/scw-backup-setup.sh <env>`. It
   ends by saying that the key can write and cannot delete.
2. Run `cluster-ops` `up`. It installs the plugin and writes the cluster's Secret.
3. Make the database volume at least 10Gi in gitops (`postgres.storageSize: 10Gi` under
   `spec.values`) and wait for Flux. A volume cannot be made smaller again.

## Switch on

Both changes of the switch restart the database: about a minute without the API. Do it off-hours.

1. `infra/cluster/scw-backup-switch.sh <env> check <folder>`. Go on only if it says `ok`.
2. In gitops set `backups: {enabled: true, folder: "<folder>"}` and merge.
3. `infra/cluster/scw-backup-switch.sh <env> first-backup`. Until it says `completed`, nothing can
   be restored.
4. The first time, also remove the hold on the Postgres image in `renovate.json` (`#996`).

Nothing watches the backups yet (`#1024`). Look now and then:

```bash
kubectl -n <ns> get backups.postgresql.cnpg.io
kubectl -n <ns> exec beekeepingit-postgres-1 -c postgres -- \
  psql -U postgres -c 'SELECT last_archived_time, last_failed_time FROM pg_stat_archiver'
```

A failing archive keeps the WAL on the volume until it is full, and then the database stops.

While an environment is paused (`scale-down`) nothing is backed up, and pausing takes no last full
backup.

## Switch off

In gitops set `backups.enabled: false`, keep `folder`, and merge. Nothing needs deleting: the files
expire. So **after 7 days (staging) or 14 (prod) no backup is left**, and a day later the files are
gone too.

## Restore

The clock starts at the alert. Before a restore with real users, the app on their devices must hold
the fix for `#990` (`#1015`): without it, a server that is unavailable can make a device erase its
unsent work.

**Choose the time** (`targetTime`, UTC, like `2026-01-02T03:04:05Z`): just before the damage, and in
any case at least 5 minutes before the newest file in `<env>/app/<folder>/wals` (Scaleway console,
project `beekeepingit-backups-<env>`). A time with no commit after it makes the restore fail.

**The change.** In gitops, with a `folder` never used before:

```yaml
backups:
  enabled: true
  folder: "2" # new: the restored database writes here
  restore:
    from: "1" # the folder to read
    targetTime: "2026-01-02T03:04:05Z"
```

While `restore` is set, the services, `sync` and PowerSync have no pods, the sign-in host has no
public route and the grants and migration Jobs do not run.

**If the cluster is gone:**

1. Merge the change **first**.
2. Run `cluster-ops` `up`. It refuses a `folder` that is already used.

**If the cluster is still there:**

1. `infra/cluster/scw-backup-switch.sh <env> check <new folder>`
2. `flux suspend hr beekeepingit -n flux-system`
3. Delete the database. **This destroys it**, so be sure of the folder and time:
   `kubectl -n <ns> delete clusters.postgresql.cnpg.io beekeepingit-postgres`
4. Check it is gone:
   `kubectl -n <ns> get pods,pvc -l cnpg.io/cluster=beekeepingit-postgres` shows nothing.
5. Merge the change, then `flux resume hr beekeepingit -n flux-system`.

**Then, in both cases:**

1. Wait until the database is ready and its new folder has a `completed` backup:
   `kubectl -n <ns> get clusters.postgresql.cnpg.io,backups.postgresql.cnpg.io`. If the restore
   fails, correct the change and take another new `folder`.
2. Check the data: the newest records you expect are there.
3. Make accounts and people agree (below).
4. Remove `restore` from gitops (keep `enabled` and `folder`) and merge. The grants and migration
   Jobs run, the services and sign-in come back, and devices send what they had kept.
5. Tell the users which period is lost.

## Accounts and people after a restore

A person in the app database is tied to their Authentik account only by `oidc_sub`, the account's
`upn`. Authentik was not restored to the same time (and after a lost cluster it is new and empty).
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
admin and the platform operator, and redo any deactivation or erasure made after `targetTime`.

## Rehearsal

`backup-drill.yml` backs up and restores on a throwaway cluster every week, with or without a
switched-on environment. It does not try Scaleway, Authentik or the size of real data.
