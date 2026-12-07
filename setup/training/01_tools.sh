# Paso: Herramientas
#
# Revisa las herramientas; instala con Homebrew solo lo que falte, y antes pregunta. Fuera de macOS solo revisa.
. "$(dirname "${BASH_SOURCE[0]}")/../common/step.sh"

TOOLS="git terraform aws databricks gh jq curl python3"

# Fórmula de Homebrew de cada herramienta.
formula() {
  case "$1" in
    terraform)  echo "hashicorp/tap/terraform" ;;
    aws)        echo "awscli" ;;
    databricks) echo "databricks/tap/databricks" ;;
    python3)    echo "python@3.12" ;;
    *)          echo "$1" ;;
  esac
}

MISSING=()
review() {
  local tool
  MISSING=()
  for tool in $TOOLS; do
    if have "$tool"; then ok "$tool"; else todo "$tool: falta"; MISSING+=("$tool"); fi
  done
  if have terraform; then check_terraform && ok "Terraform >= $TERRAFORM_MIN"; fi
}

apply() {
  local tool
  [ "$(uname -s)" = "Darwin" ] || die "Solo se instalan solas en macOS: instala a mano lo que falta y vuelve a correr $SETUP_COMMAND"
  have brew || die "Falta Homebrew (https://brew.sh): instálalo y vuelve a correr $SETUP_COMMAND"
  echo "  Se instalará con Homebrew: ${MISSING[*]}"
  confirm "¿Instalar?" || die "No se instaló nada."
  for tool in "${MISSING[@]}"; do
    live cat brew install "$(formula "$tool")" || die "No se pudo instalar $tool (ver el error arriba)."
    hash -r
  done
}

run_step
