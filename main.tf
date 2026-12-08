# Orquestacion NexoAndes (U2 heredada + U3).
# Un root module compone:
#   - portal_aws       (heredado U2, extendido en U3: Portal U3, ASG estable, salud ELB)
#   - coordinacion_u3  (nuevo: bucket S3 privado de coordinacion del Portal)
#   - monitoreo_u3     (nuevo: politicas, alarmas, eventos y panel CloudWatch)
#   - portal_azure     (heredado U2: definicion conservada; se despliega solo si azure_enabled = true)

locals {
  student     = format("a%03d", var.x)
  name_prefix = "na-u2-${var.course}-${local.student}" # recursos heredados de U2
  u3_prefix   = "na-u3-${var.course}-${local.student}" # recursos nuevos de U3

  # La fase NO va en los tags comunes: los recursos heredados conservan
  # fase=U2 y los nuevos llevan fase=U3 (lo agrega cada modulo).
  common_tags = {
    proyecto = "NexoAndes"
    alumno   = local.student
    curso    = var.course
  }

  aws_tags = merge(local.common_tags, { proveedor = "aws" })
  u3_tags  = merge(local.aws_tags, { fase = "U3" })

  # Nombres estables U3 (entradas del Portal; evitan ciclos de dependencia).
  asg_name     = "${local.u3_prefix}-asg"
  coord_bucket = "${local.u3_prefix}-coord-${var.coord_bucket_suffix}"
  coord_prefix = "${local.u3_prefix}/control"

  # Azure heredado: artefacto v1 y fase U2 (procedencia registrada en la ficha U3).
  portal_azure_bootstrap = templatefile(
    "${path.root}/templates/user_data_u2.sh.tpl",
    {
      x              = var.x
      student        = local.student
      course         = var.course
      build_ref      = var.build_ref
      provider       = "azure"
      portal_version = "v1"
    }
  )
}

module "coordinacion_u3" {
  source = "./modules/coordinacion_u3"

  bucket_name = local.coord_bucket
  tags        = local.u3_tags
}

module "portal_aws" {
  source = "./modules/portal_aws"

  name_prefix           = local.name_prefix
  u3_prefix             = local.u3_prefix
  x                     = var.x
  student               = local.student
  course                = var.course
  app_version           = var.app_version
  build_ref             = var.build_ref
  portal_template_path  = "${path.root}/templates/user_data_u3.sh.tpl"
  instance_profile_name = var.aws_instance_profile
  instance_type         = var.aws_instance_type
  ami_id                = var.aws_ami_id
  allowed_http_cidrs    = var.allowed_http_cidrs
  tags                  = local.aws_tags

  portal_enabled            = var.portal_enabled
  asg_name                  = local.asg_name
  capacity_initial          = var.aws_capacity_initial
  capacity_min              = var.aws_capacity_min
  capacity_max              = var.aws_capacity_max
  health_check_grace_period = var.health_check_grace_period
  instance_warmup           = var.instance_warmup
  tg_health_interval        = var.tg_health_interval
  tg_unhealthy_threshold    = var.tg_unhealthy_threshold

  # El bucket debe existir antes que las instancias: se pasa el nombre desde
  # el modulo (dependencia implicita), no solo el local.
  coord_bucket        = module.coordinacion_u3.bucket_name
  coord_prefix        = local.coord_prefix
  replacement_reserve = var.replacement_reserve
  max_load_seconds    = var.max_load_seconds
  max_cpu_percent     = var.max_cpu_percent
  max_workers         = var.max_workers
}

module "monitoreo_u3" {
  source = "./modules/monitoreo_u3"

  u3_prefix               = local.u3_prefix
  region                  = var.aws_region
  asg_name                = module.portal_aws.asg_name
  alb_arn_suffix          = module.portal_aws.alb_arn_suffix
  target_group_arn_suffix = module.portal_aws.target_group_arn_suffix
  capacity_min            = var.aws_capacity_min
  capacity_max            = var.aws_capacity_max
  instance_warmup         = var.instance_warmup
  cpu_high_threshold      = var.cpu_high_threshold
  cpu_high_periods        = var.cpu_high_periods
  cpu_high_datapoints     = var.cpu_high_datapoints
  cpu_low_threshold       = var.cpu_low_threshold
  cpu_low_periods         = var.cpu_low_periods
  asg_events_enabled      = var.asg_events_enabled
  tags                    = local.u3_tags
}

# Azure: definicion heredada de U2, sin cambios funcionales. U3 no exige
# volver a desplegarla; azure_enabled = false evita crearla y no requiere
# la clave SSH en el pipeline.
module "portal_azure" {
  source = "./modules/portal_azure"
  count  = var.azure_enabled ? 1 : 0

  name_prefix          = local.name_prefix
  x                    = var.x
  location             = var.azure_location
  vm_size              = var.azure_vm_size
  bootstrap            = local.portal_azure_bootstrap
  admin_username       = var.azure_admin_username
  admin_ssh_public_key = var.azure_admin_ssh_public_key
  allowed_http_cidrs   = var.allowed_http_cidrs
  tags                 = merge(local.common_tags, { fase = "U2", proveedor = "azure" })
}

# Si Azure siguiera desplegado desde U2, conserva su direccion en el state.
moved {
  from = module.portal_azure
  to   = module.portal_azure[0]
}
