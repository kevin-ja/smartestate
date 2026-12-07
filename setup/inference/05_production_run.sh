# Paso: Corrida a servir
#
# Elige la corrida (RUN_ID de make inference-deploy, la de runs/production.json o el champion) y comprueba que sus
# artefactos existan: la limpieza del entrenamiento borra las corridas viejas. Solo lee; no cambia nada.
. "$(dirname "${BASH_SOURCE[0]}")/../common/step.sh"
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

review() {
  check_aws
  choose_run
  spin "Revisando los artefactos de la corrida $TARGET_RUN" run_artifacts_ok "$TARGET_RUN" \
    || { show_log; die "La corrida $TARGET_RUN ($TARGET_FROM) ya no tiene sus artefactos. Elige otra: make inference-deploy RUN_ID=<run_id>"; }
  ok "Corrida a servir: $TARGET_RUN ($TARGET_FROM)"
}

apply() { :; }

run_step
