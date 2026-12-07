# Paso: Secretos de GitHub
#
# Secretos que lee el workflow Training: AWS_ACCOUNT_ID y DATABRICKS_ACCOUNT_ID. Las variables (URL del workspace e IDs
# de los SP) las escribe Terraform en el paso 08. GitHub no deja leer el valor de un secreto: se revisa que exista, y
# un secreto que falta se escribe con el valor de .env.
. "$(dirname "${BASH_SOURCE[0]}")/../common/step.sh"

SECRETS="AWS_ACCOUNT_ID|$AWS_ACCOUNT_ID
DATABRICKS_ACCOUNT_ID|$DBX_ACCOUNT_ID"

PENDING=()
review() {
  local entry name
  PENDING=()
  check_github
  spin "Leyendo los secretos de $REPO" gh secret list -R "$REPO" --json name --jq '.[].name' \
    || { stop_if_offline; show_log; die "No se pudieron leer los secretos."; }
  cp "$LOG" "$WORK/names"
  while IFS= read -r entry; do
    name="${entry%%|*}"
    if grep -qxF "$name" "$WORK/names"; then ok "$name"; else todo "$name: falta"; PENDING+=("$entry"); fi
  done <<EOF
$SECRETS
EOF
}

apply() {
  local entry
  for entry in "${PENDING[@]}"; do
    # Por stdin: como argumento quedaría a la vista en la lista de procesos.
    printf '%s' "${entry#*|}" | gh secret set "${entry%%|*}" -R "$REPO" >/dev/null 2>"$LOG" \
      || { show_log; die "GitHub no aceptó ${entry%%|*}."; }
    ok "${entry%%|*}: guardado"
  done
}

run_step
