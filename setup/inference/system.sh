# Inferencia: lo lee setup/run.sh.
NAME="Inferencia"
REQUIRED=(AWS_SSO_START_URL AWS_SSO_REGION AWS_ACCOUNT_ID AWS_ROLE_NAME AWS_PROFILE AWS_REGION
          DBX_ACCOUNT_ID DBX_DAILY_USER_EMAIL GITHUB_REPO INFERENCE_ALLOWED_CIDRS)
STEPS="01_requirements 02_cicd 03_github 04_infra 05_production_run 06_deploy"
# make inference-deploy RUN_ID=…: elegir la corrida y desplegarla.
DEPLOY_STEPS="05_production_run 06_deploy"
COST="💰 Desde el paso 04 cobra: la EC2 de la API (t3.small, su disco y su IP fija; ~USD 0,03/h).
   Para apagarla al terminar: make inference-destroy"
DESTROY_NOTE="Se destruye lo que cobra: la EC2, su IP, su red, el repositorio ECR (con sus imágenes) y los logs.
Se conservan: el CI/CD (roles y buckets), el lake, las tablas de DynamoDB y runs/production.json."
NEXT="La API responde en http://<IP>:8000 (terraform -chdir=infra output inference_public_ip).
Otra corrida a producción: make inference-deploy RUN_ID=<run_id>"
