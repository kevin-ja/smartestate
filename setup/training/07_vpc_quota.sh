# Paso: Cupo de VPCs
#
# AWS permite 5 VPCs por región y el workspace crea una. Si no hay espacio, borra las VPCs huérfanas que dejan los
# workspaces destruidos (setup/training/delete_orphan_vpcs.sh). Nunca toca una VPC con interfaces de red vivas.
. "$(dirname "${BASH_SOURCE[0]}")/../common/step.sh"

VPC_LIMIT=5
COUNT=0

count_vpcs() { aws ec2 describe-vpcs --query 'length(Vpcs)' --output text; }

review() {
  check_aws
  spin "Contando VPCs en $REGION" count_vpcs || { show_log; die "No se pudieron contar las VPCs."; }
  COUNT="$(tail -n 1 "$LOG")"
  if [ "$COUNT" -lt "$VPC_LIMIT" ]; then ok "VPCs: $COUNT/$VPC_LIMIT, hay espacio para el workspace"
  else todo "VPCs: $COUNT/$VPC_LIMIT, sin espacio para el workspace"; fi
}

apply() {
  local attempt
  for attempt in 1 2; do
    spin "Borrando VPCs huérfanas de Databricks (intento $attempt)" bash "$ROOT/setup/training/delete_orphan_vpcs.sh"
    spin "Contando VPCs en $REGION" count_vpcs && [ "$(tail -n 1 "$LOG")" -lt "$VPC_LIMIT" ] && return
    # Los endpoints se borran en segundo plano: la segunda pasada suele terminar el trabajo.
    if [ "$attempt" -eq 1 ]; then info "AWS termina de borrar los endpoints: se reintenta en 2 min."; sleep 120; fi
  done
}

run_step
