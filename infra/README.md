# infra/ — SmartEstate

Toda la infraestructura del proyecto, en Terraform: el lake en S3, el workspace **clásico** de Databricks
que entrena, la API de inferencia en EC2, su monitoreo y los CI/CD de entrenamiento e inferencia.

**AWS** `<aws-account-id>` · `us-east-1` · **Databricks** workspace `smartestate` + metastore `smartestate-us-east-1`

Entrenamiento: `docs/entrenamiento.md`. Inferencia: `docs/inferencia.md`. Monitorización: `docs/monitorizacion.md`.

---

## Cómo se conecta todo

```
                         DATABRICKS                                              AWS
 ┌───────────────────────────────────────────────────────────────┐   ┌──────────────────────────┐
 │  Kevin ───▶ grupo engineers ──┐                               │   │ S3 smartestate-lake-*    │
 │  SP cicd ─▶ (miembro) ────────┤                               │   │   raw/ ref/ models/      │
 │                               ├─ grants ─▶ catálogo smartestate   │   feature_store_offline/ │
 │  SP jobs ─▶ grupo pipeline ───┘     schema feature_store_offline   │   runs/  ml/ (sin uso)   │
 │                                                  │            │   └────────────▲─────────────┘
 │                              External Locations (1 por capa)  │                │
 │                                                  ▼            │   ┌────────────┴─────────────┐
 │                              Storage Credential smartestate-lake ─▶ rol smartestate-data-    │
 │                                                               │   │ pipeline                 │
 │  Clusters ── solo vía policies dev / jobs ────────────────────────▶ EC2 (rol cross-account)  │
 │              jobs lleva el instance profile ─────────────────────▶ DynamoDB spots_fs_online_*│
 └───────────────────────────────────────────────────────────────┘   └──────────────────────────┘

 EC2 smartestate-inference (API) ──lee──▶ runs/ en S3 + DynamoDB      Monitoreo ──▶ EC2, logs, SNS
 SP smartestate-databricks ──▶ Terraform: crea todo esto. No ejecuta nada.
```

**En una frase:** el entrenamiento corre en Databricks y escribe en S3 y DynamoDB; la API en EC2 lee de ahí;
el monitoreo vigila la API; los grants a grupos deciden quién lee o escribe.

## Las piezas

| Pieza | Qué es | Módulo |
|---|---|---|
| Lake | Un bucket, una carpeta por capa: `raw`, `ref`, `models`, `feature_store_offline`, `runs` y `ml` (se crea, nadie la usa) | `lake` |
| Rol del pipeline | Lee `raw`/`ref`/`models`, escribe `feature_store_offline`/`runs`. Sin acceso a `ml/` | `data_pipeline_role` |
| Bucket raíz + rol cross-account | AWS que Databricks necesita para existir y lanzar EC2 (no es el lake) | `dbx_root_bucket`, `dbx_crossaccount_role` |
| Instance profile de DynamoDB | Lo usan los job clusters para publicar `spots_fs_online_<run_id>`. Sin acceso al lake | `dynamodb_publish_profile` |
| Workspace | Donde se trabaja. Red administrada por Databricks | `dbx_workspace` |
| Metastore | Registro central de Unity Catalog de la región | `dbx_metastore` |
| Storage Credential | El rol del pipeline, registrado en Unity Catalog | `dbx_storage_credential` |
| External Locations | Una por capa. `raw`, `ref` y `models` solo lectura | `uc/` |
| Catálogo `smartestate` | Un schema: `feature_store_offline` | `uc/` |
| Cluster policies | `dev`: 1 nodo `m5d.large` spot, se apaga a los 20 min, 1 por usuario · `jobs`: 1 nodo `r5d.xlarge` on-demand, con el instance profile de DynamoDB. Runtime fijo `18.x-scala2.13` | `dbx_compute_policies` |
| CI/CD del entrenamiento | SP `smartestate-cicd` con OIDC de GitHub (solo `main`) y las variables de Actions del workflow Training | `dbx_cicd_identity`, `github_training_variables` |
| Servicio de inferencia | EC2 `t3.small` + EIP, VPC con subnet pública (sin NAT ni ALB), gateway endpoints de S3 y DynamoDB, ECR, logs y rol. No se apaga con el workspace | `inference_service` |
| Monitoreo | SNS, alarmas, latido de Route 53, Lambda semanal y dashboard | `monitoring` |
| CI/CD de la inferencia | OIDC de GitHub, roles `github-deploy` y `github-terraform`, buckets de planes y Ansible. Se aplica a mano | `cicd` |
| Bucket del estado de Terraform | Primer paso desde cero. Stack aparte, con estado local propio | `state_backend/` |

## Identidades: una por trabajo

| Identidad | Trabajo | Admin |
|---|---|---|
| SP `smartestate-databricks` | **Crear** infra (Terraform) | Sí |
| Usuario diario (`TF_VAR_daily_user_email`) → grupo `smartestate-engineers` | **Desarrollar** | No |
| SP `smartestate-cicd` → grupo `smartestate-engineers` | **Desplegar** el bundle desde `main` (OIDC, sin secreto) | No |
| SP `smartestate-jobs` → grupo `smartestate-pipeline` | **Ejecutar** los jobs (`run_as`). Sin secreto | No |

Los permisos van a **grupos**, nunca a personas o SPs.

