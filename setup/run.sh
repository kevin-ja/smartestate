#!/usr/bin/env bash
# Crea, revisa, destruye u opera un sistema de SmartEstate. Lo llama el Makefile:
#
#   bash setup/run.sh create  training|inference|monitoring   crea lo que falte, en orden
#   bash setup/run.sh check   training|inference|monitoring   solo lee: qué está listo y qué falta
#   bash setup/run.sh destroy training|inference|monitoring   destruye lo que cobra; nunca datos
#   bash setup/run.sh run     training|monitoring             lanza el workflow Training / prueba el monitoreo
#   bash setup/run.sh deploy  inference                       pasa una corrida a producción (DEPLOY_RUN_ID)
#
# Los datos salen de .env (ver .env.example). Ninguno es una credencial.
# Compatible con bash 3.2, el que trae macOS (por eso sin `set -u`).
set -o pipefail

export ROOT SETUP_MODE SETUP_LOG
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)" || exit 1
SETUP_MODE="$1"; SETUP_LOG=""
SYSTEM="$2"
. "$ROOT/setup/common/ui.sh"
. "$ROOT/setup/common/env.sh"

usage() { awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; }

step_title() { sed -n 's/^# Paso: //p' "$1" | head -n 1; }

# --- inicio ---------------------------------------------------------------------
case "$SETUP_MODE" in create|check|destroy|run|deploy) ;; *) usage; exit 2 ;; esac
case "$SYSTEM" in training|inference|monitoring) ;; *) usage; exit 2 ;; esac
[ $# -eq 2 ] || { usage; exit 2; }

# Define NAME, REQUIRED, STEPS, COST, DESTROY_NOTE y NEXT (y DEPLOY_STEPS si el sistema despliega).
. "$ROOT/setup/$SYSTEM/system.sh" || exit 1
COMMAND="make $SYSTEM-$SETUP_MODE"
if [ "$SETUP_MODE" = "deploy" ]; then COMMAND="$COMMAND RUN_ID=$DEPLOY_RUN_ID"; else unset DEPLOY_RUN_ID; fi
# El sistema puede nombrar distinto su "run" (p. ej. make monitoring-test).
if [ "$SETUP_MODE" = "run" ] && [ -n "$RUN_COMMAND" ]; then COMMAND="$RUN_COMMAND"; fi

if [ "$(id -u)" -eq 0 ]; then die "Córrelo sin sudo: tus sesiones de AWS, Databricks y GitHub están en tu usuario."; fi
if [ "$SETUP_MODE" != "check" ] && [ ! -t 0 ]; then die "Córrelo en una terminal interactiva: puede necesitar preguntarte algo."; fi

# --- .env: lo primero, antes de tocar nada ---------------------------------------
if [ ! -f "$ROOT/.env" ]; then
  err "No existe .env"
  echo "  Créalo, complétalo y vuelve a correr $COMMAND:" >&2
  echo "    cp .env.example .env" >&2
  exit 1
fi
if ! env_load "$ROOT/.env" "${REQUIRED[@]}"; then
  err ".env incompleto o con errores (${#ENV_PROBLEMS[@]}):"
  for problem in "${ENV_PROBLEMS[@]}"; do echo "      $problem" >&2; done
  echo "  Corrígelo y vuelve a correr: $COMMAND" >&2
  exit 1
fi

STEPS_FOUND=()
case "$SETUP_MODE" in
  destroy|run) STEPS="$SETUP_MODE" ;;
  deploy)
    [ -n "$DEPLOY_STEPS" ] || die "$NAME no tiene deploy."
    case "$DEPLOY_RUN_ID" in ''|*[!0-9]*) die "Uso: make $SYSTEM-deploy RUN_ID=<run_id> (un número)." ;; esac
    STEPS="$DEPLOY_STEPS" ;;
esac
for step in $STEPS; do
  [ -f "$ROOT/setup/$SYSTEM/$step.sh" ] || die "Falta setup/$SYSTEM/$step.sh."
  STEPS_FOUND+=("$ROOT/setup/$SYSTEM/$step.sh")
done
[ ${#STEPS_FOUND[@]} -gt 0 ] || die "$NAME todavía no tiene pasos en setup/$SYSTEM/."

mkdir -p "$ROOT/setup/logs" || die "No se pudo crear setup/logs."
SETUP_LOG="$ROOT/setup/logs/$SYSTEM-$SETUP_MODE-$(date +%Y%m%d-%H%M%S).log"
( umask 077 && : > "$SETUP_LOG" ) || die "No se pudo crear el registro."

# --- informe --------------------------------------------------------------------
title "$NAME · AWS $AWS_ACCOUNT_ID · Databricks $DBX_ACCOUNT_ID · repo $GITHUB_REPO"
case "$SETUP_MODE" in
  create)
    echo "  Se harán estos pasos, en orden. Lo que ya esté listo no se repite:"
    i=0
    for file in "${STEPS_FOUND[@]}"; do i=$((i + 1)); printf '    %2d. %s\n' "$i" "$(step_title "$file")"; done
    echo
    printf '%s\n' "$COST" | sed 's/^/  /'
    echo
    confirm "¿Empezar?" || { echo "No se cambió nada."; exit 1; }
    ;;
  destroy)
    printf '%s\n' "$DESTROY_NOTE" | sed 's/^/  /'
    echo
    confirm "¿Destruir?" || { echo "No se cambió nada."; exit 1; }
    ;;
  deploy)
    echo "  Se despliega la corrida $DEPLOY_RUN_ID: reemplaza el contenedor que está en producción."
    echo
    confirm "¿Desplegar?" || { echo "No se cambió nada."; exit 1; }
    ;;
esac

# --- pasos ----------------------------------------------------------------------
trap 'exit 130' INT TERM
total=${#STEPS_FOUND[@]}; i=0; pending=0
for file in "${STEPS_FOUND[@]}"; do
  i=$((i + 1))
  title "$(printf '[%2d/%d] %s' "$i" "$total" "$(step_title "$file")")"
  # Cada paso corre aparte: lo que cambie en su entorno no afecta a los demás.
  SETUP_COMMAND="$COMMAND" bash "$file"
  rc=$?
  if [ "$rc" -eq 130 ]; then echo; echo "Cancelado. Para continuar: $COMMAND"; exit 130; fi
  if [ "$rc" -eq 0 ]; then continue; fi
  if [ "$SETUP_MODE" = "check" ]; then pending=$((pending + 1)); continue; fi
  echo >&2
  err "Se detuvo en el paso $i de $total. Lo anterior quedó hecho."
  echo "    Detalle:        ${SETUP_LOG#"$ROOT"/}" >&2
  echo "    Para continuar: $COMMAND" >&2
  exit 1
done

if [ "$SETUP_MODE" = "check" ]; then
  if [ "$pending" -eq 0 ]; then title "$NAME: todo listo."; exit 0; fi
  title "$NAME: $pending de $total pasos con algo pendiente. Para completarlo: make $SYSTEM-create"
  exit 1
fi
title "$NAME: listo."
if [ "$SETUP_MODE" = "create" ]; then printf '%s\n' "$NEXT" | sed 's/^/  /'; fi
exit 0
