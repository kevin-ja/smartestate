# Paso: Datos
#
# Sube al lake lo que falte (docs/setup.md, "Artefactos de referencia"):
#   raw/ingest_date=<INGEST_DATE>/   data.csv y data_at.csv, desde data/ (datos del challenge, no se versionan)
#   ref/inegi/, ref/benchmark/       desde el repo
#   models/sbert/                    desde el GitHub Release sbert-v1, con el SHA-256 verificado
# Un archivo que ya está en el lake no se vuelve a subir.
. "$(dirname "${BASH_SOURCE[0]}")/../common/step.sh"

SBERT_FILE="paraphrase-multilingual-mpnet-base-v2.tar.gz"
SBERT_SHA256="2a19c30425e766e4ca8974f6626cf4b6417c5abc8fd91eed1d490994f94ef095"

# "clave en el lake|archivo local" (vacío = se descarga)
FILES="raw/ingest_date=$INGEST_DATE/data.csv|data/data.csv
raw/ingest_date=$INGEST_DATE/data_at.csv|data/data_at.csv
ref/inegi/municipalities.csv|ref/inegi/municipalities.csv
ref/benchmark/benchmark.csv|benchmark/benchmark.csv
models/sbert/$SBERT_FILE|"

PENDING=()
review() {
  local entry key
  PENDING=()
  check_aws
  spin "Buscando el lake" aws s3api head-bucket --bucket "$LAKE_BUCKET" \
    || die "No existe el lake $LAKE_BUCKET: corre primero make training-create (paso 08)."
  while IFS= read -r entry; do
    key="${entry%%|*}"
    if s3_exists "$key"; then ok "$key"; else todo "$key: falta en el lake"; PENDING+=("$entry"); fi
  done <<EOF
$FILES
EOF
}

download_sbert() {
  curl -fL --retry 3 -o "$WORK/$SBERT_FILE" "$SBERT_RELEASE_URL/$SBERT_FILE"
}

apply() {
  local entry key file
  for entry in "${PENDING[@]}"; do
    key="${entry%%|*}"; file="${entry#*|}"
    if [ -z "$file" ]; then
      task "Descargando SBERT del Release sbert-v1 (~1 GB)" "SBERT descargado" download_sbert \
        || die "No se pudo descargar $SBERT_RELEASE_URL/$SBERT_FILE."
      [ "$(sha256_of "$WORK/$SBERT_FILE")" = "$SBERT_SHA256" ] || die "El SHA-256 de SBERT no coincide: no se sube."
      ok "SHA-256 de SBERT verificado"
      file="$WORK/$SBERT_FILE"
    else
      [ -f "$ROOT/$file" ] || die "Falta $file. Los datos del challenge no se versionan: pon data.csv y data_at.csv en data/ y vuelve a correr $SETUP_COMMAND"
      file="$ROOT/$file"
    fi
    task "Subiendo $key" "$key: subido" aws s3 cp --no-progress "$file" "s3://$LAKE_BUCKET/$key" \
      || die "No se pudo subir $key."
    if [ "$key" = "models/sbert/$SBERT_FILE" ]; then rm -f "$WORK/$SBERT_FILE"; fi
  done
}

run_step
