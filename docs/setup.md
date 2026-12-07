# Setup de los 3 sistemas

Cada sistema se levanta desde cero con un comando. Los datos van en `.env` (raíz, en `.gitignore`, sin secretos), el
`Makefile` de la raíz es la fachada y `setup/` hace el proceso completo. El detalle de cada sistema está en la sección
Setup de `docs/entrenamiento.md`, `docs/inferencia.md` y `docs/monitorizacion.md`.

## Antes de empezar

**A mano, una sola vez:**

- Databricks: una cuenta donde seas *account admin*.
- AWS: IAM Identity Center con tu usuario y el permission set `SmartEstateIaC` (ver "Credenciales de AWS"). Una vez
  por cuenta de AWS.
- GitHub: el repo o tu fork, con permisos de admin.
- `cp .env.example .env` y completarlo.
- Al crear el monitoreo, confirmar el correo de SNS.

Todo lo demás lo hace `setup/`.

## Comandos

| Sistema | Crear | Revisar | Usar | Apagar |
|---|---|---|---|---|
| Entrenamiento | `make training-create` | `make training-check` | `make training-run` | `make training-destroy` |
| Inferencia | `make inference-create` | `make inference-check` | `make inference-deploy RUN_ID=…` | `make inference-destroy` |
| Monitorización | `make monitoring-create` | `make monitoring-check` | `make monitoring-test` | `make monitoring-destroy` |

Orden: crear entrenamiento → inferencia → monitoreo; apagar al revés. `destroy` borra solo lo que cobra: nunca el
lake, los datos, el metastore ni el CI/CD.

## Cómo funciona

```
.env.example → .env          solo datos, sin secretos
Makefile                     fachada: make <sistema>-<acción>
setup/
  run.sh                     orquestador: create | check | destroy | run | deploy
  common/                    ui.sh · env.sh · step.sh · aws.sh · databricks.sh · terraform.sh · github.sh
  training/                  system.sh + pasos 01…14 + destroy.sh + run.sh
  inference/                 system.sh + pasos 01…06 + destroy.sh + lib.sh (corrida a servir)
  monitoring/                system.sh + pasos 01…03 + destroy.sh + run.sh (prueba de punta a punta)
  logs/                      un registro por ejecución (en .gitignore)
```

- Cada paso: `review` (solo lee y marca ✘ lo que falta) → `apply` (hace solo eso) → `verify` (✔ si quedó bien).
  Repetir cualquier comando es seguro.
- `run.sh` valida `.env` antes de tocar nada, lista los pasos y pide confirmación. Si un paso falla, dice en cuál se
  detuvo y cómo continuar.
- Los planes de Terraform se muestran antes de aplicar. Reemplazar o destruir algo pide confirmación, y un plan que
  borre datos o el catálogo se detiene siempre.

## Pasos

**Entrenamiento** (`make training-create`; desde el paso 08 cobra)

| # | Paso | Qué hace |
|---|---|---|
| 01 | Herramientas | git, terraform, aws, databricks, gh, jq, curl, python3; instala con Homebrew lo que falte |
| 02 | Sesión de AWS | Perfil de SSO y `aws sso login`; comprueba cuenta y rol. Sin rol, genera las políticas listas para pegar |
| 03 | Sesión de GitHub | `gh auth login`; comprueba que administras el repo |
| 04 | Sesión de Databricks | Login del admin; crea el SP `smartestate-databricks` y su perfil |
| 05 | Entorno de Python | `ss/` con `requirements.txt` |
| 06 | Estado de Terraform | Bucket de estado y `backend.hcl` |
| 07 | Cupo de VPCs | Borra VPCs huérfanas si hay 5 |
| 08 | Infra de entrenamiento | `infra/` solo con los módulos del entrenamiento |
| 09 | Workspace listo | Espera a que responda |
| 10 | Unity Catalog | Estado de `infra/uc/` en S3, `sync-workspace-id.sh` y apply |
| 11 | Datos | CSV a `raw/ingest_date=…`; INEGI, benchmark y SBERT al lake |
| 12 | Usuario diario | Login de `smartestate-dev` en el workspace |
| 13 | Secretos de GitHub | `AWS_ACCOUNT_ID` y `DATABRICKS_ACCOUNT_ID` |
| 14 | Bundle | `databricks bundle validate` |

