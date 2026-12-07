# Paso: Sesión de AWS (SSO)
#
# Crea el perfil de SSO con los datos de .env si no existe e inicia sesión en el navegador. No modifica un perfil que
# ya existe, salvo su región. Si la sesión no da el rol esperado, deja las políticas listas para pegar en
# setup/logs/aws-policies/ y explica la configuración de una sola vez (docs/setup.md, "Credenciales de AWS").
. "$(dirname "${BASH_SOURCE[0]}")/../common/step.sh"

CONFIG="${AWS_CONFIG_FILE:-$HOME/.aws/config}"
POLICIES_DIR="$ROOT/setup/logs/aws-policies"

# --- lectura de ~/.aws --------------------------------------------------------
profile_get() { aws configure get "$1" --profile "$AWS_PROFILE" 2>/dev/null; }

section_exists() {
  [ -f "$CONFIG" ] && awk -v s="[$1]" '
    { gsub(/^[ \t]+/, ""); gsub(/[ \t\r]+$/, "") }
    $0 == s { found = 1 }
    END { exit !found }' "$CONFIG"
}

# section_get <sección> <clave>: `aws configure get` no lee las secciones [sso-session …].
section_get() {
  [ -f "$CONFIG" ] || return 0
  awk -v s="[$1]" -v key="$2" '
    { gsub(/^[ \t]+/, ""); gsub(/[ \t\r]+$/, "") }
    /^\[/ { inside = ($0 == s); next }
    inside && (i = index($0, "=")) {
      k = substr($0, 1, i - 1); v = substr($0, i + 1)
      gsub(/[ \t]+$/, "", k); gsub(/^[ \t]+/, "", v)
      if (k == key) { print v; exit }
    }' "$CONFIG"
}

clean_url() { printf '%s' "$1" | sed -e 's/[#/]*$//'; }

# same <clave de .env> <valor del perfil>: si el perfil tiene otro valor, se detiene sin cambiar nada.
same() {
  [ "${!1}" = "$2" ] \
    || die "El perfil '$AWS_PROFILE' ya existe con otro valor ($1: $2; en .env: ${!1}). No se cambió nada: corrige .env o usa otro AWS_PROFILE."
}

# El perfil existente debe ser de SSO, estar completo y coincidir con .env.
check_existing_profile() {
  local session url region account role
  if [ -n "$(profile_get aws_access_key_id)" ]; then
    die "El perfil '$AWS_PROFILE' usa llaves fijas (IAM user). Este proyecto usa SSO: elige otro AWS_PROFILE en .env."
  fi
  session="$(profile_get sso_session)"
  if [ -n "$session" ]; then
    url="$(section_get "sso-session $session" sso_start_url)"
    region="$(section_get "sso-session $session" sso_region)"
  else   # formato anterior, sin sección sso-session
    url="$(profile_get sso_start_url)"
    region="$(profile_get sso_region)"
  fi
  url="$(clean_url "$url")"
  account="$(profile_get sso_account_id)"
  role="$(profile_get sso_role_name)"
  if [ -z "$url" ] || [ -z "$region" ] || [ -z "$account" ] || [ -z "$role" ]; then
    die "El perfil '$AWS_PROFILE' existe, pero no es de SSO o está incompleto. No se cambió nada: usa otro AWS_PROFILE en .env."
  fi
  same AWS_SSO_START_URL "$url"
  same AWS_SSO_REGION    "$region"
  same AWS_ACCOUNT_ID    "$account"
  same AWS_ROLE_NAME     "$role"
}

# 0: sesión válida. 2: sesión válida, pero sin el rol asignado (ForbiddenException). 1: vencida o sin iniciar.
session_state() {
  local error
  error="$(aws sts get-caller-identity --profile "$AWS_PROFILE" 2>&1 >/dev/null)" && return 0
  printf '%s' "$error" | grep -iE 'ForbiddenException|No access|UnauthorizedException' >/dev/null && return 2
  return 1
}

# Las 3 políticas de infra/bootstrap/ con la cuenta puesta, listas para pegar en IAM.
render_policies() {
  local file
  mkdir -p "$POLICIES_DIR" || return 1
  for file in "$ROOT"/infra/bootstrap/iac-smartestate-*.json; do
    sed "s/ACCOUNT_ID/$AWS_ACCOUNT_ID/g" "$file" > "$POLICIES_DIR/$(basename "$file")" || return 1
  done
}

# Qué hacer, una vez por cuenta, si el rol no existe o no está asignado.
explain_manual_setup() {
  render_policies || die "No se pudieron generar las políticas en ${POLICIES_DIR#"$ROOT"/}."
  echo >&2
  err "La cuenta $AWS_ACCOUNT_ID todavía no da el rol $AWS_ROLE_NAME a tu usuario de SSO."
  cat >&2 <<EOF
    Una sola vez por cuenta de AWS, un admin en la consola (docs/setup.md, "Credenciales de AWS"):
      1. Activar IAM Identity Center.
      2. IAM → Policies → Create policy, una por archivo (JSON ya con tu cuenta):
           ${POLICIES_DIR#"$ROOT"/}/iac-smartestate-data.json
           ${POLICIES_DIR#"$ROOT"/}/iac-smartestate-inference.json
           ${POLICIES_DIR#"$ROOT"/}/iac-smartestate-monitoring.json
      3. IAM Identity Center → Permission sets → crear '$AWS_ROLE_NAME' con esas 3 políticas
         (Customer managed policies, mismos nombres).
      4. IAM Identity Center → AWS accounts → $AWS_ACCOUNT_ID → asignar tu usuario con '$AWS_ROLE_NAME'.
    Después vuelve a correr: $SETUP_COMMAND
EOF
  exit 1
}

# Comprueba a qué cuenta se entró y con qué rol.
verify_identity() {
  local account arn
  if ! spin "Preguntando a AWS quién eres" aws sts get-caller-identity --profile "$AWS_PROFILE" --query '[Account,Arn]' --output text; then
    if grep -iE 'ForbiddenException|No access|UnauthorizedException' "$LOG" >/dev/null; then explain_manual_setup; fi
    show_log; die "AWS no respondió."
  fi
  account="$(tail -n 1 "$LOG" | awk '{print $1}')"
  arn="$(tail -n 1 "$LOG" | awk '{print $2}')"
  [ "$account" = "$AWS_ACCOUNT_ID" ] || die "Se entró a la cuenta $account y .env dice AWS_ACCOUNT_ID=$AWS_ACCOUNT_ID. No se cambió nada."
  case "$arn" in
    *":assumed-role/AWSReservedSSO_${AWS_ROLE_NAME}_"*) ok "Identidad: SSO, rol $AWS_ROLE_NAME" ;;
    *) die "La identidad no es el rol de SSO $AWS_ROLE_NAME: $arn" ;;
  esac
  ok "Cuenta de AWS: $account"
}

DO_PROFILE=0; DO_REGION=0; DO_LOGIN=0
review() {
  DO_PROFILE=0; DO_REGION=0; DO_LOGIN=0
  # Con AWS_PROFILE apuntando a un perfil que aún no existe, el propio `aws configure` falla.
  local wanted="$AWS_PROFILE"
  have aws || die "Falta AWS CLI."
  if spin "Buscando el perfil '$wanted'" profile_exists; then
    check_existing_profile
    ok "Perfil '$AWS_PROFILE': existe y coincide con .env"
    if [ "$(profile_get region)" = "$REGION" ]; then ok "Región: $REGION"; else todo "Región del perfil: no es $REGION"; DO_REGION=1; fi
    local state=0
    spin "Comprobando la sesión de AWS" session_state || state=$?
    case "$state" in
      0) verify_identity ;;
      2) explain_manual_setup ;;
      *) todo "Sesión de AWS: vencida o sin iniciar"; DO_LOGIN=1 ;;
    esac
  else
    todo "Perfil '$wanted': no existe"
    DO_PROFILE=1; DO_LOGIN=1
    # La sección sso-session puede existir aunque el perfil no: se reutiliza solo si coincide.
    if section_exists "sso-session $wanted"; then
      if [ "$(clean_url "$(section_get "sso-session $wanted" sso_start_url)")" != "$AWS_SSO_START_URL" ] ||
         [ "$(section_get "sso-session $wanted" sso_region)" != "$AWS_SSO_REGION" ]; then
        die "Ya existe [sso-session $wanted] con otros valores en $CONFIG. No se cambió nada: usa otro AWS_PROFILE en .env."
      fi
    fi
  fi
}

