# Entrenamiento: lo lee setup/run.sh.
NAME="Entrenamiento"
REQUIRED=(AWS_SSO_START_URL AWS_SSO_REGION AWS_ACCOUNT_ID AWS_ROLE_NAME AWS_PROFILE AWS_REGION
          DBX_ACCOUNT_ID DBX_DAILY_USER_EMAIL GITHUB_REPO INGEST_DATE)
STEPS="01_tools 02_aws_session 03_github_session 04_databricks_session 05_python 06_state_bucket 07_vpc_quota
       08_infra 09_workspace_ready 10_unity_catalog 11_data 12_daily_user 13_github_secrets 14_bundle"
COST="💰 Desde el paso 08 cobra: el workspace de Databricks y su NAT (~USD 0,05/h en AWS, más el cómputo).
   Para apagarlo al terminar: make training-destroy"
DESTROY_NOTE="Se destruye lo que cobra: el workspace de Databricks, su NAT, su IP y sus VPCs huérfanas.
Se conservan: el lake (datos y modelos), los roles, el bucket raíz, el metastore e infra/uc/."
NEXT="Sigue: make training-run (lanza el workflow Training; INGEST_DATE=… opcional)."
