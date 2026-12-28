#!/usr/bin/env bash
# Scan what our charts render for insecure pods (#972, NFR-SEC-1). trivy's own Helm renderer
# cannot render the umbrella chart, and only warns. Run by security-scan.yml:
#
#   scripts/scan-rendered-charts.sh
#
# Needs helm, python3 and trivy (TRIVY names another binary). Fails on a HIGH or CRITICAL finding,
# and on a pod that may run as root (KSV-0012, MEDIUM). Accepted findings are in .trivyignore.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
trivy="${TRIVY:-trivy}"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/charts" "$tmp/scan"

# Copies, so that the dependency build writes nothing into the repository.
cp -r "$root/infra/helm/beekeepingit" "$tmp/charts/umbrella"
helm dependency build "$tmp/charts/umbrella" >/dev/null
# The alert sink alone, with its parent's template helpers: the other observability charts are
# not ours and need the network.
cp -r "$root/infra/helm/observability/charts/alert-webhook-sink" "$tmp/charts/sink"
cp "$root/infra/helm/observability/templates/_helpers.tpl" "$tmp/charts/sink/templates/_parent.tpl"

# render <name> <chart> [helm args...]
render() {
  local out="$tmp/scan/$1.yaml" chart="$tmp/charts/$2"
  shift 2
  helm template beekeepingit "$chart" "$@" >"$out"
  if ! grep -q '^kind:' "$out"; then
    echo "✗ [chart-scan] $(basename "$out") rendered nothing" >&2
    exit 1
  fi
}

render default umbrella
for env in dev staging prod; do
  render "$env" umbrella -f "$tmp/charts/umbrella/environments/$env.yaml"
done
# Pods that no environment turns on.
render migrator-transition umbrella --set postgres.migratorTransition.enabled=true
render backups umbrella -f "$tmp/charts/umbrella/environments/staging.yaml" \
  --set global.backups.enabled=true
render alert-webhook-sink sink

# A pod with no securityContext: it must be reported, or the scan has stopped looking.
cat >"$tmp/scan/control.yaml" <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: control
spec:
  selector:
    matchLabels: { app: control }
  template:
    metadata:
      labels: { app: control }
    spec:
      containers:
        - name: control
          image: busybox:1.37
YAML

"$trivy" config --quiet --format json --severity MEDIUM,HIGH,CRITICAL \
  --ignorefile "$root/.trivyignore" "$tmp/scan" >"$tmp/report.json"

python3 - "$tmp/report.json" "$tmp/scan" <<'PY'
import json, os, sys

with open(sys.argv[1], encoding="utf-8") as f:
    results = json.load(f).get("Results") or []
rendered = set(os.listdir(sys.argv[2]))
scanned = {r["Target"] for r in results}
findings = [(r["Target"], m) for r in results for m in r.get("Misconfigurations") or []
            if m.get("Status") == "FAIL"]

problems = [f"{name} was not scanned" for name in sorted(rendered - scanned)]
control = {m["ID"] for target, m in findings if target == "control.yaml"}
problems += [f"the control pod was not reported for {check}"
             for check in ("KSV-0012", "KSV-0014", "KSV-0118") if check not in control]
problems += sorted({f"{target}: {m['ID']} {m['Severity']}: {m['Message']}"
                    for target, m in findings
                    if target != "control.yaml"
                    and (m["Severity"] in ("HIGH", "CRITICAL") or m["ID"] == "KSV-0012")})

if problems:
    print("\n".join(f"✗ [chart-scan] {p}" for p in problems), file=sys.stderr)
    sys.exit(1)
print(f"✓ [chart-scan] {len(rendered) - 1} rendered chart(s), no finding")
PY
