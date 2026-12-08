# Paso: Destruir lo que cobra
#
# terraform destroy -target=module.dbx_workspace (y lo que vive dentro del workspace), luego los NAT Gateways de su VPC,
# sus IP y las VPCs huérfanas. Nunca destruye el lake, los roles, el bucket raíz, el metastore ni infra/uc/: si el
# plan incluye un tipo de recurso fuera de ALLOWED_TYPES, se detiene sin aplicar nada. Repetirlo es seguro.
. "$(dirname "${BASH_SOURCE[0]}")/../common/step.sh"

VPC_TAG="databricks-WorkerEnvId*"
DESTROY_WAIT=600   # segundos: el borrado del workspace es asíncrono

# Lo único que el destroy puede borrar: el workspace y lo que vive dentro de él.
# databricks_instance_profile es solo el registro en el workspace; el de AWS sigue protegido.
# github_actions_variable: solo DATABRICKS_HOST depende del workspace; así el workflow falla claro si está apagado.
ALLOWED_TYPES="time_sleep databricks_mws_workspaces databricks_mws_credentials databricks_mws_storage_configurations
databricks_metastore_assignment databricks_mws_permission_assignment databricks_group databricks_user
databricks_group_member databricks_access_control_rule_set databricks_entitlements databricks_cluster_policy
databricks_permissions databricks_instance_profile databricks_group_role github_actions_variable"

databricks_vpcs() { aws ec2 describe-vpcs --filters "Name=tag:Name,Values=$VPC_TAG" --query 'Vpcs[].VpcId' --output text; }
csv() { printf '%s' "$*" | tr -s '[:space:]' ',' | sed 's/,$//'; }

# NAT de las VPCs de Databricks en los estados dados: "nat-id eipalloc-id" por línea.
nats_in() {
  [ -n "$VPCS" ] || return 0
  aws ec2 describe-nat-gateways --filter "Name=vpc-id,Values=$(csv "$VPCS")" "Name=state,Values=$1" \
    --query 'NatGateways[].[NatGatewayId,NatGatewayAddresses[0].AllocationId]' --output text
}

VPCS=""
review() {
  check_aws
  check_iac
  check_github
  check_terraform
  tf_github_identity
  tf_init_infra
  if tf_plan infra -destroy -target=module.dbx_workspace; then ok "Workspace: no existe"
  else todo "Workspace: existe"; fi
  VPCS="$(databricks_vpcs)"
  if [ -n "$(nats_in pending,available)" ]; then todo "NAT Gateways de Databricks: hay vivos"; else ok "NAT Gateways de Databricks: ninguno"; fi
  if [ -n "$VPCS" ]; then todo "VPCs de Databricks: $VPCS"; else ok "VPCs de Databricks: ninguna"; fi
}

# Se detiene si el plan borra algo fuera de ALLOWED_TYPES.
guard_plan() {
  local bad
  tf infra show -json "$WORK/plan" > "$WORK/plan.json" || die "No se pudo leer el plan."
  bad="$(jq -r --arg ok "$ALLOWED_TYPES" '($ok | split("\\s+"; null)) as $allowed
    | .resource_changes[]? | select(.change.actions | index("delete"))
    | select(.type | IN($allowed[]) | not) | .address' "$WORK/plan.json")"
  if [ -n "$bad" ]; then
    printf '%s\n' "$bad" | sed 's/^/      - /' >&2
    die "El plan borraría recursos persistentes (arriba). No se aplicó nada."
  fi
  info "Se borran $(jq '[.resource_changes[]? | select(.change.actions | index("delete"))] | length' "$WORK/plan.json") recursos (solo el workspace y lo que vive dentro)"
}

# Destroy con reintentos: la credencial y el storage configuration siguen "en uso" ~2 min tras borrar el workspace.
destroy_workspace() {
  local start=$SECONDS
  while true; do
    tf_plan infra -destroy -target=module.dbx_workspace && { ok "Workspace destruido"; return; }
    guard_plan
    if live tf_lines tf infra apply -input=false -no-color -lock-timeout=2m "$WORK/plan"; then ok "Workspace destruido"; return; fi
    grep -qE 'INVALID_STATE|used by an active workspace|while it is attached to a workspace' "$LOG" \
      || { show_log; die "El destroy falló por algo distinto de INVALID_STATE (ver el error arriba)."; }
    [ $((SECONDS - start)) -lt "$DESTROY_WAIT" ] || die "El destroy sigue con INVALID_STATE tras $((DESTROY_WAIT / 60)) min."
    info "Esperado: Databricks aún suelta la credencial del workspace. Se reintenta en 30 s."
    sleep 30
  done
}

no_live_nats() { [ -z "$(nats_in pending,available,deleting)" ]; }

wait_nats() {
  local start=$SECONDS
  until no_live_nats; do [ $((SECONDS - start)) -lt 600 ] || return 1; sleep 15; done
}

delete_nats() {
  local eips nat eip
  VPCS="$(databricks_vpcs)"
  [ -n "$VPCS" ] || return 0
  # Las IP se anotan antes: después del borrado el NAT ya no las muestra.
  eips="$(nats_in pending,available,deleting,failed | awk '$2 != "None" {print $2}')"
  for nat in $(nats_in pending,available | awk '{print $1}'); do
    task "Borrando $nat" "$nat: borrado solicitado" aws ec2 delete-nat-gateway --nat-gateway-id "$nat" || die "No se pudo borrar $nat."
  done
  task "Esperando a que AWS borre los NAT (~1 min)" "NAT borrados" wait_nats || die "Los NAT no se borraron en 10 min."
  for eip in $eips; do
    if spin "Liberando $eip" aws ec2 release-address --allocation-id "$eip"; then ok "IP liberada: $eip"; else info "$eip ya estaba liberada"; fi
  done
}

delete_vpcs() {
  local attempt
  for attempt in 1 2 3 4; do
    VPCS="$(databricks_vpcs)"
    [ -n "$VPCS" ] || { ok "VPCs de Databricks borradas"; return; }
    spin "Borrando VPCs huérfanas (intento $attempt)" bash "$ROOT/setup/training/delete_orphan_vpcs.sh"
    # Los endpoints se borran en segundo plano y dejan DependencyViolation en subnets y VPC.
    if [ "$attempt" -lt 4 ] && [ -n "$(databricks_vpcs)" ]; then info "AWS suelta los endpoints: se reintenta en 45 s."; sleep 45; fi
  done
  [ -z "$(databricks_vpcs)" ] || die "No se pudo borrar $(databricks_vpcs) tras 4 intentos."
  ok "VPCs de Databricks borradas"
}

apply() {
  destroy_workspace
  delete_nats
  delete_vpcs
}

run_step
