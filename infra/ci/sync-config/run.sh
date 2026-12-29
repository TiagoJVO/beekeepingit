#!/usr/bin/env bash
# Runs sync-config.test.mjs inside the PowerSync image we deploy: it holds the evaluator of that
# version and the Node the evaluator needs. Needs docker and python3 with PyYAML. No cluster.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
image="$(python3 -c 'import sys, yaml
image = yaml.safe_load(open(sys.argv[1]))["powersync"]["image"]
print(image["repository"] + ":" + str(image["tag"]))' "$repo/infra/helm/beekeepingit/values.yaml")"

# The test is named in full: `node --test` exits 0 on a pattern that matches nothing.
docker run --rm --network none -v "$repo:/repo:ro" --entrypoint node "$image" \
  --test /repo/infra/ci/sync-config/sync-config.test.mjs
