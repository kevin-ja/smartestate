# Paso: Infra de monitoreo
#
# module.monitoring: tema de SNS y suscripción de ALERT_EMAIL, filtros de métricas sobre el log de la API, latido de
# Route 53 sobre /health, alarmas, Lambda semanal del modelo (domingo 06:00 UTC) y dashboard.
. "$(dirname "${BASH_SOURCE[0]}")/../common/step.sh"

review() {
  check_aws
  check_terraform
  tf_init_infra
  if tf_plan infra -target=module.monitoring; then ok "infra/ (monitoreo): al día"
  else todo "infra/ (monitoreo): hay cambios por aplicar"; fi
}

apply() {
  info "Cambios en infra/ (monitoreo):"
  show_plan infra
  approve_plan infra
  tf_apply infra
}

run_step
