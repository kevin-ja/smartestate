# Paso: Usuario diario
#
# Login del usuario diario (DBX_DAILY_USER_EMAIL, no admin) en el workspace actual: perfil smartestate-dev, el que
# usan scripts/bundle.sh y scripts/t1_logs.sh. Cada workspace nuevo pide un login nuevo.
. "$(dirname "${BASH_SOURCE[0]}")/../common/step.sh"

HOST=""

dev_user() { databricks current-user me -p "$DEV_PROFILE" -o json 2>/dev/null | jq -r '.userName // empty'; }

review() {
  check_aws
  have databricks || die "Falta Databricks CLI."
  tf_init_infra
  tf_output infra databricks_workspace_url || die "No hay workspace: corre primero make training-create (paso 08)."
  HOST="$OUT"
  if [ "$(cfg_get "$DEV_PROFILE" host)" != "$HOST" ]; then todo "Perfil '$DEV_PROFILE': no apunta al workspace actual"; return; fi
  if [ "$(dev_user)" = "$DBX_DAILY_USER_EMAIL" ]; then ok "Perfil '$DEV_PROFILE': $DBX_DAILY_USER_EMAIL en $HOST"
  else todo "Perfil '$DEV_PROFILE': sin sesión de $DBX_DAILY_USER_EMAIL"; fi
}

apply() {
  # El CLI rechaza --host si el perfil guarda el de un workspace anterior: se borra la sección, con copia.
  if [ -n "$(cfg_get "$DEV_PROFILE" host)" ] && [ "$(cfg_get "$DEV_PROFILE" host)" != "$HOST" ]; then
    cfg_remove "$DEV_PROFILE" || die "No se pudo limpiar el perfil $DEV_PROFILE."
  fi
  info "Se abrirá tu navegador: entra con $DBX_DAILY_USER_EMAIL (usuario diario, NO el admin)."
  databricks auth login --host "$HOST" --profile "$DEV_PROFILE" || die "No se pudo iniciar sesión en el workspace."
}

run_step
