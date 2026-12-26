---
description: Update the short code maps in docs/CODEMAPS/ after routes, tables or dependencies change.
---

# /update-codemaps

Bring the files in `docs/CODEMAPS/` in line with the code: `architecture.md`, `backend.md`,
`frontend.md`, `data.md` and `dependencies.md`.

- Read the code, not the old map, for what each file claims.
- Keep each file short: paths, routes, tables and how they connect. No code blocks copied from the
  source.
- Update only what changed, and the "Generated" header of each file you touch.
- Say in the PR description what changed in the maps.
