# ─────────────────────────────────────────────────────────────────────────────
# SmartEstate · toda la infraestructura (resumen en infra/README.md)
#
# Alcance: el lake en S3, el workspace de Databricks que entrena, la inferencia en EC2, su monitoreo
# y los CI/CD de entrenamiento e inferencia.
# Unity Catalog (External Locations, catálogo, grants) vive en infra/uc/, con estado propio.
# ─────────────────────────────────────────────────────────────────────────────

module "lake" {
  source = "./modules/lake"

  bucket_name = "${var.project}-lake-${var.account_id}"
  layers      = ["raw", "ref", "ml", "models", "feature_store_offline", "runs"]
  tags        = var.tags
}

locals {
  # Lo usan el rol y la Storage Credential que lo registra en Unity Catalog.
  pipeline_role_name = "${var.project}-data-pipeline"
}

module "data_pipeline_role" {
  source = "./modules/data_pipeline_role"

  role_name              = local.pipeline_role_name
  account_id             = var.account_id
  bucket_name            = module.lake.bucket_name
  bucket_arn             = module.lake.bucket_arn
  read_prefixes          = ["raw", "ref", "models"]
  read_write_prefixes    = ["feature_store_offline", "runs"]
  trusted_principal_arns = var.trusted_principal_arns
  tags                   = var.tags

  # Quien asume el rol es Unity Catalog (ver module.dbx_storage_credential).
  assume_role_policy_json = module.dbx_storage_credential.assume_role_policy_json
}

# ─────────────────────────────────────────────────────────────────────────────
# Databricks · workspace CLÁSICO en us-east-1 (cómputo en esta cuenta AWS)
#
# Orden: infra AWS para Databricks (bucket raíz + rol cross-account)
#        → workspace (nivel cuenta) → metastore → Storage Credential → identidades → cluster policies.
# El workspace se destruye cada sesión (destroy -target=module.dbx_workspace): lo que debe persistir
# no depende de él. Ver README.md, "Dos estados, dos ciclos de vida".
# ─────────────────────────────────────────────────────────────────────────────

locals {
  dbx_tags = merge(var.tags, { Stage = "databricks-workspace" })
}

module "dbx_root_bucket" {
  source    = "./modules/dbx_root_bucket"
  providers = { databricks = databricks.account }

  bucket_name           = "${var.project}-dbx-root-${var.account_id}"
  databricks_account_id = var.databricks_account_id
  tags                  = local.dbx_tags
}

module "dbx_crossaccount_role" {
  source    = "./modules/dbx_crossaccount_role"
  providers = { databricks = databricks.account }

  role_name             = "${var.project}-databricks-crossaccount"
  databricks_account_id = var.databricks_account_id
  pass_role_arns        = [module.dynamodb_publish_profile.role_arn]
  tags                  = local.dbx_tags
}

# Instance profile de los clusters que materializan el feature store online (T3). Solo AWS: el registro
# en Databricks y su habilitación en la policy de jobs van con el workspace arriba.
module "dynamodb_publish_profile" {
  source = "./modules/dynamodb_publish_profile"

  name       = "${var.project}-dynamodb-publish"
  account_id = var.account_id
  region     = var.region
  tags       = var.tags
}

module "dbx_workspace" {
  source    = "./modules/dbx_workspace"
  providers = { databricks = databricks.account }

  name                  = var.project
  region                = var.region
  databricks_account_id = var.databricks_account_id
  crossaccount_role_arn = module.dbx_crossaccount_role.role_arn
  root_bucket_name      = module.dbx_root_bucket.bucket_name

  # La bucket policy debe existir antes de que Databricks valide el bucket.
  depends_on = [module.dbx_root_bucket]
}

module "dbx_metastore" {
  source    = "./modules/dbx_metastore"
  providers = { databricks = databricks.account }

  name         = "${var.project}-${var.region}"
  region       = var.region
  workspace_id = module.dbx_workspace.workspace_id
}

# Conexión del lake, parte de nivel CUENTA: registra el rol del pipeline en Unity Catalog.
# Lo que vive dentro del workspace (External Locations, catálogo, grants) está en infra/uc/,
# con su propio estado, para que el destroy del workspace no lo arrastre.
module "dbx_storage_credential" {
  source    = "./modules/dbx_storage_credential"
  providers = { databricks = databricks.account }

  name           = "${var.project}-lake"
  metastore_id   = module.dbx_metastore.metastore_id
  aws_account_id = var.account_id
  role_name      = local.pipeline_role_name
}

module "dbx_identities" {
  source = "./modules/dbx_identities"
  providers = {
    databricks           = databricks.account
    databricks.workspace = databricks.workspace
  }

  project          = var.project
  workspace_id     = module.dbx_workspace.workspace_id
  daily_user_email = var.daily_user_email

  # La asignación al workspace necesita el metastore ya asignado (identity federation).
  depends_on = [module.dbx_metastore]
}

