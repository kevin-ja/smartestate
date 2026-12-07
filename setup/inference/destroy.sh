# Paso: Destruir lo que cobra
#
# terraform destroy -target=module.inference_service: EC2, IP, red, ECR (con sus imágenes) y logs. Si el plan incluye
# algo fuera de ese módulo, se detiene sin aplicar nada. El monitoreo depende de la EC2: se destruye antes
# (make monitoring-destroy). Repetirlo es seguro.
. "$(dirname "${BASH_SOURCE[0]}")/../common/step.sh"

TARGET="module.inference_service"

review() {
  check_aws
  check_terraform
  tf_init_infra
  if tf infra state list 2>/dev/null | grep -q '^module\.monitoring\.'; then
    die "El monitoreo sigue arriba y depende de la EC2: corre primero make monitoring-destroy."
  fi
  if ! module_exists; then ok "Inferencia: no existe"; return; fi
  tf_plan infra -destroy -target="$TARGET"
  todo "Inferencia: existe"
}

# Recursos del módulo en el estado (los data sources no cuentan). No se usa el código de salida del plan: con -target,
# las salidas de infra/ que apuntan al módulo lo marcan con cambios aunque ya no quede nada.
module_exists() {
  spin "Buscando $TARGET en el estado" tf infra state list || { show_log; die "No se pudo leer el estado de infra/."; }
  grep "^$TARGET\." "$LOG" | grep -v "^$TARGET\.data\." | grep -q .
}

guard_plan() {
  local bad
  tf infra show -json "$WORK/plan" > "$WORK/plan.json" || die "No se pudo leer el plan."
  bad="$(jq -r --arg t "$TARGET." '.resource_changes[]? | select(.change.actions | index("delete"))
    | select(.address | startswith($t) | not) | .address' "$WORK/plan.json")"
  if [ -n "$bad" ]; then
    printf '%s\n' "$bad" | sed 's/^/      - /' >&2
    die "El plan borraría recursos fuera de $TARGET (arriba). No se aplicó nada."
  fi
  info "Se borran $(jq '[.resource_changes[]? | select(.change.actions | index("delete"))] | length' "$WORK/plan.json") recursos (solo $TARGET)"
}

apply() {
  guard_plan
  tf_apply infra
}

run_step
