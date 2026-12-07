# Paso: Requisitos
#
# Sesiones de AWS y GitHub, lo que deja el entrenamiento (bucket de estado y lake) y tu IP dentro de
# INFERENCE_ALLOWED_CIDRS: la API solo acepta llamadas de esas IP y el paso 06 la consulta desde aquí.
. "$(dirname "${BASH_SOURCE[0]}")/../common/step.sh"

# in_cidrs <ip> <cidr,cidr…> -> 0 si la IP cae en alguno
in_cidrs() {
  python3 -c 'import ipaddress, sys
ip = ipaddress.ip_address(sys.argv[1])
sys.exit(0 if any(ip in ipaddress.ip_network(c.strip(), strict=False) for c in sys.argv[2].split(",")) else 1)' "$1" "$2"
}

review() {
  local tool my_ip
  for tool in terraform aws gh jq curl python3; do have "$tool" || die "Falta $tool: corre primero make training-create."; done
  check_aws
  check_github
  check_terraform
  [ -f "$ROOT/infra/backend.hcl" ] || die "Falta infra/backend.hcl: corre primero make training-create."
  spin "Buscando el lake" aws s3api head-bucket --bucket "$LAKE_BUCKET" || die "No existe $LAKE_BUCKET: corre primero make training-create."
  ok "Lake: $LAKE_BUCKET"
  spin "Consultando tu IP pública" curl -fsS --max-time 5 https://checkip.amazonaws.com || die "No se pudo consultar tu IP pública."
  my_ip="$(tail -n 1 "$LOG" | tr -d '[:space:]')"
  in_cidrs "$my_ip" "$INFERENCE_ALLOWED_CIDRS" \
    || die "Tu IP ($my_ip) no está en INFERENCE_ALLOWED_CIDRS: agrégala en .env (p. ej. $my_ip/32) y vuelve a correr."
  ok "Tu IP ($my_ip) está autorizada a llamar a la API"
}

apply() { :; }

run_step
