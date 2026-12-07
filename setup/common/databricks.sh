# Databricks: perfiles de ~/.databrickscfg. Se carga con `.`; compatible con bash 3.2.
#
#   smartestate-account     admin humano (login en el navegador); solo para crear el SP de Terraform
#   smartestate-databricks  SP de Terraform (client_id + secreto); lo escribe el paso 04
#   smartestate-dev         usuario diario, dentro del workspace; lo escribe el paso 12

ADMIN_PROFILE="smartestate-account"
IAC_PROFILE="smartestate-databricks"
IAC_SP_NAME="smartestate-databricks"   # Terraform lo busca por este nombre (module.dbx_pipeline_identity)
DEV_PROFILE="smartestate-dev"
ACCOUNT_HOST="https://accounts.cloud.databricks.com"
DBX_CFG="${DATABRICKS_CONFIG_FILE:-$HOME/.databrickscfg}"

# Nada de DATABRICKS_* en la terminal: pisaría el perfil elegido.
for _var in $(env | sed -nE 's/^(DATABRICKS_[A-Z_]*)=.*/\1/p'); do unset "$_var"; done
unset _var

# cfg_get <perfil> <clave>
cfg_get() {
  [ -f "$DBX_CFG" ] || return 0
  awk -v s="[$1]" -v key="$2" '
    { line = $0; gsub(/^[ \t]+|[ \t\r]+$/, "", line) }
    line ~ /^\[/ { inside = (line == s); next }
    inside && (i = index(line, "=")) {
      k = substr(line, 1, i - 1); v = substr(line, i + 1)
      gsub(/[ \t]+$/, "", k); gsub(/^[ \t]+/, "", v)
      if (k == key) { print v; exit }
    }' "$DBX_CFG"
}

cfg_has() { [ -f "$DBX_CFG" ] && grep -qxF "[$1]" "$DBX_CFG"; }

# cfg_remove <perfil>: borra la sección, con copia de seguridad del archivo.
cfg_remove() {
  local tmp
  cfg_has "$1" || return 0
  cp -p "$DBX_CFG" "$DBX_CFG.anterior.$(date +%Y%m%d%H%M%S)" || return 1
  tmp="$(mktemp)" || return 1
  awk -v s="[$1]" '{ line = $0; gsub(/^[ \t]+|[ \t\r]+$/, "", line) }
    line ~ /^\[/ { skip = (line == s) } !skip' "$DBX_CFG" > "$tmp" && cat "$tmp" > "$DBX_CFG"
  rm -f "$tmp"
}

iac_works() { databricks account workspaces list -p "$IAC_PROFILE" -o json >/dev/null; }

# Para los pasos que usan Terraform con Databricks: el perfil del SP existe, es de la cuenta de .env y entra.
check_iac() {
  have databricks || die "Falta Databricks CLI: corre primero make training-create."
  [ "$(cfg_get "$IAC_PROFILE" account_id)" = "$DBX_ACCOUNT_ID" ] \
    || die "El perfil '$IAC_PROFILE' no existe o es de otra cuenta: corre primero make training-create."
  spin "Comprobando el SP de Terraform" iac_works \
    || { show_log; die "El SP de Terraform no entra (¿secreto vencido?): corre make training-create, el paso 04 lo renueva."; }
  ok "Databricks: SP $IAC_SP_NAME (perfil $IAC_PROFILE)"
}