# Identidad que EJECUTA el pipeline (run_as de los jobs). Sin depends_on a nivel módulo: así solo
# su asignación al workspace entra en el destroy de cada sesión; SP y grupo persisten.
module "dbx_pipeline_identity" {
  source = "./modules/dbx_pipeline_identity"
  providers = {
    databricks           = databricks.account
    databricks.workspace = databricks.workspace
  }

  project                    = var.project
  databricks_account_id      = var.databricks_account_id
  workspace_id               = module.dbx_metastore.assigned_workspace_id
  iac_service_principal_name = var.databricks_iac_sp_name
  run_as_user_groups         = [module.dbx_identities.engineers_acl_principal_id]
}

# Identidad del CI/CD del entrenamiento: despliega el bundle desde main (docs/entrenamiento.md §5.4).
# Sin depends_on a nivel módulo: SP y federation policy persisten; solo la membresía se recrea.
module "dbx_cicd_identity" {
  source    = "./modules/dbx_cicd_identity"
  providers = { databricks = databricks.account }

  project               = var.project
  databricks_account_id = var.databricks_account_id
  github_subject_prefix = var.github_subject_prefix
  engineers_group_id    = module.dbx_identities.engineers_group_id
}

# Variables de Actions del workflow Training: IDs de los SP y URL del workspace, en cada apply.
module "github_training_variables" {
  source = "./modules/github_training_variables"

  repository     = var.github_repository
  workspace_url  = module.dbx_workspace.workspace_url
  cicd_client_id = module.dbx_cicd_identity.application_id
  jobs_sp_id     = module.dbx_pipeline_identity.application_id
}

# Cómputo: los clusters se crean solo a través de estas policies. Van después de las identidades:
# los grupos tienen que estar asignados al workspace para recibir CAN_USE.
module "dbx_compute_policies" {
  source    = "./modules/dbx_compute_policies"
  providers = { databricks = databricks.workspace }

  project         = var.project
  engineers_group = module.dbx_identities.engineers_group_name
  pipeline_group  = module.dbx_pipeline_identity.group_name

  dynamodb_instance_profile_arn = module.dynamodb_publish_profile.instance_profile_arn

  depends_on = [module.dbx_identities, module.dbx_pipeline_identity]
}

# ─────────────────────────────────────────────────────────────────────────────
# Inferencia · API en una instancia EC2 (docs/inferencia.md)
#
# No depende del workspace: sigue encendida, y cobrando, aunque el workspace se destruya.
# Se levanta y se apaga con -target=module.inference_service.
# ─────────────────────────────────────────────────────────────────────────────

# Regiones desde las que Route 53 llama a /health (latido del monitoreo). Sus IP entran al security group.
locals {
  health_check_regions = ["us-east-1", "us-west-1", "eu-west-1"]
}

# "global": los checkers también llaman desde 15.177.0.0/18, que AWS publica sin región. Sin él, el latido no llega.
data "aws_ip_ranges" "health_checks" {
  regions  = concat(local.health_check_regions, ["global"])
  services = ["route53_healthchecks"]
}

module "inference_service" {
  source = "./modules/inference_service"

  name               = "${var.project}-inference"
  account_id         = var.account_id
  region             = var.region
  lake_bucket_arn    = module.lake.bucket_arn
  allowed_cidrs      = var.inference_allowed_cidrs
  health_check_cidrs = data.aws_ip_ranges.health_checks.cidr_blocks
  tags               = merge(var.tags, { Stage = "inference" })

  ansible_bucket_arn = "arn:aws:s3:::${var.project}-ansible-${var.account_id}"
}

# ─────────────────────────────────────────────────────────────────────────────
# Monitoreo de la inferencia (docs/monitorizacion.md). Depende de la EC2: se levanta después y se apaga antes que ella.
#   make monitoring-create · make monitoring-destroy
# ─────────────────────────────────────────────────────────────────────────────

module "monitoring" {
  source = "./modules/monitoring"

  name                 = "${var.project}-monitoring"
  region               = var.region
  alert_email          = var.alert_email
  instance_id          = module.inference_service.instance_id
  public_ip            = module.inference_service.public_ip
  health_check_regions = local.health_check_regions
  log_group_name       = module.inference_service.log_group_name
  log_group_arn        = module.inference_service.log_group_arn
  lake_bucket_name     = module.lake.bucket_name
  lake_bucket_arn      = module.lake.bucket_arn
  repo_root            = abspath("${path.root}/..")
  tags                 = merge(var.tags, { Stage = "monitoring" })
}

# CI/CD de la inferencia. Lo aplica Kevin a mano con -target=module.cicd, nunca el workflow.
module "cicd" {
  source = "./modules/cicd"

  project               = var.project
  account_id            = var.account_id
  region                = var.region
  github_subject_prefix = var.github_subject_prefix
  create_oidc_provider  = var.create_github_oidc_provider
  lake_bucket_arn       = module.lake.bucket_arn
  ecr_repository_name   = "${var.project}-inference"
  tags                  = merge(var.tags, { Stage = "cicd" })
}
