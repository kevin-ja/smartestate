# Paso: Workspace listo
#
# Espera a que la URL del workspace responda (DNS y arranque tardan unos minutos tras crearlo).
. "$(dirname "${BASH_SOURCE[0]}")/../common/step.sh"

WAIT=600   # segundos
HOST=""

responds() {
  local code
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$HOST/login.html")"
  case "$code" in 200|30[0-9]) return 0 ;; *) return 1 ;; esac
}

review() {
  check_aws
  tf_init_infra
  tf_output infra databricks_workspace_url || die "No hay workspace: corre primero make training-create (paso 08)."
  HOST="$OUT"
  if responds; then ok "Workspace en línea: $HOST"; else todo "Workspace: todavía no responde ($HOST)"; fi
}

wait_workspace() {
  local start=$SECONDS
  until responds; do
    [ $((SECONDS - start)) -lt "$WAIT" ] || return 1
    sleep 15
  done
}

apply() {
  task "Esperando a que el workspace responda (hasta $((WAIT / 60)) min)" "Workspace en línea" wait_workspace \
    || die "El workspace no respondió en $((WAIT / 60)) min: $HOST"
}

run_step