# --- acciones -----------------------------------------------------------------
backup_config() {
  local copy
  if [ ! -f "$CONFIG" ]; then return 0; fi
  copy="$CONFIG.anterior.$(date +%Y%m%d%H%M%S)"
  cp -p "$CONFIG" "$copy" || return 1
  echo "$copy"
}

write_sso_session() {
  mkdir -p "$(dirname "$CONFIG")" || return 1
  printf '\n[sso-session %s]\nsso_start_url = %s\nsso_region = %s\nsso_registration_scopes = sso:account:access\n' \
    "$AWS_PROFILE" "$AWS_SSO_START_URL" "$AWS_SSO_REGION" >> "$CONFIG" || return 1
  chmod 600 "$CONFIG"
}

# put <clave> <valor> "descripción"
put() { task "Guardando $3" "$3: $2" env -u AWS_PROFILE aws configure set "$1" "$2" --profile "$AWS_PROFILE"; }

create_profile() {
  if section_exists "sso-session $AWS_PROFILE"; then
    ok "Portal SSO: ya estaba guardado"
  else
    task "Guardando el portal SSO" "Portal SSO: $AWS_SSO_START_URL ($AWS_SSO_REGION)" write_sso_session || return 1
  fi
  put sso_session    "$AWS_PROFILE"    "Sesión SSO" || return 1
  put sso_account_id "$AWS_ACCOUNT_ID" "Cuenta"     || return 1
  put sso_role_name  "$AWS_ROLE_NAME"  "Rol"        || return 1
  put region         "$REGION"         "Región"     || return 1
  put output         json              "Formato de salida"
}

apply() {
  if [ "$((DO_PROFILE + DO_REGION))" -gt 0 ]; then
    spin "Copiando $CONFIG" backup_config || { show_log; die "No se pudo copiar $CONFIG: no se cambió nada."; }
    if [ -s "$LOG" ]; then ok "Copia de seguridad: $(cat "$LOG")"; fi
  fi
  if [ "$DO_PROFILE" -eq 1 ]; then create_profile || die "No se pudo crear el perfil en $CONFIG."; fi
  if [ "$DO_REGION" -eq 1 ]; then put region "$REGION" "Región" || die "No se pudo cambiar la región."; fi
  if [ "$DO_LOGIN" -eq 1 ]; then
    info "Se abrirá tu navegador: inicia sesión en AWS y autoriza el acceso."
    info "Esta terminal espera hasta que termines (Ctrl+C cancela)."
    echo
    aws sso login --profile "$AWS_PROFILE" || die "No se pudo iniciar sesión (ver el error arriba)."
    echo
    ok "Sesión iniciada"
  fi
}

run_step
