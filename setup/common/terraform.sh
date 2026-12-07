# Terraform: variables, init, plan y apply. Se carga con `.`; compatible con bash 3.2.

TERRAFORM_MIN="1.10"   # infra/state_backend/ lo exige

# Los datos de .env llegan a Terraform como TF_VAR_*, solo dentro de este proceso.
export TF_VAR_account_id="$AWS_ACCOUNT_ID" TF_VAR_region="$REGION" TF_VAR_profile="$AWS_PROFILE" \
  TF_VAR_aws_profile="$AWS_PROFILE" TF_VAR_databricks_account_id="$DBX_ACCOUNT_ID" \
  TF_VAR_databricks_profile="$IAC_PROFILE" TF_VAR_databricks_iac_sp_name="$IAC_SP_NAME" \
  TF_VAR_daily_user_email="$DBX_DAILY_USER_EMAIL" TF_VAR_github_owner="$GITHUB_OWNER" \
  TF_VAR_github_repository="$GITHUB_REPOSITORY"
if [ -n "$ALERT_EMAIL" ]; then export TF_VAR_alert_email="$ALERT_EMAIL"; fi
if [ -n "$INFERENCE_ALLOWED_CIDRS" ]; then
  TF_VAR_inference_allowed_cidrs="[\"$(printf '%s' "$INFERENCE_ALLOWED_CIDRS" | sed 's/,/","/g')\"]"
  export TF_VAR_inference_allowed_cidrs
fi
# Variables de la terminal que cambiarían lo que hace Terraform.
unset TF_WORKSPACE TF_DATA_DIR TF_CLI_ARGS TF_CLI_ARGS_init TF_CLI_ARGS_plan TF_CLI_ARGS_apply TF_CLI_ARGS_output
export TF_IN_AUTOMATION=1

# Módulos de infra/ que son del entrenamiento. La inferencia y el monitoreo tienen su propio setup.
TRAINING_TARGETS="module.lake module.data_pipeline_role module.dbx_root_bucket module.dbx_crossaccount_role
module.dynamodb_publish_profile module.dbx_workspace module.dbx_metastore module.dbx_storage_credential
module.dbx_identities module.dbx_pipeline_identity module.dbx_cicd_identity module.github_training_variables
module.dbx_compute_policies"

# Recursos que guardan datos o el catálogo: un plan que los borre o reemplace se detiene siempre.
PROTECTED_TYPES="aws_s3_bucket aws_dynamodb_table databricks_metastore databricks_catalog databricks_schema
databricks_external_location databricks_storage_credential"

# tf <carpeta> <args…>. El provider github de infra/ escribe variables de Actions: recibe el token de gh solo aquí.
tf() {
  local dir="$1"
  shift
  GITHUB_TOKEN="$(gh auth token 2>/dev/null)" terraform -chdir="$ROOT/$dir" "$@"
}

check_terraform() {
  local version
  have terraform || die "Falta Terraform: corre primero make training-create."
  version="$(terraform version | awk 'NR == 1 {sub(/^v/, "", $2); print $2}')"
  version_ge "$version" "$TERRAFORM_MIN" || die "Terraform es $version y se necesita >= $TERRAFORM_MIN."
}

# version_ge A B -> 0 si A >= B
version_ge() {
  awk -v a="$1" -v b="$2" 'BEGIN {
    n = split(a, x, "."); m = split(b, y, "."); max = (n > m) ? n : m
    for (i = 1; i <= max; i++) {
      if (x[i] + 0 > y[i] + 0) exit 0
      if (x[i] + 0 < y[i] + 0) exit 1
    }
    exit 0 }'
}

# La identidad OIDC del repo (para el SP del CI/CD) sale de GitHub, no de un valor fijo: así sirve en un fork.
tf_github_identity() {
  read_subject_prefix
  export TF_VAR_github_subject_prefix="$SUBJECT_PREFIX"
}

# tf_init <carpeta> [opciones de init]
tf_init() {
  local dir="$1"
  shift
  spin "Preparando Terraform en $dir" tf "$dir" init -input=false "$@" \
    || { show_log; die "No se pudo preparar Terraform en $dir (ver el error arriba)."; }
}

