# Paso: Lanzar el workflow Training
#
# Lanza el workflow Training en GitHub (tests → deploy del bundle → job smartestate_train) con la fecha de raw/ de
# INGEST_DATE (.env; se puede pisar con make training-run INGEST_DATE=…). El workspace tiene que estar arriba.
. "$(dirname "${BASH_SOURCE[0]}")/../common/step.sh"

DATE="${RUN_INGEST_DATE:-$INGEST_DATE}"

review() {
  check_github
  env_date "$DATE" || die "INGEST_DATE no es una fecha real: $DATE"
  check_aws
  s3_exists "raw/ingest_date=$DATE/data.csv" || die "No hay datos en raw/ingest_date=$DATE/: corre make training-create o cambia INGEST_DATE."
  ok "Datos: raw/ingest_date=$DATE/"
  todo "Workflow Training: sin lanzar"
}

apply() {
  task "Lanzando el workflow Training (ingest_date=$DATE)" "Workflow lanzado" \
    gh workflow run training.yml -R "$REPO" --ref main -f ingest_date="$DATE" || die "GitHub no lanzó el workflow."
  info "Síguelo en: https://github.com/$REPO/actions/workflows/training.yml"
}

verify() { :; }

run_step
