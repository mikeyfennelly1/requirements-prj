#!/usr/bin/env bash
#
# Analyze class coupling, dependencies and function complexity across
# GeoModelKernel and GeoModelIO using SciTools Understand (Educational 8.1).
#
# It drives the `und` command-line tool to build + analyze a project database,
# dumps the full metrics table, and then runs understand_report.py (via the
# Understand-bundled `upython`) to produce focused coupling / complexity /
# dependency CSVs.
#
# Requires `und` (and `upython`) on PATH. In this repo that is provided by the
# Understand Nix package — enter it with:  nix develop .#analysis
#
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/.." && pwd)"

# --- Source trees to analyze ----------------------------------------------
KERNEL="$repo/GeoModel/GeoModelCore/GeoModelKernel"
IO="$repo/GeoModel/GeoModelIO"

OUT="${1:-$here/out}"
DB="$OUT/geomodel.und"

for d in "$KERNEL" "$IO"; do
  [[ -d "$d" ]] || { echo "ERROR: source dir not found: $d" >&2; exit 1; }
done
command -v und >/dev/null || { echo "ERROR: 'und' not on PATH (try: nix develop .#analysis)" >&2; exit 1; }

echo "==> Understand version"
und version || true

mkdir -p "$OUT"
rm -f "$DB"

echo "==> Creating C++ project database: $DB"
und create -db "$DB" -languages c++

echo "==> Adding source trees"
und -db "$DB" add "$KERNEL" "$IO"

# Make the parser resilient: analyze headers, follow includes within the repo.
und -db "$DB" settings -C++AddFoundFilesToProject on
und -db "$DB" settings -C++Standard "C++20" || true

echo "==> Analyzing (parsing sources)"
und -db "$DB" analyze -all

echo "==> Exporting full metrics table (all entities, all metrics)"
und -db "$DB" settings \
  -metrics all \
  -metricsOutputFile "$OUT/understand_metrics_all.csv" \
  -metricsWriteColumnTitles on \
  -metricsDeclaredInFile on \
  -metricsFileNameDisplayMode FullPath
und -db "$DB" metrics

echo "==> Building focused coupling / complexity / dependency reports"
# Prefer Understand's bundled interpreter; fall back to python3 if the module
# path is already exported on PYTHONPATH.
if command -v upython >/dev/null; then
  PY=upython
else
  PY=python3
fi
"$PY" "$here/understand_report.py" "$DB" "$OUT" "$KERNEL" "$IO"

echo
echo "==> Done. Reports in: $OUT"
ls -1 "$OUT"/*.csv
