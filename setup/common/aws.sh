# AWS: perfil, sesión y nombres que llevan la cuenta. Se carga con `.`; compatible con bash 3.2.

REGION="${AWS_REGION:-us-east-1}"
STATE_BUCKET="smartestate-tfstate-$AWS_ACCOUNT_ID"
LAKE_BUCKET="smartestate-lake-$AWS_ACCOUNT_ID"

# El perfil manda: las llaves u otro perfil activos en la terminal podrían apuntar a otra cuenta.
use_profile() {
  unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AWS_DEFAULT_PROFILE
  export AWS_PROFILE AWS_REGION="$REGION" AWS_PAGER=""
}

profile_exists() { env -u AWS_PROFILE aws configure list-profiles 2>/dev/null | grep -xF -- "$AWS_PROFILE" >/dev/null; }

whoami_aws() { aws sts get-caller-identity --query Account --output text; }

# Para los pasos que vienen después del 02: se detiene si la sesión no es de la cuenta de .env.
# Si la sesión venció, abre el navegador para renovarla (salvo con check).
check_aws() {
  local account
  have aws || die "Falta AWS CLI: corre primero make training-create."
  profile_exists || die "No existe el perfil de AWS '$AWS_PROFILE': corre primero make training-create."
  if ! spin "Comprobando la sesión de AWS" whoami_aws; then
    if [ "$SETUP_MODE" = "check" ]; then die "Sesión de AWS vencida o sin iniciar. Iníciala con: aws sso login --profile $AWS_PROFILE"; fi
    info "La sesión de AWS venció: se abre el navegador para iniciarla."
    aws sso login --profile "$AWS_PROFILE" || die "No se pudo iniciar sesión (ver el error arriba)."
    spin "Comprobando la sesión de AWS" whoami_aws || { show_log; die "AWS no respondió."; }
  fi
  account="$(tail -n 1 "$LOG")"
  [ "$account" = "$AWS_ACCOUNT_ID" ] \
    || die "El perfil '$AWS_PROFILE' es de la cuenta $account y .env dice AWS_ACCOUNT_ID=$AWS_ACCOUNT_ID. No se cambió nada."
  ok "AWS: cuenta $AWS_ACCOUNT_ID (perfil $AWS_PROFILE)"
}

# s3_exists <clave> -> 0 si el objeto existe en el lake
s3_exists() { aws s3api head-object --bucket "$LAKE_BUCKET" --key "$1" >/dev/null 2>&1; }
