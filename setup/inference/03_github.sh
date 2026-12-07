# Paso: GitHub
#
# Secretos de los workflows Infra e Inference y environments terraform-plan y production (este pide tu aprobación
# antes de cada apply), ambos solo desde main. GitHub no deja leer un secreto: se guarda una huella de lo escrito
# (setup/logs/, sin valores) y se reescriben si falta alguno o si cambió .env.
. "$(dirname "${BASH_SOURCE[0]}")/../common/step.sh"

SECRETS="AWS_ACCOUNT_ID|$AWS_ACCOUNT_ID
DATABRICKS_ACCOUNT_ID|$DBX_ACCOUNT_ID
DAILY_USER_EMAIL|$DBX_DAILY_USER_EMAIL
INFERENCE_ALLOWED_CIDRS|$TF_VAR_inference_allowed_cidrs"
ENVIRONMENTS="terraform-plan production"
MARKER="$ROOT/setup/logs/inference-github-secrets.sha256"
FINGERPRINT="$(printf '%s\n%s' "$REPO" "$SECRETS" | { shasum -a 256 2>/dev/null || sha256sum; } | awk '{print $1}')"
API="repos/$REPO/environments"

WRITE_SECRETS=0; MISSING_ENVS=""
review() {
  local entry name env
  WRITE_SECRETS=0; MISSING_ENVS=""
  check_github
  spin "Leyendo los secretos de $REPO" gh secret list -R "$REPO" --json name --jq '.[].name' \
    || { stop_if_offline; show_log; die "No se pudieron leer los secretos."; }
  cp "$LOG" "$WORK/names"
  while IFS= read -r entry; do
    name="${entry%%|*}"
    if grep -qxF "$name" "$WORK/names"; then ok "$name"; else todo "$name: falta"; WRITE_SECRETS=1; fi
  done <<EOF2
$SECRETS
EOF2
  if [ "$WRITE_SECRETS" -eq 0 ] && [ "$(cat "$MARKER" 2>/dev/null)" != "$FINGERPRINT" ]; then
    todo "Secretos: no se sabe si coinciden con .env (se reescriben)"; WRITE_SECRETS=1
  fi
  for env in $ENVIRONMENTS; do
    if env_ready "$env"; then ok "Environment $env: solo desde main"
    else todo "Environment $env: falta o está incompleto"; MISSING_ENVS="$MISSING_ENVS $env"; fi
  done
}

# Existe, admite solo ramas elegidas, tiene main y, si es production, pide aprobación.
env_ready() {
  local info
  info="$(github "$API/$1" 2>/dev/null)" || return 1
  [ "$(printf '%s' "$info" | jq -r '.deployment_branch_policy.custom_branch_policies // false')" = "true" ] || return 1
  github "$API/$1/deployment-branch-policies" --jq '.branch_policies[].name' 2>/dev/null | grep -qxF main || return 1
  if [ "$1" = "production" ]; then
    [ "$(printf '%s' "$info" | jq '[.protection_rules[]? | select(.type == "required_reviewers")] | length')" -gt 0 ] || return 1
  fi
}

create_env() {
  local branches='"deployment_branch_policy":{"protected_branches":false,"custom_branch_policies":true}' body reviewer
  body="{$branches}"
  if [ "$1" = "production" ]; then
    reviewer="$(github user --jq .id)" || return 1
    body="{\"reviewers\":[{\"type\":\"User\",\"id\":$reviewer}],$branches}"
  fi
  printf '%s' "$body" | github -X PUT "$API/$1" --input - >/dev/null || return 1
  github "$API/$1/deployment-branch-policies" --jq '.branch_policies[].name' | grep -qxF main && return 0
  github -X POST "$API/$1/deployment-branch-policies" -f name=main >/dev/null
}

apply() {
  local entry env
  if [ "$WRITE_SECRETS" -eq 1 ]; then
    while IFS= read -r entry; do
      # Por stdin: como argumento quedaría a la vista en la lista de procesos.
      printf '%s' "${entry#*|}" | gh secret set "${entry%%|*}" -R "$REPO" >/dev/null 2>"$LOG" \
        || { show_log; die "GitHub no aceptó ${entry%%|*}."; }
      ok "${entry%%|*}: guardado"
    done <<EOF2
$SECRETS
EOF2
    mkdir -p "$(dirname "$MARKER")" && printf '%s\n' "$FINGERPRINT" > "$MARKER"
  fi
  for env in $MISSING_ENVS; do
    task "Configurando el environment $env" "Environment $env: listo" create_env "$env" || die "No se pudo configurar $env."
  done
}

run_step
