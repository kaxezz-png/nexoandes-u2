# Salidas por contexto. Sirven para correlacionar con la consulta al
# proveedor y con la respuesta HTTP del Portal (E03, E07).

output "identidad" {
  description = "Identidad configurada."
  value = {
    proyecto     = "NexoAndes"
    fase         = "U3"
    x            = var.x
    alumno       = local.student
    curso        = var.course
    prefijo_u3   = local.u3_prefix
    prefijo_u2   = local.name_prefix
    build_ref    = var.build_ref
    version_aws  = var.app_version
    azure_activo = var.azure_enabled
  }
}

output "aws" {
  description = "Recursos y endpoint del contexto AWS."
  value = {
    region                  = module.portal_aws.region
    endpoint                = "http://${module.portal_aws.alb_dns_name}"
    vpc_id                  = module.portal_aws.vpc_id
    vpc_cidr                = module.portal_aws.vpc_cidr
    subnet_ids              = module.portal_aws.subnet_ids
    subnet_cidrs            = module.portal_aws.subnet_cidrs
    asg_name                = module.portal_aws.asg_name
    capacidad_declarada     = module.portal_aws.capacity
    target_group_arn        = module.portal_aws.target_group_arn
    launch_template_id      = module.portal_aws.launch_template_id
    launch_template_version = module.portal_aws.launch_template_version
    ami_id                  = module.portal_aws.ami_id
  }
}

output "monitoreo" {
  description = "Panel, politicas y alarmas U3."
  value = {
    panel           = module.monitoreo_u3.dashboard_name
    panel_url       = "https://${var.aws_region}.console.aws.amazon.com/cloudwatch/home?region=${var.aws_region}#dashboards/dashboard/${module.monitoreo_u3.dashboard_name}"
    politicas       = module.monitoreo_u3.policy_names
    alarmas         = module.monitoreo_u3.alarm_names
    eventos_asg_log = module.monitoreo_u3.events_log_group
  }
}

output "coordinacion" {
  description = "Bucket y prefijo de control del Portal U3 (el token se carga fuera del pipeline)."
  value = {
    bucket       = module.coordinacion_u3.bucket_name
    prefijo      = local.coord_prefix
    objeto_token = "s3://${module.coordinacion_u3.bucket_name}/${local.coord_prefix}/operator.json"
  }
}

output "azure" {
  description = "Contexto Azure heredado (vacio si no se despliega en U3)."
  value = var.azure_enabled ? {
    location       = var.azure_location
    endpoint       = "http://${module.portal_azure[0].public_ip}"
    resource_group = module.portal_azure[0].resource_group_name
    vm_name        = module.portal_azure[0].vm_name
    } : {
    location       = var.azure_location
    endpoint       = "no desplegado en U3 (definicion heredada conservada)"
    resource_group = "-"
    vm_name        = "-"
  }
}

# Salidas simples (texto) para que el pipeline y los scripts las lean con `terraform output -raw`.
output "aws_endpoint" {
  value = "http://${module.portal_aws.alb_dns_name}"
}

output "aws_asg_name" {
  value = module.portal_aws.asg_name
}

output "aws_target_group_arn" {
  value = module.portal_aws.target_group_arn
}

output "aws_app_version" {
  value = var.app_version
}

output "aws_portal_enabled" {
  value = tostring(var.portal_enabled)
}

output "aws_coord_bucket" {
  value = module.coordinacion_u3.bucket_name
}

output "aws_coord_prefix" {
  value = local.coord_prefix
}

output "azure_enabled" {
  value = tostring(var.azure_enabled)
}
