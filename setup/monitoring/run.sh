# Paso: Prueba de punta a punta
#
# Tráfico sintético contra la API (tests/performance/smoke.py: 2 usuarios, 5 min, 90 % de clics del benchmark) y luego
# tests/performance/verify_monitoring.py: que cada clic dejó su línea en el log, que la Lambda semanal da lo mismo que el cálculo
# local y que producción coincide con el entrenamiento. Escribe el CSV semanal de esa ventana; no cambia nada más.
. "$(dirname "${BASH_SOURCE[0]}")/../common/step.sh"

DURATION="5m"
SETTLE=180   # segundos: con 60 s, Logs Insights aún no tenía todas las líneas y la Lambda contaba menos
HOST=""

utc_now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

review() {
  [ -x "$ROOT/ss/bin/locust" ] || die "Falta locust en ss/: corre primero make training-create (paso 05)."
  check_aws
  check_terraform
  tf_init_infra
  tf_output infra inference_public_ip || die "No hay EC2 de inferencia: corre primero make inference-create."
  HOST="http://$OUT:8000"
  tf_output infra monitoring_weekly_metrics_function || die "No hay monitoreo: corre primero make monitoring-create."
  ok "API: $HOST"
  todo "Prueba de punta a punta: sin correr"
}

apply() {
  local start end
  start="$(utc_now)"
  info "Tráfico sintético durante $DURATION contra $HOST ($start)."
  ( cd "$ROOT/tests/performance" && RUNS_ROOT="s3://$LAKE_BUCKET/runs" \
      "$ROOT/ss/bin/locust" -f smoke.py --host "$HOST" --headless -u 2 -r 1 --run-time "$DURATION" --only-summary ) \
    || die "El tráfico sintético falló (ver el resumen arriba)."
  end="$(utc_now)"
  info "Comprobando el monitoreo sobre $start → $end (espera $((SETTLE / 60)) min a que lleguen los logs)."
  "$ROOT/ss/bin/python" "$ROOT/tests/performance/verify_monitoring.py" --start "$start" --end "$end" \
    --profile "$AWS_PROFILE" --region "$REGION" --settle-seconds "$SETTLE" || die "El monitoreo no pasó la comprobación (ver arriba)."
}

verify() { ok "Monitoreo comprobado de punta a punta"; }

run_step
