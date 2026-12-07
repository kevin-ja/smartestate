# Paso: Destruir el monitoreo
#
# terraform destroy -target=module.monitoring. Si el plan incluye algo fuera de ese módulo (p. ej. la EC2), se detiene
# sin aplicar nada. Va antes de make inference-destroy. Repetirlo es seguro.
. "$(dirname "${BASH_SOURCE[0]}")/../common/step.sh"

TARGET="module.monitoring"

review() {
  check_aws
  check_terraform
  tf_init_infra
  if ! module_exists; then ok "Monitoreo: no existe"; return; fi
  tf_plan infra -destroy -target="$TARGET"
  todo "Monitoreo: existe"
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