**Inferencia** (`make inference-create`; desde el paso 04 cobra)

| # | Paso | Qué hace |
|---|---|---|
| 01 | Requisitos | Sesiones, estado y lake del entrenamiento; tu IP dentro de `INFERENCE_ALLOWED_CIDRS` |
| 02 | CI/CD | `module.cicd`; reutiliza el proveedor OIDC si la cuenta ya tiene uno |
| 03 | GitHub | Secretos de `Infra` e `Inference`; environments `terraform-plan` y `production`, solo `main` |
| 04 | Infra | `module.inference_service` |
| 05 | Corrida a servir | `RUN_ID`, si no la de `production.json`, si no el champion; comprueba sus artefactos |
| 06 | Despliegue | Workflow `Inference` con esa corrida; espera que termine y consulta `/version` |

`inference-deploy RUN_ID=…` corre los pasos 05 y 06 con esa corrida (promover o rollback).

**Monitorización** (`make monitoring-create`)

| # | Paso | Qué hace |
|---|---|---|
| 01 | Requisitos | EC2 de inferencia encendida, benchmark en el lake y `ALERT_EMAIL` en `.env` |
| 02 | Infra | `module.monitoring` |
| 03 | Correo | Espera a que confirmes la suscripción de SNS (hasta 15 min) |

`monitoring-test`: tráfico sintético (5 min) y `scripts/verify_monitoring.py`.

## Credenciales de Databricks

SP (*service principal*): cuenta de Databricks para programas, no para personas. El sistema usa tres:

| SP | Lo usa | Para qué | Lo crea | Perfil local |
|---|---|---|---|---|
| `smartestate-databricks` | Terraform | Aprovisionar la infra de Databricks | Paso 04 | Sí, mismo nombre |
| `jobs` | Jobs del bundle | Correr el pipeline (`run_as`) | Terraform (`dbx_pipeline_identity`) | No |
| `cicd` | GitHub Actions | Desplegar el bundle (OIDC, sin secreto) | Terraform (`dbx_cicd_identity`) | No |

Un perfil no es un SP: es un bloque de `~/.databrickscfg` que guarda con qué credenciales conectarse.

Flujo del paso 04:

1. **Login** del ingeniero en el navegador. Debe ser *account admin*: el paso lo verifica.
2. **SP de Terraform:** crea `smartestate-databricks` con rol *account admin*, si no existe.
3. **Perfil:** genera un secreto para el SP y lo escribe en `~/.databrickscfg`. El ingeniero nunca lo ve.
4. **Terraform** (pasos 08 y 10), ya como el SP, crea el workspace, sus recursos y los SP `jobs` y `cicd`.

Caso borde: **el SP existe pero falta el perfil** (otra máquina u otro ingeniero). El paso no crea otro SP: genera un
secreto nuevo para el existente y escribe el perfil.

`jobs` y `cicd` no los crea el script: ya están en Terraform, y crearlos antes los duplicaría.

## Credenciales de AWS

SSO (*Single Sign-On*, en AWS: IAM Identity Center): el ingeniero entra por el navegador y recibe credenciales
temporales; no hay claves fijas. El permission set `SmartEstateIaC` limita a Terraform a los recursos `smartestate-*`
(mínimo privilegio) con las 3 políticas de `infra/bootstrap/`.

**Una vez por cuenta de AWS** (un admin, en la consola):

1. Activar IAM Identity Center (*Enable with AWS Organizations*) y crear el usuario. Si ya está activado, se
   reutiliza.
2. Crear en IAM las 3 políticas `iac-smartestate-{data,inference,monitoring}`. El paso 02 las deja en
   `setup/logs/aws-policies/` con tu cuenta puesta, listas para pegar; los JSON del repo conservan el marcador
   `ACCOUNT_ID`.
3. Crear el permission set `SmartEstateIaC` con esas 3 políticas (*Customer managed policies*).
4. En *AWS accounts*, asignar el usuario a la cuenta con ese permission set.

