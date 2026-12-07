# Corrida a servir. Se carga con `.` desde los pasos 05 y 06; compatible con bash 3.2.
#
# Orden: RUN_ID de make inference-deploy → la de runs/production.json → el champion (runs/champion.json).
# runs/production.json solo lo escribe el workflow Inference cuando el despliegue quedó sano.

RUNS="s3://$LAKE_BUCKET/runs"
TARGET_RUN=""; TARGET_FROM=""

runs_file_run_id() { aws s3 cp "$RUNS/$1" - 2>/dev/null | jq -r '.run_id // empty' 2>/dev/null; }

choose_run() {
  if [ -n "$DEPLOY_RUN_ID" ]; then
    TARGET_RUN="$DEPLOY_RUN_ID"; TARGET_FROM="RUN_ID"
  else
    TARGET_RUN="$(runs_file_run_id production.json)"; TARGET_FROM="runs/production.json"
    if [ -z "$TARGET_RUN" ]; then TARGET_RUN="$(runs_file_run_id champion.json)"; TARGET_FROM="champion (runs/champion.json)"; fi
  fi
  [ -n "$TARGET_RUN" ] || die "No hay corrida que servir (ni runs/production.json ni runs/champion.json): corre make training-run."
  case "$TARGET_RUN" in *[!0-9]*) die "run_id inválido: $TARGET_RUN (debe ser un número)." ;; esac
}

# Lo que la API carga al arrancar: GeoIndex y parámetros (S3) y la tabla de features (DynamoDB).
run_artifacts_ok() {
  local key
  for key in geo_index.joblib reranker_params.json; do
    s3_exists "runs/$1/$key" || { err "Falta runs/$1/$key"; return 1; }
  done
  aws dynamodb get-item --table-name "spots_fs_online_$1" \
    --key '{"_feature_store_internal__primary_keys":{"S":"[0]"}}' --projection-expression sector_id >/dev/null 2>&1 \
    || { err "Falta la tabla spots_fs_online_$1 en DynamoDB"; return 1; }
}
