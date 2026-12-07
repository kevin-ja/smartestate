# Paso: Entorno de Python
#
# Crea ss/ con requirements.txt. Anota el hash de requirements.txt: si cambia, reinstala.
. "$(dirname "${BASH_SOURCE[0]}")/../common/step.sh"

VENV="$ROOT/ss"
MARKER="$VENV/.requirements.sha256"

review() {
  have python3 || die "Falta python3."
  if [ ! -x "$VENV/bin/python" ]; then todo "ss/: no existe"; return; fi
  if [ "$(cat "$MARKER" 2>/dev/null)" = "$(sha256_of "$ROOT/requirements.txt")" ]; then
    ok "ss/: al día con requirements.txt"
  else
    todo "ss/: no instaló la versión actual de requirements.txt"
  fi
}

apply() {
  if [ ! -x "$VENV/bin/python" ]; then
    task "Creando ss/" "ss/ creado" python3 -m venv "$VENV" || die "No se pudo crear ss/."
  fi
  task "Instalando requirements.txt (puede tardar unos minutos)" "Dependencias instaladas" \
    "$VENV/bin/python" -m pip install -q -r "$ROOT/requirements.txt" || die "pip falló (ver el error arriba)."
  sha256_of "$ROOT/requirements.txt" > "$MARKER"
}

run_step