**Cada ingeniero:** `AWS_SSO_START_URL` (la URL *IPv4-only* del portal, `https://d-….awsapps.com/start`) y
`AWS_ROLE_NAME=SmartEstateIaC` en `.env`. El paso 02 crea el perfil y hace el login.

Si cambia una política del repo, hay que actualizarla en IAM (*Edit → JSON*). No separa la facturación: es la misma
cuenta; para filtrar el gasto, activar en Billing la etiqueta de `default_tags` (`infra/versions.tf`).

## Artefactos de referencia

Fuente única: el propio repo (público), para que un fork los obtenga sin pasos extra y sin depender de terceros.

| Artefacto | Tamaño | Fuente | Destino en el lake |
|---|---|---|---|
| INEGI | 100 KB | git, `ref/inegi/municipalities.csv` | `ref/inegi/` |
| Benchmark | 76 KB | git, `benchmark/benchmark.csv` | `ref/benchmark/` |
| SBERT | 969 MiB | GitHub Release inmutable `sbert-v1` | `models/sbert/paraphrase-multilingual-mpnet-base-v2.tar.gz` |

- **Release para SBERT:** git no acepta archivos de más de 100 MB; un Release admite 2 GiB, es gratis en repos
  públicos y no depende de Hugging Face. Inmutable: nadie puede cambiar ni borrar el archivo.
- **Integridad:** el paso 11 verifica el SHA-256 de SBERT
  (`2a19c30425e766e4ca8974f6626cf4b6417c5abc8fd91eed1d490994f94ef095`) tras descargarlo y falla si no coincide.
- **Paso 11:** sube solo lo que falta en el lake.

## `.env`

```
AWS_SSO_START_URL  AWS_SSO_REGION  AWS_ACCOUNT_ID  AWS_ROLE_NAME  AWS_PROFILE  AWS_REGION
DBX_ACCOUNT_ID  DBX_DAILY_USER_EMAIL     # sin prefijo DATABRICKS_: pisaría los perfiles
GITHUB_REPO
INGEST_DATE  INFERENCE_ALLOWED_CIDRS  ALERT_EMAIL
```

`.env` rechaza credenciales y variables `DATABRICKS_*`. `setup/common/terraform.sh` pasa los valores a Terraform como
`TF_VAR_*` solo dentro de su proceso. La URL del workspace no va en `.env`: se lee de `terraform output`.

## Decisiones

| Tema | Decisión |
|---|---|
| Secretos | `.env` solo tiene IDs, nombres y correos. Las sesiones viven fuera del repo (`~/.aws/`, `~/.databrickscfg`, `gh`) |
| Autenticación | Login en el navegador: AWS (SSO), Databricks (OAuth) y GitHub (`gh auth login`) |
| Repo de un fork | `github_owner`, `github_repository` y `github_subject_prefix` salen de `GITHUB_REPO` y de `gh api repos/<repo>/actions/oidc/customization/sub` |
| Estado de `infra/uc/` | En S3, clave `uc/terraform.tfstate`. El paso 10 migra una vez el estado local y deja un respaldo `terraform.tfstate.local.*` |
| URL del workspace | Por `terraform output`: `scripts/workspace_env.sh` la arma para `bundle.sh` y `t1_logs.sh` |
| SSM con SSO | `${aws:username}` no existe con un rol: `SsmMisSesiones` (en `iac-smartestate-inference.json`) usa `ssm:resourceTag/aws:ssmmessages:session-id = ${aws:userid}`, lo que recomienda AWS |
| `production.json` | Solo lo escribe el workflow `Inference`, y solo si el despliegue quedó sano. El setup elige la corrida y se la pasa |
| Imagen fuera de ECR | `inference-destroy` borra ECR; el workflow `Inference` manual reconstruye la imagen desde `main` si falta |
| Secretos de GitHub | No se pueden leer: el paso 03 de inferencia guarda una huella sin valores en `setup/logs/` y los reescribe si cambió `.env` |
| Tu IP | Debe estar en `INFERENCE_ALLOWED_CIDRS`: el paso 06 consulta `/version` desde tu máquina |
| Existencia en `destroy` | Se mira el estado de Terraform, no el código de salida del plan: con `-target`, las salidas de `infra/` lo marcan con cambios aunque no quede nada |