| | engineers | pipeline |
|---|---|---|
| `raw/`, `ref/`, `models/` | leer archivos | leer archivos |
| `runs/` | leer y escribir archivos | leer y escribir archivos |
| schema `feature_store_offline` | leer, escribir, crear tablas | lo mismo + `MANAGE` |
| Cluster policy | `dev` y `jobs` | `jobs` |
| Usar `smartestate-jobs` como `run_as` | sí | — |

En AWS, GitHub Actions entra por OIDC con dos roles: `smartestate-github-deploy` (solo desde `main`: ECR,
`runs/`, `production.json`, SSM) y `smartestate-github-terraform` (solo desde los environments
`terraform-plan` y `production`).

---

## Estados y ciclos de vida

El estado de `infra/` vive en S3 (`smartestate-tfstate-<account_id>`, con lockfile), para que lo use
también GitHub Actions. `uc/` tiene estado local propio y lee el de `infra/` desde S3.

El workspace se **destruye al cerrar cada sesión**: su red trae un NAT Gateway (~$32/mes).

```
 infra/  (estado en S3)                                infra/uc/  (estado local, NUNCA se destruye)
 ├─ PERSISTE                                            ├─ External Locations
 │   lake, rol del pipeline, bucket raíz,               ├─ catálogo + schema (y sus tablas)
 │   rol cross-account, metastore, Storage Credential,  └─ grants
 │   SP jobs + grupo pipeline, SP cicd, instance profile
 │   de DynamoDB, CI/CD de la inferencia
 ├─ SE DESTRUYE Y RECREA cada sesión          lee URL, bucket, credencial
 │   workspace, grupo engineers + usuario,    y grupos del estado de infra/ ─────────▶
 │   cluster policies, asignaciones al workspace, permiso run_as
 └─ SE PRENDE Y APAGA aparte (-target)
     inference_service, monitoring
```

## Cada sesión

Todo pasa por el `Makefile` de la raíz (`docs/setup.md`). Los valores de cuenta salen de `.env` (plantilla en
`.env.example`, sin secretos) y llegan a Terraform como `TF_VAR_*` solo dentro de `setup/`.

```bash
# Prender: entrenamiento, después inferencia y monitoreo
make training-create      # infra/ (entrenamiento) + uc/ + datos; reaplica grants y sincroniza el workspace de uc/
make inference-create && make monitoring-create

# Apagar: al revés. Nunca borra el lake, los datos ni el metastore
make monitoring-destroy && make inference-destroy && make training-destroy
```

**Primera vez:** `cp .env.example .env`, completarlo y `make training-create`. Las políticas de `bootstrap/` las
genera el paso 02 listas para pegar en IAM; el SP de Terraform lo crea el paso 04.

## Ver permisos

```bash
# desde infra/. Las variables van DELANTE del comando, nunca con export (ver "Cuidado")
DATABRICKS_HOST=$(terraform output -raw databricks_workspace_url) \
DATABRICKS_CLIENT_ID=<id> DATABRICKS_CLIENT_SECRET=<secret> \
  databricks grants get-effective schema smartestate.feature_store_offline --principal smartestate-engineers
```
`<id>`/`<secret>`: los del perfil `smartestate-databricks` en `~/.databrickscfg`.

---

## Decisiones

| Decisión | Por qué |
|---|---|
| Un bucket, un prefijo por capa | La frontera entre pipelines la pone IAM, no el bucket |
| Bucket: sin acceso público, sin ACLs, SSE-S3 | Inventario de clientes. KMS solo con requisito de cumplimiento |
| Versionado; versiones viejas caducan a 30 d, salvo en `raw/`, donde no caducan | Cada corrida reescribe con `overwrite`; un CSV reemplazado en `raw/` sigue recuperable |
| `raw/` a Glacier IR a los 90 d | Se escribe una vez y se lee poco |
| Trust del rol = Unity Catalog + auto-asunción | La genera el provider con el ExternalId de la credencial |
| Storage Credential a nivel cuenta | Cuelga del metastore: sobrevive al destroy y el rol no cambia |
| Una External Location por capa | El rol solo lista sus prefijos; cada capa con su control |
| Nadie tiene `allow_cluster_create` | Solo se crean clusters vía policy: tamaño y apagado garantizados |
| Workspace clásico, VPC administrada | Cómputo en esta cuenta. No se migra a VPC propia sin recrearlo |
| Estado de `infra/` en S3 | Lo comparten la laptop y GitHub Actions. `uc/` sigue local |
| Una política IAM por stack (`data`, `inference`, `monitoring`) | Una sola pasaba el límite de 6.144 caracteres |

## Cuidado

- **Nunca `export DATABRICKS_*`** en la terminal de Terraform: pisa el perfil, Terraform le habla al
  workspace en vez de a la cuenta y planea **recrear el workspace**. Un plan que dice que el workspace
  *"has been deleted"* es eso, no un borrado real.
- **URLs de External Location sin `/` final**: la API la quita y el provider falla.
- **`terraform destroy` sin `-target`** borra también el lake y todo lo persistente. No usarlo.

## Estructura

```
infra/
├── main.tf · variables.tf · outputs.tf · versions.tf   (valores: ../.env vía setup/ · backend: backend.hcl)
├── bootstrap/          políticas IAM de quien corre Terraform (el SP de Databricks lo crea setup/, paso 04)
├── modules/            un módulo por pieza (ver "Las piezas")
├── state_backend/      bucket del estado, estado local propio
└── uc/                 Unity Catalog, estado propio
```

**Agregar un módulo:** `modules/<nombre>/` + bloque en `main.tf`. Si crea un tipo de recurso AWS
nuevo, ampliar la política de `bootstrap/` que corresponda y actualizarla en la consola.