tf_init_infra() {
  [ -f "$ROOT/infra/backend.hcl" ] || die "Falta infra/backend.hcl: corre primero make training-create (paso 06)."
  tf_init infra -backend-config=backend.hcl
}

# tf_plan <carpeta> [opciones] -> 0 sin cambios, 2 con cambios (quedan en $WORK/plan). Si falla, se detiene.
# Con check no bloquea el estado: solo lee.
tf_plan() {
  local dir="$1" rc lock="true"
  shift
  if [ "$SETUP_MODE" = "check" ]; then lock="false"; fi
  spin "Calculando los cambios de $dir" tf "$dir" plan -input=false -lock="$lock" -lock-timeout=2m \
    -detailed-exitcode -out="$WORK/plan" "$@"
  rc=$?
  case "$rc" in
    0|2) return "$rc" ;;
    *) show_log; die "No se pudieron calcular los cambios de $dir (ver el error arriba)." ;;
  esac
}

# Muestra el plan: solo la lista si todo es nuevo, o completo si toca algo que ya existe. Queda en $WORK/plan.txt.
show_plan() {
  tf "$1" show -no-color "$WORK/plan" > "$WORK/plan.txt" || die "No se pudo leer el plan de $1."
  if [ -n "$SETUP_LOG" ]; then redact < "$WORK/plan.txt" | sed 's/^/    | /' >> "$SETUP_LOG"; fi
  if grep -E '^  # .* (will be updated|must be replaced|will be destroyed|is tainted)' "$WORK/plan.txt" >/dev/null; then
    cat "$WORK/plan.txt"
  else
    grep -E '^  # ' "$WORK/plan.txt"
    grep -E '^Plan:' "$WORK/plan.txt" | sed 's/^/  /'
  fi
}

# Crear o actualizar sigue (lo cubre la confirmación inicial); reemplazar o destruir pregunta; tocar datos se detiene.
approve_plan() {
  local destroys='(must be replaced|will be destroyed|is tainted)' types
  types="$(printf '%s' "$PROTECTED_TYPES" | tr -s '[:space:]' '|')"
  if grep -E "^  # (module\.[^ ]+\.)?($types)\.[^ ]+ $destroys" "$WORK/plan.txt" >&2; then
    die "El plan de $1 borraría datos o el catálogo (arriba). No se aplicó nada: revisa el cambio antes de continuar."
  fi
  grep -E "^  # .* $destroys" "$WORK/plan.txt" >/dev/null || return 0
  echo
  warn "ATENCIÓN: el plan de $1 DESTRUYE o REEMPLAZA recursos que ya existen:"
  grep -E "^  # .* $destroys" "$WORK/plan.txt"
  echo
  confirm "¿Aplicarlo?" || die "No se aplicó $1."
}

# Deja pasar solo qué recurso empieza y cuál termina.
tf_lines() {
  awk '
    /: (Creating|Modifying|Destroying)\.\.\./          { sub(/ \[id=.*/, ""); print "  → " $0; fflush(); next }
    / (complete after|completed after) /               { sub(/ \[id=.*/, ""); print "  ✔ " $0; fflush(); next }
    /^(Apply|Destroy) complete!/                       { print "  ✔ " $0; fflush() }'
}

# Aplica exactamente el plan mostrado.
tf_apply() {
  live tf_lines tf "$1" apply -input=false -no-color -lock-timeout=2m "$WORK/plan" \
    || { show_log; die "Terraform falló en $1 (ver el error arriba)."; }
}

# tf_output <carpeta> <nombre> -> deja el valor en OUT. Sin infraestructura, `output` puede devolver un aviso.
OUT=""
tf_output() {
  spin "Leyendo $2" tf "$1" output -raw "$2" || return 1
  OUT="$(tail -n 1 "$LOG")"
  case "$OUT" in ''|*Warning*|*'No outputs'*) return 1 ;; esac
}

# Argumentos -target de una lista.
targets() { local t; for t in $1; do printf -- '-target=%s\n' "$t"; done; }
