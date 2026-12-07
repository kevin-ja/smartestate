# Paso: Sesión de Databricks (SP de Terraform)
#
# Deja el perfil smartestate-databricks: el SP con el que corre Terraform (docs/setup.md, "Credenciales de Databricks").
#   1. Login del admin en el navegador (debe ser account admin).
#   2. Crea el SP smartestate-databricks con rol account admin, si no existe.
#   3. Genera un secreto y lo escribe en ~/.databrickscfg. Nadie lo ve.
# Si el SP ya existe pero falta el perfil o su secreto venció (otra máquina, otro ingeniero), no crea otro SP:
# genera un secreto nuevo para el existente. Repetirlo es seguro.
. "$(dirname "${BASH_SOURCE[0]}")/../common/step.sh"

SECRET_LIFETIME="7776000s"   # 90 días: al vencer, este paso lo renueva

review() {
  have databricks || die "Falta Databricks CLI."
  if [ "$(cfg_get "$IAC_PROFILE" account_id)" != "$DBX_ACCOUNT_ID" ]; then
    todo "Perfil '$IAC_PROFILE': no existe o es de otra cuenta"
    return
  fi
  if spin "Comprobando el SP de Terraform" iac_works; then
    ok "Perfil '$IAC_PROFILE': el SP entra a la cuenta $DBX_ACCOUNT_ID"
  else
    todo "Perfil '$IAC_PROFILE': el SP no entra (¿secreto vencido?)"
  fi
}

admin_works() { databricks account service-principals list -p "$ADMIN_PROFILE" -o json >/dev/null; }

# Login del admin: solo si su sesión no sirve ya.
admin_login() {
  if [ "$(cfg_get "$ADMIN_PROFILE" account_id)" = "$DBX_ACCOUNT_ID" ] && spin "Comprobando la sesión del admin" admin_works; then
    ok "Admin: sesión vigente (perfil $ADMIN_PROFILE)"
    return
  fi
  cfg_remove "$ADMIN_PROFILE" || die "No se pudo limpiar el perfil $ADMIN_PROFILE."
  info "Se abrirá tu navegador: entra con un usuario account admin de Databricks."
  databricks auth login --host "$ACCOUNT_HOST" --account-id "$DBX_ACCOUNT_ID" --profile "$ADMIN_PROFILE" \
    || die "No se pudo iniciar sesión en Databricks."
  spin "Comprobando que el usuario sea account admin" admin_works \
    || { show_log; die "El usuario no puede administrar service principals: debe ser account admin de la cuenta $DBX_ACCOUNT_ID."; }
  ok "Admin: account admin"
}

# Deja en SP_ID y APP_ID el SP de Terraform, creándolo si no existe.
SP_ID=""; APP_ID=""
ensure_sp() {
  spin "Buscando el SP $IAC_SP_NAME" databricks account service-principals list -p "$ADMIN_PROFILE" -o json \
    --filter "displayName eq \"$IAC_SP_NAME\"" || { show_log; die "No se pudo buscar el SP."; }
  if [ "$(jq 'length' "$LOG")" -eq 0 ]; then
    task "Creando el SP $IAC_SP_NAME" "SP creado" databricks account service-principals create -p "$ADMIN_PROFILE" -o json \
      --display-name "$IAC_SP_NAME" --active || die "No se pudo crear el SP."
    SP_ID="$(jq -r '.id' "$LOG")"; APP_ID="$(jq -r '.applicationId' "$LOG")"
  else
    SP_ID="$(jq -r '.[0].id' "$LOG")"; APP_ID="$(jq -r '.[0].applicationId' "$LOG")"
    ok "SP $IAC_SP_NAME: ya existe, se reutiliza"
  fi
  # account_admin: lo exigen los recursos databricks_mws_*; no hay permiso más fino. Repetirlo no cambia nada.
  task "Dando el rol account admin al SP" "SP: account admin" databricks account service-principals patch "$SP_ID" \
    -p "$ADMIN_PROFILE" --json '{"schemas": ["urn:ietf:params:scim:api:messages:2.0:PatchOp"],
    "Operations": [{"op": "add", "path": "roles", "value": [{"value": "account_admin"}]}]}' || die "No se pudo asignar el rol."
}

# Secreto nuevo → directo al perfil, sin pasar por la pantalla ni por el registro.
write_profile() {
  local secret
  secret="$(databricks account service-principal-secrets create "$SP_ID" -p "$ADMIN_PROFILE" -o json \
    --lifetime "$SECRET_LIFETIME" 2>"$LOG" | jq -r '.secret // empty')"
  [ -n "$secret" ] || { show_log; die "No se pudo generar el secreto del SP."; }
  cfg_remove "$IAC_PROFILE" || die "No se pudo limpiar el perfil $IAC_PROFILE."
  ( umask 077 && touch "$DBX_CFG" ) && chmod 600 "$DBX_CFG" || die "No se pudo escribir $DBX_CFG."
  printf '\n[%s]\nhost          = %s\naccount_id    = %s\nclient_id     = %s\nclient_secret = %s\n' \
    "$IAC_PROFILE" "$ACCOUNT_HOST" "$DBX_ACCOUNT_ID" "$APP_ID" "$secret" >> "$DBX_CFG" || die "No se pudo escribir $DBX_CFG."
  secret=""
  ok "Perfil '$IAC_PROFILE' escrito en $DBX_CFG (secreto de 90 días)"
}

# Un secreto recién creado tarda unos segundos en servir.
verify() {
  local i
  for i in 1 2 3 4 5 6; do
    if spin "Comprobando el SP de Terraform (intento $i)" iac_works; then ok "Perfil '$IAC_PROFILE': el SP entra"; return; fi
    sleep 5
  done
  show_log
  todo "Perfil '$IAC_PROFILE': el SP no entra"
}

apply() {
  admin_login
  ensure_sp
  write_profile
}

run_step
