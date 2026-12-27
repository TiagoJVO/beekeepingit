# Maintenance

What has to happen again and again, what runs it, and what to do when an issue arrives (`#997`,
`#540`, `D-39`, [ADR-0027](../adr/0027-maintenance-through-github-issues.md)). Nothing here depends
on somebody remembering: it runs in GitHub and reaches the owner as an assigned issue.

## What is watched

| Task                               | What runs it                                                               | How it reaches the owner  |
| ---------------------------------- | -------------------------------------------------------------------------- | ------------------------- |
| Tasks with a date                  | `maintenance.yml`, daily, from [the table](../../.github/maintenance.json) | One issue per task        |
| Sites and certificates             | `maintenance.yml`, daily                                                   | One issue per environment |
| Token for the release pull request | `maintenance.yml`, daily                                                   | One issue, 30 days ahead  |
| Weekly backup drill and MinIO      | `maintenance.yml`, daily, from their runs                                  | One issue per check       |
| Email login and key                | [`email-check.yml`](../../.github/workflows/email-check.yml), daily        | One issue                 |
| Images that run, ours and others'  | [`image-rescan.yml`](../../.github/workflows/image-rescan.yml), weekly     | One issue with deadlines  |
| Dependencies                       | Dependabot                                                                 | Pull requests             |
| Email bounces and reputation       | Scaleway                                                                   | Email from Scaleway       |

**Issues.** For a task with a date, close the issue when the work is done: the next one is due one
interval after that day. A task with a fixed date comes back until the date in the table changes.
The other issues close by themselves when the check is good again. Every issue gets one comment when
it is still open 14 days after it was opened.

**A paused cluster is not checked.** It is paused when its latest `cluster-ops` run is `scale-down`
or `down` and succeeded. Prod is skipped while its hosts in gitops end in `.example`. A cluster paused or
started from a workstation is not seen.

**Not watched yet** (known gaps):

- Nothing outside GitHub notices if the daily run itself stops (`#993`).
- The token that the `beekeepingit-gitops` repository keeps has no expiry check (`#1044`).
- Flux's controllers and what Scaleway runs in the cluster are not scanned.
- Chart and operator versions (`#996`), backups (`#92`).

## A third-party image is vulnerable

What runs is scanned, and where it has findings, the newest version of the same image too (for
Postgres and PostGIS, the newest of the same major). A finding gets a deadline only if that newest
version no longer has it. The issue has one line per image to move; the run summary lists each
finding. Move the version where it is pinned: the chart values here, the cluster script, or
`beekeepingit-gitops`. Everything else is listed as waiting for the vendor, end-of-life systems
with nothing newer included. The CloudNativePG operator is listed as held until `#890`, with no
deadline. Moving the database image restarts the database once. When a hold ends, remove it from `HOLDS` in `scripts/image-rescan.py`.

## Merge the updates

Merge or close the open pull requests of the update bots, in this repository and in
`beekeepingit-gitops`. Dependabot pauses after about 90 days without that.

An Authentik update starts with the pull request in this repository, one feature line at a time; the
gitops version then goes into the release's promotion pull request.

To go back to an older Flux, put its version in `mise.toml`: the next `cluster-ops` `up` or
`scale-up` installs it.

## Update Kubernetes

