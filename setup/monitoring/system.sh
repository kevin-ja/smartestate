# Monitorización: lo lee setup/run.sh.
NAME="Monitorización"
REQUIRED=(AWS_SSO_START_URL AWS_SSO_REGION AWS_ACCOUNT_ID AWS_ROLE_NAME AWS_PROFILE AWS_REGION
          DBX_ACCOUNT_ID DBX_DAILY_USER_EMAIL GITHUB_REPO INFERENCE_ALLOWED_CIDRS ALERT_EMAIL)
STEPS="01_requirements 02_infra 03_email"
# make monitoring-test: tráfico sintético y comprobación de punta a punta.
RUN_COMMAND="make monitoring-test"
COST="💰 Cobra poco: alarmas, un chequeo de Route 53, el dashboard y una Lambda semanal (~USD 5/mes).
   Para apagarlo: make monitoring-destroy (siempre antes que la inferencia)"
DESTROY_NOTE="Se destruye el monitoreo: alarmas, latido, Lambda semanal, dashboard y el tema de SNS.
Se conservan: la inferencia, los logs de la API y los reportes semanales en runs/<run_id>/metrics/."
NEXT="Dashboard: CloudWatch → Dashboards → smartestate-monitoring.
Prueba de punta a punta (opcional, ~9 min): make monitoring-test"
