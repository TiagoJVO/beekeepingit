---
paths: ["infra/**", ".github/workflows/**", "services/**/migrations/**"]
---

# Rule: Infra traps

Most of these fail **silently**. The `deploy-and-operate` skill has the full map.

- **`infra/helm/beekeepingit/environments/*.yaml` is a mirror, not what runs.** The live values are
  in `TiagoJVO/beekeepingit-gitops`, `apps/<env>/beekeepingit-helmrelease.yaml`. Change both (#556).
- **Chart version.** The GitRepository `ref` is the only pin; Flux ignores `chart.spec.version` for
  git sources. Keep `reconcileStrategy: Revision`, and `branch: main` only in `dev`.
- **A new table that devices read** needs a sync rule in `charts/powersync/values.yaml`, filtered by
  `organization_id`. **A new column** must be added to the column list there, where one exists, or
  devices silently get NULL. A history table also goes in `historyTables`.
- **A new schema** goes in `schemas` and, if devices read it, `syncedSchemas` (`charts/postgres`). A
  cluster that is already running also needs `ALTER PUBLICATION`, run by hand by the user.
- **Authentik blueprint.** One bad entry invalidates the whole file and the deploy still passes.
  Use `!Env [VAR, ""]`, never `!Env [VAR]`. Say how the change was checked (`BlueprintInstance`).
- **Credentials** live on the `staging-gate` / `production-gate` GitHub environments. On the wrong
  one, the script skips the step and the workflow goes green.
- **URLs are built into the PWA and admin images.** A host change must match `release-deploy.yml`
  (`scripts/check-deploy-url-drift.sh`).
- **Network policies** must use `networkpolicy.gatewayNamespace`; it differs per environment.
- **Required checks** must run on every PR: filter paths inside the job, never on the trigger.
- **Shared local cluster:** run anything that changes it through `infra/cluster/with-lock.sh`.
- **`scaleway-down.sh` deletes the data.** To pause, use `scale-down` and `scale-up` (ADR-0022).
