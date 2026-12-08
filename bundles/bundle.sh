#!/usr/bin/env bash
# Corre `databricks bundle <args>` sobre el bundle de un pipeline (bundles/<pipeline>/), con el
# host y las variables del lake solo para este proceso (bundles/workspace_env.sh). Así nunca queda
# un DATABRICKS_* exportado en la terminal donde corre Terraform.
#
# Uso:  bash bundles/bundle.sh data validate
#       bash bundles/bundle.sh data deploy -t dev
#       bash bundles/bundle.sh data run data_pipeline -t dev --params ingest_date=2026-09-26
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"

pipeline="${1:?Uso: bash bundles/bundle.sh <pipeline> <args de databricks bundle>}"
shift
bundle_dir="$repo/bundles/$pipeline"
[[ -f "$bundle_dir/databricks.yml" ]] || { echo "No existe $bundle_dir/databricks.yml" >&2; exit 1; }

# MLflow guarda el commit del deploy (tag git_commit). Con cambios sin commit, ese hash no sería el
# código que corre: se rechaza el deploy (docs/entrenamiento.md §5.2).
if [[ "${1:-}" == "deploy" && -n "$(git -C "$repo" status --porcelain)" ]]; then
  echo "Hay cambios sin commit: haz commit antes de desplegar." >&2
  exit 1
fi

. "$repo/bundles/workspace_env.sh"
export BUNDLE_VAR_raw_root="$lake/raw"
export BUNDLE_VAR_ref_root="$lake/ref"
export BUNDLE_VAR_runs_root="$lake/runs"
export BUNDLE_VAR_models_root="$lake/models"
BUNDLE_VAR_jobs_sp_id="$(tf_out databricks_jobs_sp_application_id)" || true
[[ -n "$BUNDLE_VAR_jobs_sp_id" ]] || { echo "Falta el SP de los jobs en el estado de Terraform: corre make training-create." >&2; exit 1; }
export BUNDLE_VAR_jobs_sp_id

# La caché local (.databricks/bundle/) guarda IDs de jobs y policies del workspace donde se
# desplegó, pero no su host. Cada sesión recrea el workspace: con IDs viejos el deploy falla con
# 403 PERMISSION_DENIED. Se anota el host y, si cambió, se borra la caché antes de correr.
cache_dir="$bundle_dir/.databricks/bundle"
host_marker="$bundle_dir/.databricks/workspace_host"
if [[ -d "$cache_dir" && "$(cat "$host_marker" 2>/dev/null)" != "$DATABRICKS_HOST" ]]; then
  rm -rf "$cache_dir"
  echo "Caché del bundle borrada: era de otro workspace." >&2
fi
mkdir -p "$bundle_dir/.databricks"
echo "$DATABRICKS_HOST" > "$host_marker"

cd "$bundle_dir"
exec databricks bundle "$@"
