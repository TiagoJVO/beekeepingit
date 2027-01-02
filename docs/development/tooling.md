# Development tooling & conventions

How to set up and run the monorepo. The _why_ is in
[ADR-0008](../adr/0008-monorepo-tooling.md); this is the practical reference.

**Stack:** [mise](https://mise.jdx.dev) (toolchains + bootstrap) · [go-task](https://taskfile.dev)
(task runner) · [lefthook](https://lefthook.dev) (git hooks). Assumes a POSIX shell — Linux,
macOS, or **WSL2 on Windows**.

## Bootstrap (one command)

```sh
./scripts/bootstrap.sh
```

This installs mise (if missing), then every pinned toolchain/tool from
[`mise.toml`](../../mise.toml), then the git hooks. After it finishes, activate mise in your
shell so tools are on `PATH` in new terminals:

```sh
echo 'eval "$(mise activate bash)"' >> ~/.bashrc   # or zsh
```

Then the `task` command is available directly (otherwise prefix with `mise exec --`).

Flux (`aqua:fluxcd/flux2`) needs a recent mise: if it does not install, run `mise self-update` first.

## Everyday commands

| Command       | What it does                                            |
| ------------- | ------------------------------------------------------- |
| `task`        | List all tasks                                          |
| `task lint`   | Lint everything — repo hygiene + every language package |
| `task format` | Auto-format everything (writes changes)                 |
| `task test`   | Run all tests                                           |
| `task build`  | Build all packages                                      |
| `task ci`     | What CI runs — format is clean **and** everything lints |
| `task setup`  | (Re)install git hooks                                   |

Language-scoped variants exist too: `task go:lint`, `task web:test`, `task dart:format`,
`task repo:markdown`, etc. Run `task --list` for the full set.

### Why targets pass with no code yet

Per [D-9](../../requirements/decisions.md), packages are created as work needs them. The `go:` /
`web:` / `dart:` targets **discover** their packages (`go.mod` / `package.json` / `pubspec.yaml`)
and **no-op** with a message when none exist. The `repo:` hygiene targets (Prettier, Markdown,
actionlint, shellcheck, gitleaks, deploy-URL drift) run today, so `task lint` is meaningful from
day one.

## Adding a package

- **Go service** → add `services/<name>/go.mod`. It's picked up automatically and inherits
  [`.golangci.yml`](../../.golangci.yml).
- **Web app** → add the package's `package.json` exposing `lint` / `format` / `test` / `build`
  scripts (the admin app is `admin/package.json`); `task web:*` discovers every `package.json` in
  the repo and fans out to them. Keep the package's own eslint/prettier config local.
- **End-to-end suite** (a `package.json` under an `e2e/` path) → the fan-out above deliberately
  skips it, because running it needs a deployed slice and browsers. Its **static** half is not
  skipped: `task web:e2e-lint` (reached from `task lint`, so from `task ci`) installs the package
  without browsers and runs its `lint` script — `tsc --noEmit` plus a Prettier check, never
  `playwright test`. Give the package a `tsconfig.json` and a `lint` script of that shape
  ([`client/e2e`](../../client/e2e/README.md) is the example, #696).
- **Flutter client** → add the package's `pubspec.yaml`, add `flutter`/`dart` to
  [`mise.toml`](../../mise.toml), and `include:` the shared
  [`analysis_options.yaml`](../../analysis_options.yaml) plus `flutter_lints` in the package.

## Git hooks

Installed by bootstrap (or `task setup`). On commit:

- **pre-commit** — formats staged files (Prettier / gofmt / dart format, re-staged) and runs fast
  gates that **block** on failure: markdownlint, actionlint, shellcheck, and gitleaks (staged
  secret scan).
- **commit-msg** — enforces [Conventional Commits](../../CONTRIBUTING.md#commits--conventional-commits)
  via [`scripts/check-commit-msg.sh`](../../scripts/check-commit-msg.sh).

Humans may bypass in an emergency with `git commit --no-verify` (CI still enforces the same
checks); Claude cannot — `.claude/settings.json` denies it.

## Linter/formatter configs

| Language / area  | Config                                                                                   | Tool              |
| ---------------- | ---------------------------------------------------------------------------------------- | ----------------- |
| Go               | [`.golangci.yml`](../../.golangci.yml)                                                   | golangci-lint     |
| Dart/Flutter     | [`analysis_options.yaml`](../../analysis_options.yaml)                                   | dart analyze      |
| Markdown         | [`.markdownlint-cli2.yaml`](../../.markdownlint-cli2.yaml)                               | markdownlint-cli2 |
| MD/YAML/JSON fmt | [`.prettierrc.yaml`](../../.prettierrc.yaml) + `.prettierignore`                         | prettier          |
| TypeScript       | package-local: `admin/{tsconfig.json,eslint.config.js}`, `client/e2e/tsconfig.json`      | tsc, eslint       |
| GitHub Actions   | —                                                                                        | actionlint        |
| Secrets          | —                                                                                        | gitleaks          |
| Deploy URL drift | [`scripts/check-deploy-url-drift.sh`](../../scripts/check-deploy-url-drift.sh)           | yq (+ bash)       |
| SW route drift   | [`scripts/check-service-worker-routes.sh`](../../scripts/check-service-worker-routes.sh) | bash + awk        |

Note: the deploy-URL check exists because the PWA's OIDC/gateway/PowerSync URLs are Dart
_compile-time_ constants, so they are written twice — once as `--dart-define`s in
[`release-deploy.yml`](../../.github/workflows/release-deploy.yml)'s `publish-client` job, once as
hostnames in `infra/helm/beekeepingit/environments/<env>.yaml`. There is no shared source; the
check (`task repo:deploy-urls`) fails when the two copies disagree, so a one-sided edit can't ship
a PWA pointed at the wrong host (#369, [D-27](../../requirements/decisions.md)). It also checks that
both web images take their Content-Security-Policy hosts from those same baked-in URLs (#462).

Note: the service-worker route check is the same shape one layer up. `client/web/service_worker.js`
answers a navigation from the cached app shell unless the path is in its `SERVER_ROUTED_PREFIXES`
list — a hand-maintained mirror of the gateway chart's app-host `routes`/`powersyncRoute`. A route
added to the chart alone fails silently (every `fetch` still works; only a browser navigation sees
the cached shell where the server's answer belongs), so `task repo:service-worker-routes` reads
both copies and fails on drift in either direction (#683, FR-OF-1,
[ADR-0026](../adr/0026-hand-written-app-shell-service-worker.md)). It reads the chart with `awk`
rather than `yq` so it also runs in a bare shell without mise.

Note: no `.ts` file is format-checked by `task repo:*` — `repo:format-check` **globs only**
`md`/`yml`/`yaml`/`json`. TypeScript is Prettier-checked by its own package's `lint` script
instead (`admin`'s, and `client/e2e`'s — #696). Which config each package resolves differs:
Prettier stops at the nearest config and does **not** merge, so `admin/` uses its own
`admin/.prettierrc.json` while `client/e2e/` has none and inherits the root `.prettierrc.yaml`.
The two produce identical output today (`printWidth` and `singleQuote` match; admin's
`trailingComma`/`semi` are Prettier 3 defaults).

Note: `.prettierignore` excludes `infra/helm/**/templates/**` — Helm chart templates embed Go
template syntax (`{{ .Values.x }}`) inside `.yaml` files, which is not valid standalone YAML and
a generic formatter would corrupt. Those files are linted/rendered by `helm lint`/`helm template`
in [`helm-ci.yml`](../../.github/workflows/helm-ci.yml) instead, not by `task lint`.

## Dependency updates

Two bots open pull requests, assigned to the repository owner. Nothing merges by itself.

| What                                                          | Tool                                                                                                             | How often        |
| ------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------- | ---------------- |
| GitHub Actions, Go modules, Flutter pub, npm                  | [Dependabot](../../.github/dependabot.yml)                                                                       | Monthly, grouped |
| Docker base images                                            | Dependabot                                                                                                       | Weekly           |
| `mise.toml` tools, tools pinned in workflows                  | [Renovate](../../renovate.json)                                                                                  | Monthly, grouped |
| Flutter                                                       | Renovate                                                                                                         | Monthly          |
| Go toolchain (`mise.toml`), third-party images in Helm values | Renovate                                                                                                         | Weekly           |
| Observability charts, Traefik and cert-manager charts         | Renovate                                                                                                         | Monthly          |
| CloudNativePG operator                                        | Held until [#890](https://github.com/TiagoJVO/beekeepingit/issues/890)                                           | —                |
| A new major of Postgres                                       | Renovate; `task lint` fails until [its steps](../operations/maintenance.md#move-postgres-to-a-new-major-version) | Weekly           |
| A new major of `typescript` (npm)                             | Held until [#910](https://github.com/TiagoJVO/beekeepingit/issues/910)                                           | —                |
| `@lhci/cli` after 0.13 (workflow pin)                         | Held: Lighthouse 12 dropped the PWA audits of the [installability check](../client/pwa-installability.md)        | —                |
| A new major of `@types/node`                                  | By hand, with the Node major in `mise.toml`                                                                      | —                |

No bot watches test images, `NEXT_CNPG_*`, the distroless tag, the Authentik `appVersion` or the
tools in the gitops repository's `minio-image.yml`.

Security updates skip the schedule while both **Dependabot alerts** and **Dependabot security
updates** stay on (Settings → Advanced Security). Renovate runs only where the
[Renovate GitHub App](https://github.com/apps/renovate) is installed. It opened nothing after 12
October 2026 because ten of its pull requests were open, its default limit; `renovate.json` now sets
no limit. The gitops repository has its own `renovate.json`, for the Authentik and MinIO charts
among others.

`task lint` fails when a Go module, `package.json`, `pubspec.yaml` or `Dockerfile` is in a directory
that `dependabot.yml` does not name for it
([`check-dependabot.py`](../../scripts/check-dependabot.py)).

A version pinned in a cluster script or a workflow has a `# renovate:` comment above it; add one for
any new pin.

## Infra toolchain

[`infra/`](../../infra/) (the single-cluster k8s platform, [ADR — platform.md](../architecture/platform.md))
needs `k3d`, `kubectl`, and `helm` on `PATH`; these are pinned in [`mise.toml`](../../mise.toml)
(`helm` matches the version pinned in `helm-ci.yml`) and installed by the same bootstrap.

## CI

The [`ci`](../../.github/workflows/ci.yml) workflow runs `task ci` (lint + test) on every PR
via `mise-action`. A pull request into `main` that changes only documentation runs
`task repo:docs` (Prettier, markdownlint, gitleaks) in its place; the security scans still run.
[`docs-only.sh`](../../scripts/docs-only.sh) lists what counts as documentation, and a file that a
script or test starts to read must leave that list. `ci` does **not** cover Helm charts — those
have their own path-filtered [`helm-ci.yml`](../../.github/workflows/helm-ci.yml), triggered only
when `infra/helm/**` changes.
Per-language, path-filtered build/test matrices ([`build-publish.yml`](../../.github/workflows/build-publish.yml))
and the OpenAPI/contract tooling ([`contracts-ci.yml`](../../.github/workflows/contracts-ci.yml),
`task openapi:lint`/`breaking-diff`) shipped as part of **EPIC-13** (#88, closed).
