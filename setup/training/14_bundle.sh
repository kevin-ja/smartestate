# Paso: Bundle
#
# `databricks bundle validate` del pipeline de datos, como el usuario diario, contra el workspace actual.
. "$(dirname "${BASH_SOURCE[0]}")/../common/step.sh"

review() {
  check_aws
  tf_init_infra
  if spin "Validando el bundle de datos" bash "$ROOT/bundles/bundle.sh" data validate; then ok "Bundle de datos: válido"
  else show_log; die "El bundle no es válido (ver el error arriba)."; fi
}

apply() { :; }

run_step
