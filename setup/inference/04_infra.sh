# Paso: Infra de inferencia
#
# module.inference_service: red, firewall (solo INFERENCE_ALLOWED_CIDRS y los chequeos de Route 53), EC2, IP fija, rol,
# ECR y logs. Desde aquí cobra. El contenedor lo pone el paso 06.
. "$(dirname "${BASH_SOURCE[0]}")/../common/step.sh"

review() {
  check_aws
  check_terraform
  tf_init_infra
  if tf_plan infra -target=module.inference_service; then ok "infra/ (inferencia): al día"
  else todo "infra/ (inferencia): hay cambios por aplicar"; fi
}

apply() {
  info "Cambios en infra/ (inferencia):"
  show_plan infra
  approve_plan infra
  tf_apply infra
}

run_step
