# 🐝 BeekeepingIT

Field-management app for beekeepers — manage **apiaries, activities, journeys, and
todos**, with an **offline-first** mobile/tablet client, a **web admin app**, and an
**AI assistant**. Built for a single organization in Portugal first, with
a multi-organization path kept open.

> **Status:** Requirements captured (incl. an **intended** stack/architecture) and a
> **backlog** filed as [GitHub Issues](https://github.com/TiagoJVO/beekeepingit/issues).
> The **M0-M2 walking skeleton has landed end-to-end**: the single-cluster k8s platform + Helm
> umbrella chart (`infra/`), contract-first OpenAPI specs (`contracts/`), all four domain
> services — `identity`, `organizations`, `apiaries`, `sync` — plus the shared
> `servicetemplate`/`shared` libraries, and the Flutter PWA client (`client/`) with OIDC login,
> offline-first sync, and apiary CRUD. The **React + TS web admin app** (`admin/`) has begun
> (M7): OIDC login + an admin-role guard scaffold (`#72`). An organization's data can be exported
> as CSV or JSON ([export](docs/architecture/export.md)). Source of truth (intent) is
> [requirements/](requirements/); `docs/` documents the system as it's built.

## Intended stack (not final)

Direction we currently intend to take — revisitable, like the requirements: **Flutter**
client (Web/PWA first → Android → iOS) · **Go** services · **React/TS** admin ·
**PostgreSQL + PostGIS** with client offline sync · **Authentik** (OIDC, provider-agnostic) ·
**cloud AI** first.
Reasoning and detail: [requirements/tech-stack.md](requirements/tech-stack.md); the
decisions behind it: [requirements/decisions.md](requirements/decisions.md) (`D-5`…`D-10`).

## Repository layout (monorepo)

```text
beekeepingit/
├── requirements/      # Source of truth (intent): context, FRs, NFRs, decisions, open questions
├── docs/              # As-built architecture, tech stack, ADRs, CODEMAPS (see docs/README.md)
├── infra/             # k8s cluster bring-up/teardown + Helm umbrella chart (EPIC-13)
├── contracts/         # Contract-first OpenAPI specs (identity/organizations/apiaries/sync)
├── services/          # Go backend: identity, organizations, apiaries, activities, sync + shared/ (infra
│                      #   library, #85) + servicetemplate/ (shared service template, #20)
├── client/            # Flutter PWA — shell, routing, theming, state mgmt, sync, i18n (#21)
├── admin/             # React + TS web admin app — online-only, OIDC + admin-role guard (#72)
├── .claude/           # AI rules, skills + settings
├── .github/           # Issue templates, PR template, label taxonomy
├── taskfiles/         # Per-language task definitions (go-task)
├── scripts/           # Dev scripts (bootstrap, hooks)
├── mise.toml          # Pinned toolchains + tools
├── Taskfile.yml       # Task runner: lint / format / test / build
├── CLAUDE.md          # Operating manual for AI contributors (start here)
└── CONTRIBUTING.md    # Branching, commits, PR process
```

Code directories (`services/`, `client/`, `admin/`, `infra/`) appear as work needs them
(`D-9`) — nothing is pre-scaffolded.

## Development

One-command bootstrap (Linux / macOS / **WSL2 on Windows**):

```sh
./scripts/bootstrap.sh          # installs mise + toolchains + git hooks
```

Then use the task runner — the same verbs across every language:

```sh
task lint      # lint everything (repo hygiene + each package)
task format    # auto-format
task test      # run tests
task build     # build packages
```

Tooling: **mise** (toolchains) · **go-task** (runner) · **lefthook** (git hooks). Setup,
conventions, and how targets stay green before any code exists:
[docs/development/tooling.md](docs/development/tooling.md) · rationale in
[ADR-0008](docs/adr/0008-monorepo-tooling.md).

## Documentation

| Area                                     | Location                                                                                                                  |
| ---------------------------------------- | ------------------------------------------------------------------------------------------------------------------------- |
| **AI contributor manual**                | [CLAUDE.md](CLAUDE.md)                                                                                                    |
| Contributing (branches/commits/PRs)      | [CONTRIBUTING.md](CONTRIBUTING.md)                                                                                        |
| Dev tooling & conventions (setup, tasks) | [docs/development/tooling.md](docs/development/tooling.md)                                                                |
| Requirements & scope (source of truth)   | [requirements/README.md](requirements/README.md)                                                                          |
| Decisions · open questions               | [requirements/decisions.md](requirements/decisions.md) · [requirements/open-questions.md](requirements/open-questions.md) |
| Backlog (epics, stories, milestones)     | [GitHub Issues](https://github.com/TiagoJVO/beekeepingit/issues) (epics: `type/epic`) · Project board                     |
| Intended stack/architecture              | [requirements/tech-stack.md](requirements/tech-stack.md)                                                                  |
| Built-system docs (as implemented)       | [docs/](docs/)                                                                                                            |

## Project management

Work is tracked on **GitHub** (Issues + Projects):

- **Issues** are filed via the templates in [.github/ISSUE_TEMPLATE](.github/ISSUE_TEMPLATE).
- **Labels** are defined in [.github/labels.yml](.github/labels.yml) (apply with a
  label-sync tool or `gh`).
- **Epics/stories** live as [GitHub Issues](https://github.com/TiagoJVO/beekeepingit/issues)
  (epics labelled `type/epic`) — generated from the original Markdown backlog and tracked on
  the Project board.

## Key constraints (see requirements for detail)

- Offline-first field use (gloves-friendly UX); sync when online.
- Full microservices on a single Kubernetes cluster; infra-abstracted & cloud-portable.
- Organization = tenant boundary; RBAC (admin/user); audit history for all entities.
- Cloud AI first (on-device later); English + Portuguese; GDPR.

## Licence and trademark

- **Code:** licensed under the [PolyForm Noncommercial License 1.0.0](LICENSE). Anyone may read, use, change and
  share it for a noncommercial purpose, such as personal use, study or research. Charities, schools, public
  research, health and environmental bodies and governments may use it too. Any other commercial use needs
  permission from the copyright holder. The text of the licence decides. The code is public, but this is not an
  open source licence.
- **Earlier versions:** every version published before this change, `v0.0.1-rc27` and the later commits on `main`
  included, came out under the AGPL-3.0 and stays available under it.
- **Work of others:** the typefaces, libraries and services that the project uses keep their own licences.
- **Melargil name and logo:** Melargil® is a registered trademark for honey and natural bee products. Only the
  owners of the trademark may use its name and logo, the bee included. The code licence gives no right to
  them, so a copy of this project made by anyone else must use its own name and logo in their place.
