# Paso: Unity Catalog
#
# infra/uc/ (External Locations, catálogo, schemas y grants), con su estado en el bucket del estado (clave
# uc/terraform.tfstate). La primera vez mueve ahí el estado local que hubiera. Antes de aplicar, apunta el estado al
# workspace actual (infra/uc/sync-workspace-id.sh). Un plan que borre catálogo, schemas o locations se detiene.
. "$(dirname "${BASH_SOURCE[0]}")/../common/step.sh"

UC_KEY="uc/terraform.tfstate"
LOCAL_STATE="$ROOT/infra/uc/terraform.tfstate"
WORKSPACE_ID=""

remote_exists() { aws s3api head-object --bucket "$STATE_BUCKET" --key "$UC_KEY"; }
local_has_resources() { [ -s "$LOCAL_STATE" ] && [ "$(jq '.resources | length' "$LOCAL_STATE" 2>/dev/null)" -gt 0 ]; }

# Init con el estado en S3. Si solo hay estado local, lo copia a S3 una vez y deja el local como respaldo.
init_uc() {
  local stamp
  stamp="$(date +%Y%m%d%H%M%S)"
  if ! spin "Buscando el estado de infra/uc/ en S3" remote_exists && local_has_resources; then
    [ "$SETUP_MODE" != "check" ] || { todo "Estado de infra/uc/: es local, falta moverlo a S3"; return 1; }
    cp -p "$LOCAL_STATE" "$LOCAL_STATE.local.$stamp" || die "No se pudo respaldar el estado local de infra/uc/."
    tf_init infra/uc -backend-config=../backend.hcl -backend-config="key=$UC_KEY" -migrate-state -force-copy
    ok "Estado de infra/uc/ movido a s3://$STATE_BUCKET/$UC_KEY (respaldo: infra/uc/terraform.tfstate.local.$stamp)"
  else
    tf_init infra/uc -backend-config=../backend.hcl -backend-config="key=$UC_KEY" -reconfigure
  fi
  # El estado local ya no se usa: se aparta para que nadie lo tome por el vigente.
  if [ "$SETUP_MODE" != "check" ] && [ -f "$LOCAL_STATE" ]; then mv "$LOCAL_STATE" "$LOCAL_STATE.local.$stamp.old"; fi
  return 0
}

# ¿Algún recurso del estado apunta a otro workspace?
state_points_elsewhere() {
  tf infra/uc state pull > "$WORK/uc.tfstate" || return 1
  jq -e --arg id "$WORKSPACE_ID" \
    '[.. | objects | select(has("provider_config")) | .provider_config[]?.workspace_id | select(. != null and . != $id)] | length > 0' \
    "$WORK/uc.tfstate" >/dev/null
}

DO_SYNC=0
review() {
  DO_SYNC=0
  check_aws
  check_iac
  check_terraform
  tf_init_infra
  tf_output infra databricks_workspace_id || die "No hay workspace: corre primero make training-create (paso 08)."
  WORKSPACE_ID="$OUT"
  init_uc || return
  if state_points_elsewhere; then
    todo "Estado de infra/uc/: apunta a un workspace anterior"; DO_SYNC=1
    return   # el plan fallaría con "workspace_id mismatch" hasta sincronizarlo
  fi
  if tf_plan infra/uc; then ok "infra/uc/: al día"; else todo "infra/uc/: hay cambios por aplicar"; fi
}

apply() {
  if [ "$DO_SYNC" -eq 1 ]; then
    task "Apuntando el estado de infra/uc/ al workspace $WORKSPACE_ID" "Estado de infra/uc/ sincronizado" \
      bash "$ROOT/infra/uc/sync-workspace-id.sh" || die "Falló sync-workspace-id.sh (ver el error arriba)."
    tf_plan infra/uc && return
  fi
  info "Cambios en infra/uc/:"
  show_plan infra/uc
  approve_plan infra/uc
  tf_apply infra/uc
}

run_step
