# Se carga con `.` desde scripts/bundle.sh y scripts/t1_logs.sh. Exporta, solo para ese proceso, el host del workspace
# y las rutas del lake. La URL cambia en cada workspace nuevo: se lee de `terraform output`, nunca de .env.
# De .env solo se leen AWS_ACCOUNT_ID y AWS_PROFILE (sin ejecutar el archivo).

env_value() { sed -nE "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*['\"]?([^'\"#[:space:]]*).*/\1/p" "$repo/.env" | tail -n 1; }

[[ -f "$repo/.env" ]] || { echo "Falta .env (plantilla: .env.example)." >&2; exit 1; }
account_id="$(env_value AWS_ACCOUNT_ID)"
[[ "$account_id" =~ ^[0-9]{12}$ ]] || { echo "Falta AWS_ACCOUNT_ID en .env." >&2; exit 1; }
AWS_PROFILE="$(env_value AWS_PROFILE)"
export AWS_PROFILE="${AWS_PROFILE:-smartestate}"

tf_out() { terraform -chdir="$repo/infra" output -raw "$1" 2>/dev/null; }
host="$(tf_out databricks_workspace_url)" || true
[[ "$host" == https://* ]] || { echo "No hay workspace en el estado de Terraform: corre make training-create." >&2; exit 1; }

# Perfil explícito del usuario diario: sin él, el CLI usa el default_profile de ~/.databrickscfg (el SP de IaC).
export DATABRICKS_CONFIG_PROFILE=smartestate-dev
export DATABRICKS_HOST="$host"
lake="s3://smartestate-lake-$account_id"