Check the version of the cluster against
[Scaleway's supported versions](https://www.scaleway.com/en/docs/kubernetes/reference-content/version-support-policy/).
Upgrade one minor version at a time in the Scaleway console: the control plane first, then the node
pool. Then check the sites and run **Email check**.

## Email reputation

In the Scaleway console, open Transactional Email and look at the sending domain: bounce rate,
reputation score and blocked addresses. See [When email fails](../../infra/README.md#when-email-fails).

## Replace keys and passwords

Once a year, and at once if one may have leaked. Create the new one, store it, check it, then delete
the old one.

| What                               | Where it is stored                                                           | How to check it                       |
| ---------------------------------- | ---------------------------------------------------------------------------- | ------------------------------------- |
| Email key                          | `staging-gate`, see [Replace the key](../../infra/README.md#replace-the-key) | **Email check**                       |
| Scaleway API key, Cloudflare token | gate environments, see below                                                 | `cluster-ops` `up`                    |
| Google client secret               | gate environments                                                            | `cluster-ops` `up`, then sign in      |
| Platform operator, `akadmin`       | [Authentik](../../infra/README.md#the-platform-operator-account-899)         | Sign in                               |
| `GITOPS_PR_TOKEN`                  | this repository's secrets                                                    | Run **maintenance**                   |
| `DEPLOY_NOTIFY_TOKEN`              | `beekeepingit-gitops` secrets                                                | The next release records a deployment |

A token is a fine-grained one, limited to one repository
([ADR-0018](../adr/0018-release-triggered-deploy-pipeline.md)).

## Renew the domain

Renew `melargil.pt` at its registrar, or confirm that it renews by itself. Check the new date at
[whois.dns.pt](https://whois.dns.pt) and write it in `.github/maintenance.json`.

## A certificate or a site fails

The issue names the host and what is wrong. cert-manager renews with a third of the lifetime left,
so a certificate with a quarter or less left has failed to renew.

- **No DNS record.** Run `cluster-ops` `up` or `scale-up`; it writes the records
  ([DNS records](../../infra/README.md#dns-records-on-teardown-614)). If the environment is meant to
  be off, pause it with `cluster-ops` `scale-down`.
- **Certificate.** Find the failing order, then read its reason:

  ```sh
  kubectl get certificate,order,challenge -A
  kubectl -n <namespace> describe challenge <name>
  ```

  One host that fails HTTP-01 fails the whole order. After fixing the cause, delete the failed
  `order` so that cert-manager tries again. Let's Encrypt limits repeated failures: wait an hour.

- **No answer, or an error status.** `kubectl -n traefik get pods,svc`, then the pods of the
  namespace.

## A weekly check fails or is off

The issue covers `backup-drill.yml` here or `minio-image.yml` in `beekeepingit-gitops`. It opens when
the check is switched off, has not run for more than 10 days, or its last run did not pass. Only
scheduled runs and runs started by hand count. Open the workflow from the issue.

- **Switched off.** Enable it on its page in the Actions tab.
- **Backup drill.** Fix the cause, then **Run workflow**.
- **MinIO image check.** It cannot be started by hand. If the cause was outside the repository, rerun
  the failed run. Otherwise fix it: the issue closes after the next Monday run.

## An expired Scaleway or Cloudflare key

`cluster-ops` fails with an authentication error. The running environment keeps serving; pausing,
resuming and DNS updates stop.

1. Create the new key: in Scaleway, an IAM API key; in Cloudflare, an API token that can edit the
   DNS of the one zone.
2. `gh secret set SCW_ACCESS_KEY --env staging-gate`, and the same for `SCW_SECRET_KEY` or
   `CF_API_TOKEN`. Repeat for `production-gate` if prod uses it.
3. Run `cluster-ops` `up` and check that it succeeds. Then delete the old key.

## A failed operator upgrade

The operators are CloudNativePG (`cnpg-operator` in `cnpg-system`), Traefik (`traefik`) and
cert-manager (`cert-manager`), installed by
[`scw-cluster-prereqs.sh`](../../infra/cluster/scw-cluster-prereqs.sh).

```sh
helm history <release> -n <namespace>
helm rollback <release> <revision> -n <namespace>
```

Then put the old version back in the script, or the next `up` installs the new one again. A rollback
does not restore custom resource definitions. Do not raise CloudNativePG without reading `#890`.

## The check is broken

The issue lists what could not be checked. Open the latest
[maintenance run](../../.github/workflows/maintenance.yml) in the Actions tab and fix the cause.
Run it again from the Actions tab: the issue closes itself.
