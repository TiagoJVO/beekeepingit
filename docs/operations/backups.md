# Database backups and restore

For the app database and Authentik's (`NFR-DR-1`, `D-40`,
[ADR-0028](../adr/0028-database-backups-to-object-storage.md)). Aim: at most 1 hour of server data
lost, and back in service within 4 hours of the alert. Backups are **off** unless gitops turns them
on.

| Database              | CNPG `Cluster`          | Path in the bucket         |
| --------------------- | ----------------------- | -------------------------- |
| App (and PowerSync's) | `beekeepingit-postgres` | `<env>/app/<folder>`       |
| Authentik's           | `authentik-db`          | `<env>/authentik/<folder>` |

Each has a backup of its own; one switch, folder name and restore time cover both. Each also has a
storage key and an [encryption key](#the-encryption-keys) of its own.

What an environment keeps: its Scaleway project and bucket, both `beekeepingit-backups-<env>`, with
a full backup of each database every night and its WAL about every 5 minutes, for 7 days (staging)
or 14 (prod). Data on a device is not backed up: it reaches the server by sync. Authentik's secret
key is not in it either: a rebuilt cluster makes a new one, which voids browsers' sign-in cookies
but not the restored refresh tokens, so it does **not** end every session.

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
The chart therefore refuses the value while the bundled volume (`data-authentik-postgresql-0`) is
there and `authentik-db` is not. Start from a new environment; a local cluster is made again with
`infra/cluster/dev-down.sh`, then `dev-up.sh`.

**Off is not the way back.** Turning the value off, or rolling back to a chart without it, leaves
`authentik-db` and its accounts in place (Helm does not delete it), but without its network rules it
stops working until the value is on again. **The old bundled volume must not come back into use:** it
holds the accounts, passwords and tokens as they were before the move, removed ones included. Delete
it (`kubectl -n <ns> delete pvc data-authentik-postgresql-0`) before turning the value off for any
reason. To drop `authentik-db` for good, delete its `Cluster` by hand.

## The folder

`backups.folder` names the place in the bucket the database writes to. It is used **once**: take the
next number for a new database (restore, rebuild) **and every time backups are switched on**.
Nothing in the database catches a reused folder, and reusing one can spoil what is in it.

## Set up an environment, once

1. With your own Scaleway key (`scw init`; a user's key, not an application's) and `gh` signed in:
   `mise exec -- infra/cluster/scw-backup-setup.sh <env>`. It makes the bucket and its policy, a
   storage key per database, which reaches that database's path only and cannot delete, the key of
   [the watch](#the-watch), which can only list, and an
   [encryption key](#the-encryption-keys) per database.

   **Then copy both files in `~/beekeepingit-backup-keys/` to your password manager.**

   If it stops because your own key is refused on the bucket, the bucket's policy no longer names
   you. The owner of the Scaleway organization can still remove the policy (not tried). Remove it,
   with the project's id in `<project id>`, and run the script again at once:

   ```bash
   printf 'user = "%s@%s:%s"\n' "$(scw config get access-key)" <project id> "$(scw config get secret-key)" |
     curl -sS -K - --aws-sigv4 aws:amz:fr-par:s3 -X DELETE \
       "https://s3.fr-par.scw.cloud/beekeepingit-backups-<env>?policy="
   ```

2. Run `cluster-ops` `up`. With the keys set, it installs the plugin and writes the cluster's two
   Secrets, `beekeepingit-backup-app` and `beekeepingit-backup-authentik`.
3. Make both database volumes at least 10Gi in gitops (`postgres.storageSize` and
   `postgres.authentikDatabase.storageSize` under `spec.values`) and wait for Flux. A volume cannot
   be made smaller again.

## The encryption keys

Scaleway encrypts each file with a key of ours as it arrives and does not keep the key (SSE-C).
**Without that key nobody can read the backups.** Each database has one, the same in every folder,
replaced only after a leak or a lost copy. It protects against a leaked storage key and against files
read where they are stored, not against the provider, which sees the key and the data while it
handles each request.

A key is in these places, and in no log, argument or output:

- your file, `~/beekeepingit-backup-keys/<env>-<database>-<time>.key`, and your copy of it in the
  password manager;
- the GitHub secret `BACKUP_APP_SSE_KEY` or `BACKUP_AUTHENTIK_SSE_KEY` of `<env>-gate`, which
  nothing can show again;
- the cluster's Secret `beekeepingit-backup-<database>`, field `SSE_KEY`, so whoever can read the
  cluster's Secrets has the key.

**Check your copy** once there are backups, and after you put the files back from the password
manager (any name `<env>-<database>-<anything>.key`):
`mise exec -- infra/cluster/scw-backup-setup.sh <env> key-check <folder>`. It opens the newest backup
of each database with your files. `scw-backup-switch.sh check` also compares them with the cluster's
keys, and refuses without them.

The setup script, run again, checks that one of your files opens the newest backup of each database.
If none does, it goes on only when you type `keep`: right only where the key was replaced and the old
file is lost. If GitHub lost a secret, or holds a wrong one (delete it first), put your
file in place, run the setup script and answer `use`; with several files it asks for the name.

## Switch on

Both changes of the switch restart the databases: about a minute without sign-in and API. Do it
off-hours.

1. `mise exec -- infra/cluster/scw-backup-switch.sh <env> check <folder>`. Go on only if it says `ok`.
2. In gitops set `backups: {enabled: true, folder: "<folder>"}` and merge.
3. `mise exec -- infra/cluster/scw-backup-switch.sh <env> first-backup`. Until it says `completed` for both
   `beekeepingit-postgres` and `authentik-db`, they cannot be restored.

[The watch](#the-watch) reports late backups from then on.

While an environment is paused (`scale-down`) nothing is backed up, and pausing takes no last full
backup.

## The watch

[`backup-watch.yml`](../../.github/workflows/backup-watch.yml) looks at each bucket from outside the
cluster, every hour. For an environment with backups on, or restoring, it opens one issue when:

- there is no watch key, or the bucket cannot be listed;
- the watch key can read a file;
- a key ends within 30 days, or has no end date;
- the newest finished base backup of a database is older than 26 hours;
- the newest WAL file of a database is older than 60 minutes.

**It can be late.** GitHub starts scheduled runs late in this repository, by hours: the daily ones
started 6 to 11 hours after their time. So a failing backup can go unnoticed for hours, longer than
the 1 hour of data we aim to lose at most. Run it by hand in the Actions tab when it matters. That is accepted while there are no users;
before production, something outside GitHub has to start the watch on time (`#993`).

The times are not checked while the cluster is paused. Both count from when gitops got today's
`backups` value, so there is nothing to report in the first hour (WAL) and day (base backup) after
it, and in the first 4 hours of a restore. After a pause the WAL gets its 60 minutes again. A base
backup gets as much more time as the pause lasted, and CloudNativePG takes a night it missed right
after the resume. The run summary says until when a grace lasts, and names any other folders in the
bucket.

`maintenance.yml` opens an issue when the watch [stops running](maintenance.md#the-backup-watch-does-not-run).

## When the watch reports a problem

The issue names the environment and what is wrong. It closes itself at the next good run.

- **No watch key, or no end date for a key.** Run the setup script. For a missing date, first delete
  one secret of that key, as in [Replace the key](#replace-the-key).
- **Listing the bucket failed.** The watch key has ended or was removed, or the bucket's policy
  changed: [replace the watch key](#replace-the-key). `no answer` or `HTTP 5xx`: look at
  Scaleway's status page.
- **The watch key is not refused a read.** Run the setup script, which sets the bucket's policy
  again. If it stays, somebody changed what the key may do: [replace it](#replace-the-key).
- **A key ends.** [Replace it](#replace-the-key).
- **A base backup or a WAL file is late.** [Reach the cluster](#reach-the-cluster) and look:

  ```bash
  kubectl -n <ns> get backups.postgresql.cnpg.io
  for pod in beekeepingit-postgres-1 authentik-db-1; do
    kubectl -n <ns> exec "$pod" -c postgres -- \
      psql -U postgres -c 'SELECT last_archived_time, last_failed_time FROM pg_stat_archiver'
    kubectl -n <ns> logs "$pod" -c plugin-barman-cloud --tail=50
  done
  ```

  A failing archive keeps the WAL on the volume until it is full, and then that database stops.
  After fixing the cause, `scw-backup-switch.sh <env> first-backup` takes a base backup at once.

- **The backup watch is broken.** Open the latest `backup-watch` run: the log of `look at the
backups` says which environment it could not check.

## Switch off

In gitops set `backups.enabled: false`, keep `folder`, and merge. Nothing needs deleting: the files
expire. So **after 7 days (staging) or 14 (prod) no backup is left to restore from**. Their old
versions stay as long again, so the files are gone after 14 days (staging) or 28 (prod).

## Replace the key

This is about the three storage keys: one per database, and the watch's. Each ends 400 days after it
is made, and the watch warns 30 days before. The [encryption keys](#the-encryption-keys) do not end,
and replacing a storage key does not touch them.

A database's key, in this order, or the database is left with a key that no longer works. The watch's
issue about this key closes after step 1, while the cluster still has the old one: go on to step 2.

1. Delete one of its two secrets (`gh secret delete BACKUP_APP_ACCESS_KEY --env <env>-gate`, or
   `BACKUP_AUTHENTIK_ACCESS_KEY`; `production-gate` for prod), then run the setup script again. It
   makes a new key. It also wants your files of the encryption keys on this machine.
2. Run `cluster-ops` `up`, which puts the new key into the cluster.
3. Delete the old key in the Scaleway console (IAM application `beekeepingit-backups-<env>-app` or
   `-authentik`).

The watch's key: `gh secret delete <ENV>_WATCH_ACCESS_KEY --env backup-watch` (`STAGING` or `PROD`),
run the setup script, then delete the old key in the console (IAM application
`beekeepingit-backups-<env>-watch`).

After a leak of a storage key, follow [After a leak](#after-a-leak) too.

## After a leak

What leaked decides:

- **A storage key alone** reads nothing: the files are encrypted with a key that is not it. It can
  list the names of the files, and add or overwrite files in its own database's path. [Replace
  it](#replace-the-key). What it overwrote stays in the bucket as an older version for 7 or 14 days,
  so [get it back](#get-back-overwritten-files) before then. Nothing else is needed.
- **The cluster's Secrets, a kubeconfig or the GitHub environment** give the storage keys **and the
  encryption keys**, so both databases could be read. Treat everything in them as known: password
  hashes, second-factor secrets, Authentik's signing key and tokens, the Google client secret, and
  all personal data (which may have to be reported under GDPR). Do all that follows.

Where a kubeconfig or the cluster's Secrets may have leaked, **first close the way in**: step 1 of
[Replace the cluster's passwords](#replace-the-clusters-passwords), its first paragraph, also while a
restore runs. New keys put into the cluster before that are read too.

Then [replace the storage keys](#replace-the-key). Then, where the cluster may have leaked,
[replace its passwords](#replace-the-clusters-passwords): now, or right after step 6 below where a
restore is running. Then the encryption keys, then Authentik's.

### Replace the encryption keys

A folder is written with one key, so backups go on in a new folder:

1. [Switch backups off](#switch-off) and wait for Flux. `cluster-ops` `up` refuses to change the key
   of a database that is still backed up.
2. Delete both secrets (`production-gate` for prod):

   ```bash
   gh secret delete BACKUP_APP_SSE_KEY --env <env>-gate
   gh secret delete BACKUP_AUTHENTIK_SSE_KEY --env <env>-gate
   ```

3. Run the setup script and answer `new` for each database. Keep the old files: the older folders
   open with them. Copy the new files to your password manager.
4. Run `cluster-ops` `up`, then [switch on](#switch-on) with the next folder, up to `first-backup`.

**The old key never goes into the cluster again.** To restore from before the change, [copy the
folder](#get-back-overwritten-files) with the old key as `old` and the new one as `new`, and restore
from `<folder>-clean`.

### Replace Authentik's keys and passwords

`ak` runs as `kubectl -n <ns> exec -i deploy/authentik-worker -- ak shell -c "$(cat <file>)"`, with
each block below saved as that file. In this order:

1. **Authentik's signing key pair**, under the same name (the blueprint finds it by name, and
   Authentik makes a new one only when none has it):

   ```python
   from authentik.crypto.builder import CertificateBuilder
   from authentik.crypto.models import CertificateKeyPair
   from authentik.lib.generators import generate_id

   pair = CertificateKeyPair.objects.get(name="authentik Self-signed Certificate")
   new = CertificateBuilder(pair.name)
   new.build(subject_alt_names=[generate_id() + ".self-signed.goauthentik.io"])
   pair.certificate_data, pair.key_data = new.certificate, new.private_key
   pair.save()
   ```

   The services keep the old public key until they are restarted, and accept tokens signed with it
   until then: `kubectl -n <ns> rollout restart deployment -l app.kubernetes.io/part-of=beekeepingit`.

2. **The bootstrap token**, an administrator's API token. The blueprint only creates it, so a deploy
   neither replaces it nor puts the old one back. The one in the cluster's Secret is then of no use:

   ```python
   from authentik.core.models import Token
   from authentik.lib.generators import generate_id

   token = Token.objects.get(identifier="authentik-bootstrap-token")
   token.key = generate_id(60)
   token.save()
   ```

3. **The Google client secret**, where Google sign-in is set up: add a new one in Google Cloud, store
   it as the GitHub secret `AUTHENTIK_GOOGLE_CLIENT_SECRET` and run `cluster-ops` `up`. Keep the old
   one until step 7.
4. **Every password and second factor**, the admin's and the operator's included:

   ```python
   from authentik.core.models import User
   from authentik.stages.authenticator import devices_for_user
   from authentik.stages.password.models import PasswordDevice

   for user in User.objects.filter(type__in=["internal", "external"]).exclude(username="AnonymousUser"):
       PasswordDevice.set_password(user, None)
       # Every kind, passkeys included.
       for device in list(devices_for_user(user, confirmed=None)):
           device.delete()
       print(user.username)
   ```

5. [**End every session**](../../infra/README.md#end-every-session-980), everybody. It also deletes
   every recovery and reset link, so make none before this.
6. **Reopen**, where a restore has closed sign-in: remove `restore` ([below](#then-in-both-cases)).
7. **Let people back in.** Everybody uses "Forgot password?" on the sign-in page, which mails them a
   link; past the daily mail limit it sends nothing and still says it did. It never mails the admin
   or the operator, so make a link for each of those two, `akadmin` and `platform-operator`, open it
   and set a new password:
   `kubectl -n <ns> exec deploy/authentik-worker -- ak create_recovery_key 30 <username>`.
   A link asks for no second step, and both accounts set one up again at their next ordinary
   sign-in: do that at once ([the order](../../infra/README.md#the-platform-operator-account-899)).
   Do **not** end the sessions again after this: that would delete the links. Then check a Google
   sign-in, and only then delete the old Google secret in Google Cloud.

### Get back overwritten files

Where a leaked key may have changed files, do not restore from the folder as it is. rclone can read
a bucket as it was at a time: copy each database's folder, as it was just before the leak, into a new
folder, and restore from that one. Nothing is overwritten or deleted. It needs your own storage key,
and the leaked one already replaced.

The same commands move a folder to new encryption keys: give the files with the keys that wrote it as
`old`, and those the cluster has now as `new`. The old key never goes into the cluster.

Run it in one shell, started with `mise exec -- bash`:

```bash
env=<env>
from=<folder> # the one the databases wrote to
keys="$HOME/beekeepingit-backup-keys"
ls "$keys"
# Names of files there: `old`, the keys the folder was written with; `new`, the keys the cluster has
# now. Each new one is the same file as the old one unless the keys were replaced.
old_app=<old app key> old_authentik=<old authentik key>
new_app=<new app key> new_authentik=<new authentik key>
project="$(scw account project list name=beekeepingit-backups-$env -o json | jq -er '.[0].id')"
export RCLONE_CONFIG_OLD_TYPE=s3 RCLONE_CONFIG_NEW_TYPE=s3
export RCLONE_S3_PROVIDER=Scaleway RCLONE_S3_ENDPOINT=s3.fr-par.scw.cloud RCLONE_S3_REGION=fr-par
export RCLONE_S3_NO_CHECK_BUCKET=true
export RCLONE_S3_ACCESS_KEY_ID="$(scw config get access-key)@$project"
export RCLONE_S3_SECRET_ACCESS_KEY="$(scw config get secret-key)"
# In UTC, like 2026-01-02T03:04:05Z: just before the leak. Where no file was changed and the folder
# only moves to new keys: now.
export RCLONE_CONFIG_OLD_VERSION_AT=<time>
export RCLONE_CONFIG_OLD_SSE_CUSTOMER_ALGORITHM=AES256 RCLONE_CONFIG_NEW_SSE_CUSTOMER_ALGORITHM=AES256
checked=0
for database in app authentik; do
  old="old_$database" new="new_$database"
  # Without its key a copy would be stored unencrypted.
  [ -s "$keys/${!old}" ] && [ -s "$keys/${!new}" ] || break
  export RCLONE_CONFIG_OLD_SSE_CUSTOMER_KEY_BASE64="$(cat "$keys/${!old}")"
  export RCLONE_CONFIG_NEW_SSE_CUSTOMER_KEY_BASE64="$(cat "$keys/${!new}")"
  path="beekeepingit-backups-$env/$env/$database"
  rclone copy -v "OLD:$path/$from" "NEW:$path/$from-clean" || break
  # --download: with our own keys the store has no checksum to compare.
  rclone check --download "OLD:$path/$from" "NEW:$path/$from-clean" || break
  checked=$((checked + 1))
done
unset RCLONE_S3_ACCESS_KEY_ID RCLONE_S3_SECRET_ACCESS_KEY
unset RCLONE_CONFIG_OLD_SSE_CUSTOMER_KEY_BASE64 RCLONE_CONFIG_NEW_SSE_CUSTOMER_KEY_BASE64
[ "$checked" = 2 ] && echo "both copies are good" || echo "stop: a copy failed"
```

Go on only when it says that both copies are good. Then [restore](#restore) with
`from: "<folder>-clean"` and another new `folder`. Choose a `targetTime` at least **10 minutes
before** the time you gave rclone, and before the leak: the WAL up to it must be in the copy. The
copied files carry today's date, so `restore-check` cannot see this. The copy expires after 7 or
14 days like any other file. The drill runs these commands against a store of its own on every
run; they are not tried against Scaleway.

## Replace the cluster's passwords

Only after a leak of the cluster's Secrets (`#1093`). This replaces the passwords the chart and
CloudNativePG made: every database password (Authentik's included), MinIO's and Authentik's secret
key. Not the certificates, which are keys too: [replace the
certificates](#replace-the-certificates) afterwards. Not the passwords of accounts in Authentik, its
bootstrap token or the signing key pair: those are [After a leak](#after-a-leak). Not the keys we
get from a supplier: [Replace keys and passwords](maintenance.md#replace-keys-and-passwords).

**Plan for an outage** from step 5 on. On CI's test cluster, sign-in failed for about 2.5 minutes,
every part was ready again 3 minutes after step 5 began, and sync 4 minutes after it. Devices keep
working offline and send their changes afterwards. The new secret key signs every browser out of
Authentik. Run the steps in one shell, one after the other, without a pause from step 4 on. Where
one fails, fix it before the next.

Tried on CI's k3d, not on a cluster of our own
([run](https://github.com/TiagoJVO/beekeepingit/actions/runs/52129556554), 2026-12-27), with a Helm
upgrade in place of the `flux` commands. Not proven: those commands, how long it takes on staging,
and the restart of Loki and Tempo.

1. **Before you start.** If somebody else may hold a way into the cluster, close it first, or they
   read the new passwords too (not tried). A kubeconfig from the Scaleway console holds the admin
   token: `scw k8s cluster reset-admin-token <cluster id> region=fr-par`. One that `scw` made uses a
   Scaleway API key: [replace that key](maintenance.md#replace-keys-and-passwords).

   [Reach the cluster](#reach-the-cluster). All releases are `Ready`, and the
   second command prints nothing, so no restore is running:

   ```bash
   flux get helmrelease -n flux-system
   kubectl -n flux-system get helmrelease beekeepingit -o jsonpath='{.spec.values.global.backups.restore}'
   ```

   Then set up the shell. `psql_as` signs in to a database over the network with the password it gets
   on standard input, so that no password is printed or typed:

   ```bash
   ns=beekeepingit-<env>
   # Without this label CloudNativePG does not apply Authentik's new password. Not there yet? Add it:
   # kubectl -n "$ns" label secret beekeepingit-authentik-db cnpg.io/reload=true
   [ "$(kubectl -n "$ns" get secret beekeepingit-authentik-db \
     -o jsonpath='{.metadata.labels.cnpg\.io/reload}')" = true ] || { echo "stop: no label"; false; }

   field() { kubectl -n "$ns" get secret "$1" -o "jsonpath={.data.$2}" | base64 -d; }
   psql_as() { # user, pod, database
     kubectl -n "$ns" exec -i "$2" -c postgres -- sh -c \
       'PGPASSWORD="$(cat)" psql -h 127.0.0.1 -U "$0" -d "$1" -Atqc "SELECT 1" >/dev/null' "$1" "$3"
   }
   login() { # Secret, pod, database
     field "$1" password | psql_as "$(field "$1" username)" "$2" "$3" || { echo "$1: refused"; return 1; }
   }
   logins() { # every database password that is in a Secret now
     local secret
     login beekeepingit-authentik-db authentik-db-1 authentik || return 1
     for secret in beekeepingit-postgres-app \
       $(kubectl -n "$ns" get secret -l app.kubernetes.io/name=postgres -o name | cut -d/ -f2); do
       login "$secret" beekeepingit-postgres-1 beekeepingit || return 1
     done
   }
   logins
   old="$(field powersync-credentials password)" # to see at the end that it is refused
   ```

2. **CloudNativePG's own login.** Delete its Secret and wait until the operator has made a new one:

   ```bash
   kubectl -n "$ns" delete secret beekeepingit-postgres-app
   until kubectl -n "$ns" get secret beekeepingit-postgres-app >/dev/null 2>&1; do sleep 2; done
   ```

3. **The database and MinIO Secrets.** Delete them; step 5 makes new ones. Where one
   fails, run both again until neither finds anything left to delete, then go on.

   ```bash
   kubectl -n "$ns" delete secret -l app.kubernetes.io/name=postgres
   kubectl -n "$ns" delete secret root-credentials --ignore-not-found
   ```

4. **Authentik's secret key and database password.** Change the Secret, **never delete it**: that
   would also replace the first administrator's password and token in it.

   ```bash
   new_password() { head -c 96 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c "$1"; }
   printf 'stringData:\n  AUTHENTIK_SECRET_KEY: "%s"\n  AUTHENTIK_POSTGRESQL__PASSWORD: "%s"\n' \
     "$(new_password 50)" "$(new_password 32)" |
     kubectl -n "$ns" patch secret beekeepingit-authentik-config --patch-file /dev/stdin
   ```

5. **Have the release make the new passwords.** If it does not end `Ready`, run it again, and do not
   go on:

   ```bash
   flux reconcile helmrelease beekeepingit -n flux-system --force --timeout 15m
   ```

6. **Check the new passwords before any restart.** CloudNativePG needs a moment to apply them:

   ```bash
   for _ in $(seq 30); do logins && break; sleep 5; done
   logins
   since="$(kubectl -n "$ns" exec beekeepingit-postgres-1 -c postgres -- psql -U postgres -Atc 'SELECT now()')"
   ```

7. **Restart what holds an old password:** Authentik first, because our services need it to start,
   then MinIO, our services, and Loki and Tempo where they run.

   ```bash
   kubectl -n "$ns" rollout restart deploy/authentik-server deploy/authentik-worker
   kubectl -n "$ns" rollout status deploy/authentik-server --timeout=600s
   kubectl -n "$ns" rollout restart deploy/minio
   kubectl -n "$ns" rollout restart deployment -l app.kubernetes.io/part-of=beekeepingit
   kubectl -n "$ns" get statefulset loki tempo --ignore-not-found -o name |
     xargs -r kubectl -n "$ns" rollout restart
   for deployment in $(kubectl -n "$ns" get deployment -o name); do
     kubectl -n "$ns" rollout status "$deployment" --timeout=600s
   done
   ```

8. **End the database sessions** that were opened before the new passwords:

   ```bash
   for pod in beekeepingit-postgres-1 authentik-db-1; do
     kubectl -n "$ns" exec "$pod" -c postgres -- psql -U postgres -Atc \
       "SELECT count(pg_terminate_backend(pid)) FROM pg_stat_activity
        WHERE backend_type IN ('client backend', 'walsender')
          AND usename NOT IN ('postgres', 'streaming_replica') AND backend_start < '$since'"
   done
   ```

9. **Check.** The old password is refused, MinIO accepts the new one, and PowerSync's replication
   slot is `active` (`t`). The new PowerSync pod waits for the old one's lock, so the slot can take
   a few minutes: sync is down until then.

   ```bash
   printf %s "$old" | psql_as powersync beekeepingit-postgres-1 beekeepingit &&
     echo "the old password still works: stop" # good: "password authentication failed"
   unset old
   field root-credentials rootPassword | kubectl -n "$ns" exec -i deploy/minio -- sh -c \
     'MC_HOST_x="http://$0:$(cat)@localhost:9000" mc --config-dir /tmp/mc ls x >/dev/null' \
     "$(field root-credentials rootUser)" && echo "MinIO accepts the new password"
   slot() {
     kubectl -n "$ns" exec beekeepingit-postgres-1 -c postgres -- \
       psql -U postgres -Atc 'SELECT active FROM pg_replication_slots'
   }
   for _ in $(seq 60); do slot | grep -qx t && break; sleep 5; done
   slot
   ```

   Then sign in, make a change on one device and see it arrive on another.

## Replace the certificates

Only after a leak of the cluster's Secrets. Whoever has a database's CA key or its replication key,
and can reach it, can copy the whole database. After [the passwords](#replace-the-clusters-passwords),
[reach the cluster](#reach-the-cluster), then run in this order. Each command says when it is done.
One that stops half-way can be run again.

```bash
sudo apt install python3-acme # once, on your machine
replace=infra/cluster/replace-certificates.sh
mise exec -- $replace <ns> databases    # no restart
mise exec -- $replace <ns> operator     # nothing can change a database for a moment
mise exec -- $replace <ns> cert-manager # before the next two
mise exec -- $replace <ns> plugin       # only after databases; says so where there is none
mise exec -- $replace <ns> site         # new ACME account and certificate, revokes the old one
```

Then take a backup: `mise exec -- infra/cluster/scw-backup-switch.sh <env> first-backup` (where
backups are on).

`site` deactivates the old ACME account before it makes a new one. Run it once per environment: Let's
Encrypt gives 5 certificates for the same names in 7 days, and revoking does not give one back. A
certificate that was not revoked yet stays, with its key, in `~/beekeepingit-old-certificate-<ns>/`:
run `site` again. Within a day of a run that renewed, it does not renew once more, and says which
files to remove to do so. The folder keeps two small files for that, without keys. A revocation shows within 24 hours in the list at the address printed at the
end, and not every browser looks there.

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
`<env>/authentik/<from>/wals`, where `<from>` is the folder the databases wrote to (`restore-check`
below checks it). So the one that stopped being archived first sets the limit, and the other loses
that much too. A time with no commit after it makes the restore fail.

**Before anything is destroyed**, check that the restore can work. With the cluster alive:

```bash
mise exec -- infra/cluster/scw-backup-switch.sh <env> restore-check <new folder> <from> <targetTime>
```

It only reads. Go on only if it says `ok`. Otherwise do not delete the databases: choose another
time, or fix the archive where it says that WAL waits. `not checked` means that a database could not
be asked what it had archived, so look at the time of its last WAL yourself. With a lost cluster, `cluster-ops` `up` makes the same check of the time and folder in gitops,
and stops.

### Save what happened since

**Right before deleting the databases** (steps 3 and 4 of
[the cluster that is still there](#if-the-cluster-is-still-there)). `stop` takes the services and
PowerSync away first, so that devices keep their work instead of sending it to a database that is
about to go, and suspends the CronJobs, so that no nightly job starts meanwhile:

```bash
mise exec -- infra/cluster/scw-backup-switch.sh <env> stop
mise exec -- infra/cluster/scw-backup-switch.sh <env> save
```

`save` keeps, in `~/beekeepingit-restore/`, all accounts, organizations, memberships, invitations and
history of the app, and Authentik's events. It prints the folder: the `<saved folder>` below. It saves
everything or fails. Only where one database is really dead, save the other with
`save without-authentik` or `save without-app`. Where one table cannot be read, leave out that one,
for example `save without-organizations.invitations`. It says what was `NOT saved`. A command that
needs a file that was left out says so: without the app's invitations use `close-invitations all`,
and without the app's accounts, organizations or memberships `differences` and `bring-back` are not
possible. The files hold personal data: keep them only there,
on the owner's own machine, never in the repository, an issue or a chat, and **delete them once the
redoing is done**. What was damaged is in them too. Do not replay them: only the commands below write
from them.

To give up after `stop`, before anything is deleted:
`flux resume hr beekeepingit -n flux-system`, then
`flux reconcile helmrelease beekeepingit -n flux-system --force`, which starts the services again and
resumes the CronJobs.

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
2. Run `cluster-ops` `up`. It refuses a `folder` that is already used, and a folder to restore from
   whose newest backup does not open with the key in GitHub. Where GitHub lost the keys, put your
   files in place and run the setup script first ([encryption keys](#the-encryption-keys)).
3. [Reach the cluster](#reach-the-cluster).

### If the cluster is still there

1. `restore-check`, as [above](#choose-the-time).
2. `flux suspend hr beekeepingit -n flux-system`
3. `mise exec -- infra/cluster/scw-backup-switch.sh <env> stop`
4. `mise exec -- infra/cluster/scw-backup-switch.sh <env> save`
   ([about both](#save-what-happened-since))
5. Delete the databases. **This destroys them**, so be sure of the folder and time:
   `kubectl -n <ns> delete clusters.postgresql.cnpg.io beekeepingit-postgres authentik-db`
6. `mise exec -- infra/cluster/scw-backup-switch.sh <env> gone` says `ok`.
7. Merge the change, and have Flux take it in now:
   `flux reconcile kustomization beekeepingit-<env> -n flux-system --with-source`
8. `mise exec -- infra/cluster/scw-backup-switch.sh <env> resume <new folder> <from> <targetTime>`.
   It resumes only when the release says exactly that. **Never resume by hand:** with old values it
   can create an empty database that is open to devices.

### If the restore fails

CloudNativePG **does not try again**: the `Cluster` stays unrecoverable, and changing gitops does not
restart it. The logs of the recovery Job say why. Correct the change, give it another new `folder`,
and follow [the cluster that is still there](#if-the-cluster-is-still-there) (both databases, also
when one of them was restored), also when the restore started from a lost cluster. Skip step 4
then: there is nothing new to save, so keep the folder of the first `save`.

### Then, in both cases

1. `mise exec -- infra/cluster/scw-backup-switch.sh <env> restored` until it says `ok` for both.
   Until then it says whether the restore still runs or [has failed](#if-the-restore-fails). It
   also prints the newest changes, the accounts that are in one database only, and the minutes since
   the start.
2. Restart Authentik, which kept running or started before its database was there:
   `kubectl -n <ns> rollout restart deploy/authentik-server deploy/authentik-worker`. If
   `flux get helmrelease authentik` shows it failed for having waited too long:
   `flux reconcile helmrelease authentik -n flux-system --force`
3. Check the data: the newest records and accounts you expect are there.
4. **Close invitations** that were revoked or used since `targetTime`, or signing in accepts them:
   `mise exec -- infra/cluster/scw-backup-switch.sh <env> close-invitations <saved folder>`. With
   nothing saved, or the app's invitations left out: `close-invitations all`, which revokes every
   open one.
5. [Bring back the organizations](#organizations-made-since-the-time-restored-to).
6. Make accounts and people agree, redo what was undone, and end every session (below).
7. Remove `restore` from gitops (keep `enabled` and `folder`) and merge. The grants and migration
   Jobs run, the services and sign-in come back, and devices send what they had kept. `bring-back`
   and `close-invitations` refuse from now on.
8. Now that sign-in is open: whoever has no password uses "Forgot password?"; make the links for the
   admin and the operator (step 7 of [After a leak](#after-a-leak)); then
   [redo removed members and lowered roles](#accounts-and-people-after-a-restore) and activate those
   accounts again.
9. Tell the users which period is lost. With `close-invitations all`, tell the admins to invite
   again.

## Organizations made since the time restored to

A device whose person is in no organization erases itself (`#990`). So before reopening, write back
the organizations that people made or joined since `targetTime`. Only with what `save` kept.

```bash
switch=infra/cluster/scw-backup-switch.sh
mise exec -- $switch <env> differences <saved folder>
mise exec -- $switch <env> bring-back <saved folder> <organization id> [<organization id>...]
mise exec -- $switch <env> differences <saved folder>
```

- `differences` only reads. It lists the organizations that are missing, those that are back after
  being deleted, and each member who is not
  as when `save` ran: what the restored database says, and what was saved.
- Name only organizations you know to be real: the missing ones, and existing ones that somebody
  joined or came back to. After a compromise, name nothing that you do not recognise.
- `bring-back` writes those organizations, their members, the members' accounts in the app and the
  history of that. Somebody who moved leaves the other organization. A member removed, or a role
  lowered, since `targetTime` is not changed: redo that
  [in the app](#accounts-and-people-after-a-restore).
- A role raised since `targetTime` comes back lowered, and `differences` shows it: raise it again in
  the app.
- Invitations made since `targetTime` are lost: send them again.
- A column added by a migration since `targetTime` is left out, and named in the output.
- **Keep out whoever is still listed with more than was saved**, or in no organization: deactivate
  the account ([how](#accounts-and-people-after-a-restore), step 2) until it is put right in the app.
  `0` means Authentik has no such account.

What those organizations recorded, and had synced, since `targetTime` is lost. What a device had not
sent yet arrives after reopening.

**With nothing saved** (a lost cluster) nothing can be written back. An account made since
`targetTime` is gone too: its device is asked to sign in and keeps its data. But an older account
that made or joined an organization since then has no organization now, and **its device erases
itself** when it next syncs. Say so in the message to users, and name the period.

## Accounts and people after a restore

A person in the app database is tied to their Authentik account only by `oidc_sub`, the account's
`upn`. Both databases were restored to `targetTime`, so they should differ in little or nothing;
each commits on its own, so a sign-up or change just before it can be in one only. Where Authentik
uses its bundled Postgres, it was not restored at all (and after a lost cluster it is new and empty).
Sign-in has no public route now, so reach Authentik with
`kubectl -n <ns> port-forward svc/authentik-server 9000:80`. A passkey works only at the address it
was made for: there, use the app, a recovery code or a recovery link, and never set up a passkey.

To create or change accounts, sign in as `akadmin` through it. After a lost cluster the password in
the cluster's Secret is a new one that does **not** open the restored account (a deploy never changes
an existing account's password), so use a recovery link: run
`kubectl -n <ns> exec deploy/authentik-worker -- ak create_recovery_key 30 akadmin`, open
`http://localhost:9000<the printed path>`, then `http://localhost:9000/if/admin/` in the same browser.

Do this after [bringing back organizations](#organizations-made-since-the-time-restored-to): the
people written back may have no Authentik account yet. Their `oidc_sub` is in `identity-users.csv`
of the saved folder. Compare the two lists:

```bash
kubectl -n <ns> exec beekeepingit-postgres-1 -c postgres -- psql -U postgres -d beekeepingit \
  -c 'SELECT oidc_sub, email FROM identity.users ORDER BY 1'
kubectl -n <ns> exec deploy/authentik-server -- ak shell -c \
  "from authentik.core.models import User; [print(u.attributes['upn'], u.email) for u in User.objects.all() if u.attributes.get('upn')]"
```

- **In the app only:** create the Authentik account with that email, without a password, and set its
  `upn` attribute to the `oidc_sub`. After reopening, the person uses "Forgot password?" and confirms
  the address at the first sign-in. They must **not** sign up again: that gives a new `upn`, and
  their organization is left without them.
- **In Authentik only:** delete the account or invite the person again, before reopening.
- **Emails differ:** correct one side, or invitations reach the wrong address.

**Redo before reopening** what the restore undid since `targetTime`, from the saved files. A restore
brings back what was taken away:

- changed passwords, which is the old one working again;
- removed second factors and removed Google links. Second factors are now those of the backup: for
  `akadmin` and the operator, remove them and set them up again;
- removed members and lowered roles (below: they are redone only after reopening);
- rotated keys: the signing key pair, the bootstrap token, the Google client secret;
- deactivations and erasures.

**Removed members and lowered roles** are redone in the app, which has no pods until it is reopened.
So keep those people out until then:

1. Find them with `differences`
   ([above](#organizations-made-since-the-time-restored-to)): where `restored` says more than
   `saved`.

2. Before reopening, deactivate each account:
   `kubectl -n <ns> exec deploy/authentik-worker -- ak shell -c "from authentik.core.models import User; print(User.objects.filter(attributes__upn='<oidc_sub>').update(is_active=False))"`.
   It prints `1`. A deactivated person cannot sign in, and unsent changes stay on their device.
3. After reopening, redo each change in the admin app, signed in as the platform operator, who can do
   it in any organization.
4. Then run the same command with `is_active=True`. "Forgot password?" mails nothing to a deactivated
   account, so they can use it only from now on.

With nothing saved (a lost cluster), ask the organizations' admins what they removed or lowered.

Then, still before reopening:

- **If you do not know what changed, or the restore follows a compromise:** do steps 1 to 5 of
  [After a leak](#after-a-leak), which remove everybody's password and second factors.
- **Otherwise:** replace the bootstrap token (step 2 there), because the restored one may be an old
  one and no deploy changes it. Remove the passwords of `akadmin` and `platform-operator` (the block
  of step 4 there, for those two usernames only): after a lost cluster the passwords in the cluster's
  Secrets are new ones that the restored accounts do not have. Then
  [end every session](../../infra/README.md#end-every-session-980), everybody.

### Deleted organizations and the purge after a restore

The databases go back to one moment, the list of orders (`organizations.pending_purges`) with them.

- **An organization deleted after that moment is back**, with its members, its data and its pending
  invitations, and no order: nothing erases it, and nothing in the restored database says that it was
  deleted. What `save` kept does: [`differences`](#organizations-made-since-the-time-restored-to)
  lists those organizations, and `close-invitations <saved folder>` closes their invitations. Before
  the environment opens again, tell their former members, who can delete them again. With nothing
  saved, only the line `organization deleted` in the logs says so, and it lives as long as the pod's
  log where no log store is installed.
- **An order that was waiting at that moment is back**, also when the purge had run since: the next
  night's job erases that organization's rows again. No such job runs while `restore` is set.
- The nightly jobs' last finished runs are as old as the backup, so the daily check may report them
  late until the next night.

## Rehearsal

`backup-drill.yml` runs every week on a throwaway cluster, with or without a switched-on
environment. It backs up and restores both databases; replaces the certificates of the databases, the
operator, cert-manager and the backup plugin; runs the restore commands except `resume`, with
stand-ins for the services; has the watch list its store; gets overwritten files back with
[the commands above](#get-back-overwritten-files); and replaces and revokes a site's certificate
against a test ACME server. Its run summary gives two numbers, for idle and tiny databases:

- **how old the newest stored data is:** the time from a commit until the store has its WAL;
- **how long a restore takes:** from deleting the databases until the data is back.

They show the delay of the archive and the fixed cost of a restore. They do **not** show Scaleway
(its bucket policy and the watch key's refused read included), the size of real data, rebuilding a
cluster, the Flux commands or the steps done by hand. The drill does not try a running Authentik on a
restored database either. The restore on staging and the one every 3
months are for that: [Restore a real backup](maintenance.md#restore-a-real-backup).
