#!/usr/bin/env bash
# Fail when a rendered pod would mount the namespace's ServiceAccount token (#865, NFR-SEC-1).
# None of our pods calls the Kubernetes API, so a token there is only useful to an attacker.
# Reads manifests on stdin; run by helm-ci.yml:
#
#   helm template beekeepingit infra/helm/beekeepingit | scripts/check-pod-token-mount.sh
#
# A workload that does need the API gets its own ServiceAccount and an exception here, by name.
set -euo pipefail

# Every pod spec, whatever the kind (Pod, Deployment, Job, CronJob, ...): a map with `containers`.
pods="$(yq -N '. as $doc | .. | select(tag == "!!map" and has("containers")) |
  $doc.kind + "/" + $doc.metadata.name + " " + (.automountServiceAccountToken == false | tostring)')"

if [ -z "$pods" ]; then
  echo "✗ [pod-token-mount] no pod found in the input, nothing was checked" >&2
  exit 1
fi
if bad="$(grep -v ' true$' <<<"$pods")"; then
  echo "✗ [pod-token-mount] these pods mount a ServiceAccount token:" >&2
  sed 's/^/    /; s/ false$//' <<<"$bad" >&2
  echo "  Add 'automountServiceAccountToken: false' to the pod spec (#865)." >&2
  exit 1
fi
echo "✓ [pod-token-mount] $(grep -c . <<<"$pods") pod(s), none mounts a ServiceAccount token"
