# Paso: Requisitos
#
# El monitoreo vigila la EC2 de la inferencia: tiene que estar encendida (make inference-create). La Lambda semanal
# mide contra el benchmark del lake (ref/benchmark/), que sube el entrenamiento.
. "$(dirname "${BASH_SOURCE[0]}")/../common/step.sh"

review() {
  local state
  have terraform || die "Falta Terraform: corre primero make training-create."
  check_aws
  check_terraform
  [ -f "$ROOT/infra/backend.hcl" ] || die "Falta infra/backend.hcl: corre primero make training-create."
  spin "Buscando la EC2 de inferencia" aws ec2 describe-instances \
    --filters Name=tag:Name,Values=smartestate-inference Name=instance-state-name,Values=pending,running,stopping,stopped \
    --query 'Reservations[0].Instances[0].State.Name' --output text || { show_log; die "AWS no respondió."; }
  state="$(tail -n 1 "$LOG")"
  [ "$state" = "running" ] || die "La EC2 de inferencia no está encendida (estado: $state): corre primero make inference-create."
  ok "EC2 de inferencia: encendida"
  s3_exists "ref/benchmark/benchmark.csv" || die "Falta ref/benchmark/benchmark.csv en el lake: corre primero make training-create."
  ok "Benchmark: ref/benchmark/benchmark.csv"
  ok "Avisos a: $ALERT_EMAIL"
}

apply() { :; }

run_step
