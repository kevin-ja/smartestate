# Paso: Despliegue
#
# Lanza el workflow Inference con la corrida del paso 05 y espera a que termine: prueba la imagen, la pone en la EC2
# con Ansible y, solo si queda sana, escribe runs/production.json. Si la imagen de producción ya no está en ECR (tras
# make inference-destroy), el workflow la construye desde main. Al final consulta /version desde tu IP.
. "$(dirname "${BASH_SOURCE[0]}")/../common/step.sh"
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

PORT=8000
WAIT_RUN=60   # segundos para que GitHub muestre la corrida lanzada
API=""

serving() { curl -fsS --max-time 5 "$API/version" | jq -r '.run_id // empty'; }

review() {
  local current
  check_aws
  check_github
  check_terraform
  tf_init_infra
  tf_output infra inference_public_ip || die "No hay EC2 de inferencia: corre primero make inference-create (paso 04)."
  API="http://$OUT:$PORT"
  choose_run
  current="$(serving 2>/dev/null)"
  if [ "$current" = "$TARGET_RUN" ]; then ok "API ($API): sirve la corrida $TARGET_RUN"
  elif [ -n "$current" ]; then todo "API ($API): sirve $current, se pide $TARGET_RUN"
  else todo "API ($API): sin desplegar o no responde"; fi
}

# Hace 10 s, en UTC: margen para el reloj de GitHub.
since() { date -u -v-10S +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d '10 seconds ago' +%Y-%m-%dT%H:%M:%SZ; }

find_run() {
  github "repos/$REPO/actions/workflows/inference.yml/runs?event=workflow_dispatch&per_page=5" \
    --jq "[.workflow_runs[] | select(.created_at >= \"$1\")][0].id // empty"
}

apply() {
  local start run_id=""
  start="$(since)"
  task "Lanzando el workflow Inference (run_id $TARGET_RUN)" "Workflow lanzado" \
    gh workflow run inference.yml -R "$REPO" --ref main -f run_id="$TARGET_RUN" || die "GitHub no lanzó el workflow."
  local waited=0
  while [ -z "$run_id" ] && [ "$waited" -lt "$WAIT_RUN" ]; do sleep 5; waited=$((waited + 5)); run_id="$(find_run "$start")"; done
  [ -n "$run_id" ] || die "GitHub no muestra la corrida lanzada. Revísala en https://github.com/$REPO/actions/workflows/inference.yml"
  info "Síguelo en: https://github.com/$REPO/actions/runs/$run_id"
  spin "Esperando al workflow Inference (tests, imagen y despliegue; ~10 min)" \
    gh run watch "$run_id" -R "$REPO" --exit-status --interval 20 \
    || die "El workflow Inference falló: https://github.com/$REPO/actions/runs/$run_id (producción no cambió)."
  ok "Workflow Inference: terminó bien"
}

run_step
