# Paso: CI/CD
#
# module.cicd: proveedor OIDC de GitHub, roles smartestate-github-deploy y smartestate-github-terraform y buckets de
# planes y de Ansible. No cobra. AWS admite un solo proveedor OIDC por cuenta: si ya existe fuera de este estado (otro
# proyecto), se reutiliza.
. "$(dirname "${BASH_SOURCE[0]}")/../common/step.sh"

OIDC_ARN="arn:aws:iam::$AWS_ACCOUNT_ID:oidc-provider/token.actions.githubusercontent.com"

# Crear el proveedor solo si este estado ya lo tiene o si la cuenta no tiene ninguno.
oidc_flag() {
  if tf infra state list module.cicd.aws_iam_openid_connect_provider.github 2>/dev/null | grep -q .; then
    echo true
  elif aws iam list-open-id-connect-providers --query 'OpenIDConnectProviderList[].Arn' --output text 2>/dev/null \
       | tr '\t' '\n' | grep -qxF "$OIDC_ARN"; then
    echo false
  else
    echo true
  fi
}

review() {
  check_aws
  check_github
  check_terraform
  tf_github_identity
  ok "Identidad OIDC del repo: $SUBJECT_PREFIX"
  tf_init_infra
  TF_VAR_create_github_oidc_provider="$(oidc_flag)"
  export TF_VAR_create_github_oidc_provider
  if [ "$TF_VAR_create_github_oidc_provider" = "false" ]; then ok "Proveedor OIDC de GitHub: ya existe en la cuenta, se reutiliza"; fi
  if tf_plan infra -target=module.cicd; then ok "infra/ (CI/CD): al día"
  else todo "infra/ (CI/CD): hay cambios por aplicar"; fi
}

apply() {
  info "Cambios en infra/ (CI/CD):"
  show_plan infra
  approve_plan infra
  tf_apply infra
}

run_step
