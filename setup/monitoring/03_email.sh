# Paso: Correo de alarmas
#
# AWS manda a ALERT_EMAIL un correo "AWS Notification - Subscription Confirmation": hasta hacer clic en
# "Confirm subscription", no llega ningún aviso. El paso espera a que lo confirmes.
. "$(dirname "${BASH_SOURCE[0]}")/../common/step.sh"

ADDRESS="module.monitoring.aws_sns_topic_subscription.email[0]"
WAIT=900   # segundos
SUBSCRIPTION=""

pending() {
  aws sns get-subscription-attributes --subscription-arn "$SUBSCRIPTION" --query Attributes.PendingConfirmation --output text
}

review() {
  local state
  check_aws
  check_terraform
  tf_init_infra
  spin "Leyendo la suscripción de SNS" tf infra state show -no-color "$ADDRESS" \
    || die "No hay suscripción de correo en el estado: corre primero make monitoring-create (paso 02)."
  SUBSCRIPTION="$(sed -nE 's/^[[:space:]]*arn[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' "$LOG" | head -n 1)"
  [ -n "$SUBSCRIPTION" ] || die "No hay suscripción de correo en el estado: corre primero make monitoring-create (paso 02)."
  spin "Preguntando a SNS si está confirmada" pending || { show_log; die "SNS no respondió."; }
  state="$(tail -n 1 "$LOG")"
  if [ "$state" = "false" ]; then ok "Correo $ALERT_EMAIL: confirmado"
  else todo "Correo $ALERT_EMAIL: sin confirmar"; fi
}

wait_confirmed() {
  local start=$SECONDS
  until [ "$(pending 2>/dev/null)" = "false" ]; do
    [ $((SECONDS - start)) -lt "$WAIT" ] || return 1
    sleep 15
  done
}

apply() {
  info "Abre el correo \"AWS Notification - Subscription Confirmation\" en $ALERT_EMAIL y haz clic en \"Confirm subscription\"."
  info "Si no llega en 2 min, revisa spam."
  task "Esperando tu confirmación (hasta $((WAIT / 60)) min)" "Correo confirmado" wait_confirmed \
    || die "No se confirmó en $((WAIT / 60)) min. Cuando lo confirmes, vuelve a correr make monitoring-create."
}

run_step
