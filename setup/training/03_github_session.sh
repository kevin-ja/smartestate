# Paso: Sesión de GitHub
#
# Inicia sesión en GitHub (navegador) si hace falta y comprueba que la cuenta administra el repo de .env.
. "$(dirname "${BASH_SOURCE[0]}")/../common/step.sh"

DO_LOGIN=0
review() {
  DO_LOGIN=0
  have gh || die "Falta GitHub CLI."
  if spin "Comprobando tu sesión de GitHub" gh auth status --hostname github.com; then
    check_github
  else
    todo "Sesión de GitHub: sin iniciar"; DO_LOGIN=1
  fi
}

apply() {
  info "Se abrirá tu navegador: inicia sesión en GitHub con la cuenta dueña de $REPO."
  gh auth login --hostname github.com --git-protocol https --web || die "No se pudo iniciar sesión en GitHub."
}

run_step
