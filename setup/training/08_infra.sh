# Paso: Infra de entrenamiento
#
# infra/ solo con los módulos del entrenamiento (TRAINING_TARGETS): lake, roles, workspace, metastore, identidades,
# policies de cómputo y las variables de Actions del workflow Training. No toca la inferencia ni el monitoreo.
# Muestra el plan; reemplazar o destruir pregunta, y tocar datos se detiene.
. "$(dirname "${BASH_SOURCE[0]}")/../common/step.sh"

TARGETS=()

review() {
  check_aws
  check_iac
  check_github
  check_terraform
  tf_github_identity
  ok "Identidad OIDC del repo: $SUBJECT_PREFIX"
  tf_init_infra
  TARGETS=()
  while IFS= read -r line; do TARGETS+=("$line"); done <<EOF
$(targets "$TRAINING_TARGETS")
EOF
  if tf_plan infra "${TARGETS[@]}"; then ok "infra/ (entrenamiento): al día"
  else todo "infra/ (entrenamiento): hay cambios por aplicar"; fi
}

apply() {
  info "Cambios en infra/ (entrenamiento):"
  show_plan infra
  approve_plan infra
  tf_apply infra
}

run_step
