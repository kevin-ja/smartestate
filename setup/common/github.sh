# GitHub: sesión, repo e identidad OIDC. Se carga con `.`; compatible con bash 3.2.

REPO="$GITHUB_REPO"
GITHUB_OWNER="${GITHUB_REPO%%/*}"
GITHUB_REPOSITORY="${GITHUB_REPO#*/}"
# Release con el modelo SBERT: siempre el del repo original, así un fork lo descarga sin hacer nada.
SBERT_RELEASE_URL="https://github.com/kevin-ja/smartestate/releases/download/sbert-v1"

unset GH_PROMPT_DISABLED GITHUB_TOKEN GH_TOKEN   # gh usa su propia sesión; Terraform recibe el token solo en su proceso
export GH_PAGER="cat"

github() { gh api --hostname github.com "$@"; }

stop_if_offline() {
  if grep -iE 'error connecting|could not resolve|no such host|timeout|timed out|HTTP 5[0-9][0-9]|rate limit' "$LOG" >/dev/null; then
    show_log
    die "GitHub no respondió. Revisa tu conexión y vuelve a intentarlo."
  fi
}

# Sesión iniciada y repo administrable por esa cuenta.
check_github() {
  local login admin
  have gh || die "Falta GitHub CLI: corre primero make training-create."
  spin "Comprobando tu sesión de GitHub" github user --jq .login || { stop_if_offline; die "No hay sesión de GitHub: corre primero make training-create."; }
  login="$(tail -n 1 "$LOG")"
  spin "Buscando $REPO en GitHub" github "repos/$REPO" --jq '.permissions.admin' \
    || { stop_if_offline; die "$REPO no existe o la cuenta $login no puede verlo. Revisa GITHUB_REPO en .env."; }
  admin="$(tail -n 1 "$LOG")"
  [ "$admin" = "true" ] || die "La cuenta $login no administra $REPO. Usa tu fork (GITHUB_REPO en .env) o cambia de cuenta: gh auth login"
  ok "GitHub: $REPO (cuenta $login)"
}

# Deja en SUBJECT_PREFIX cómo se identifica el repo ante OIDC. Con use_immutable_subject lleva los ID del dueño y del repo.
SUBJECT_PREFIX=""
read_subject_prefix() {
  spin "Leyendo la identidad OIDC del repo" github "repos/$REPO/actions/oidc/customization/sub" --jq '.sub_claim_prefix // ""' \
    || { stop_if_offline; show_log; die "GitHub no dijo cómo se identifica el repo (ver el error arriba)."; }
  SUBJECT_PREFIX="$(tail -n 1 "$LOG")"
  if [ -z "$SUBJECT_PREFIX" ]; then SUBJECT_PREFIX="repo:$REPO"; fi
}
