# Paso: Estado de Terraform
#
# Bucket del estado (infra/state_backend/) e infra/backend.hcl. Si el bucket ya existe (otra máquina, otro ingeniero),
# no lo vuelve a crear: solo escribe backend.hcl.
. "$(dirname "${BASH_SOURCE[0]}")/../common/step.sh"

BACKEND="$ROOT/infra/backend.hcl"

backend_text() {
  printf 'bucket       = "%s"\nkey          = "infra/terraform.tfstate"\nregion       = "%s"\nencrypt      = true\nuse_lockfile = true\n' \
    "$STATE_BUCKET" "$REGION"
}

bucket_exists() { aws s3api head-bucket --bucket "$STATE_BUCKET" --expected-bucket-owner "$AWS_ACCOUNT_ID"; }

DO_BUCKET=0; DO_BACKEND=0
review() {
  DO_BUCKET=0; DO_BACKEND=0
  check_aws
  check_terraform
  if spin "Buscando el bucket $STATE_BUCKET" bucket_exists; then ok "Bucket del estado: $STATE_BUCKET"
  else todo "Bucket del estado: no existe"; DO_BUCKET=1; fi
  if [ "$(cat "$BACKEND" 2>/dev/null)" = "$(backend_text)" ]; then ok "infra/backend.hcl: apunta al bucket"
  else todo "infra/backend.hcl: falta o apunta a otro bucket"; DO_BACKEND=1; fi
}

apply() {
  if [ "$DO_BUCKET" -eq 1 ]; then
    tf_init infra/state_backend
    if tf_plan infra/state_backend; then :; else
      info "Cambios en infra/state_backend:"
      show_plan infra/state_backend
      approve_plan infra/state_backend
      tf_apply infra/state_backend
    fi
  fi
  if [ "$DO_BACKEND" -eq 1 ]; then
    if [ -f "$BACKEND" ]; then cp -p "$BACKEND" "$BACKEND.anterior.$(date +%Y%m%d%H%M%S)"; fi
    backend_text > "$BACKEND" || die "No se pudo escribir infra/backend.hcl."
    ok "infra/backend.hcl escrito"
  fi
}

run_step
