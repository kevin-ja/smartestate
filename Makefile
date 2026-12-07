# Setup y operación de los sistemas de SmartEstate (docs/setup.md). Se corre desde la raíz del repo.
# Los datos salen de .env (plantilla: .env.example). La lógica vive en setup/.
#
# Desde cero: make training-create → make training-run → make inference-create → make monitoring-create
# Apagar:     make monitoring-destroy → make inference-destroy → make training-destroy

SHELL := /bin/bash
.DEFAULT_GOAL := help

.PHONY: help training-create training-check training-destroy training-run inference-create inference-check \
	inference-destroy inference-deploy monitoring-create monitoring-check monitoring-destroy monitoring-test test test-docker

help: ## Muestra esta ayuda
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | sed -E 's/:.*## /\t/' | column -t -s "$$(printf '\t')"

# --- Setup por sistema (docs/setup.md): la lógica vive en setup/; los datos, en .env (plantilla: .env.example) ---
training-create: ## Entrenamiento: crea lo que falte, de cero a workspace listo. Desde el paso 08 cobra
	@bash setup/run.sh create training

training-check: ## Entrenamiento: qué está listo y qué falta. Solo lee
	@bash setup/run.sh check training

training-destroy: ## Entrenamiento: destruye lo que cobra (workspace, NAT, VPCs). Nunca datos
	@bash setup/run.sh destroy training

training-run: ## Entrenamiento: lanza el workflow Training. INGEST_DATE=AAAA-MM-DD opcional
	@RUN_INGEST_DATE="$(INGEST_DATE)" bash setup/run.sh run training

inference-create: ## Inferencia: CI/CD, GitHub, EC2 y despliegue de la corrida en producción. Desde el paso 04 cobra
	@bash setup/run.sh create inference

inference-check: ## Inferencia: qué está listo y qué falta. Solo lee
	@bash setup/run.sh check inference

inference-destroy: ## Inferencia: destruye lo que cobra (EC2, IP, red, ECR y logs). Nunca el CI/CD ni datos
	@bash setup/run.sh destroy inference

inference-deploy: ## Inferencia: pasa una corrida a producción. RUN_ID=<run_id>
	@DEPLOY_RUN_ID="$(RUN_ID)" bash setup/run.sh deploy inference

monitoring-create: ## Monitorización: alarmas, latido, Lambda semanal y dashboard; espera que confirmes el correo
	@bash setup/run.sh create monitoring

monitoring-check: ## Monitorización: qué está listo y qué falta. Solo lee
	@bash setup/run.sh check monitoring

monitoring-destroy: ## Monitorización: la destruye. Siempre antes de inference-destroy
	@bash setup/run.sh destroy monitoring

monitoring-test: ## Monitorización: tráfico sintético y comprobación de punta a punta (~9 min)
	@bash setup/run.sh run monitoring

test: ## Corre los tests de la inferencia
	./ss/bin/python -m pytest tests/test_inference.py tests/test_inference_integration.py -q -p no:cacheprovider

test-docker: ## Corre todos los tests en Docker, con Spark
	docker build -q -f tests/Dockerfile -t smartestate-tests .
	docker run --rm smartestate-tests
