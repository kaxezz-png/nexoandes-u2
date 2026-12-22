# Pruebas IaC U3 + Examen Transversal (terraform test). Usan providers simulados: no requieren
# credenciales ni crean recursos. Comprueban decisiones de diseno declaradas
# en docs/plan_u3.md y docs/plan_et.md antes de que el plan llegue a la nube.

mock_provider "aws" {
  override_data {
    target = module.portal_aws.data.aws_availability_zones.available
    values = { names = ["us-east-1a", "us-east-1b"] }
  }
  override_data {
    target = module.portal_aws.data.aws_caller_identity.current
    values = { account_id = "123456789012" }
  }
  override_data {
    target = module.portal_aws.data.aws_region.current
    values = { name = "us-east-1" }
  }
  override_data {
    target = module.portal_aws.data.aws_ami.ubuntu
    values = { id = "ami-0123456789abcdef0" }
  }
  override_data {
    target = module.monitoreo_u3.data.aws_iam_policy_document.eventos_logs
    values = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

mock_provider "azurerm" {}

# Valores explicitos (no dependen de los .tfvars del repositorio).
variables {
  x                  = 7
  course             = "c50"
  aws_region         = "us-east-1"
  app_version        = "et"
  asg_revision       = 1
  build_ref          = "test0000"
  allowed_http_cidrs = ["203.0.113.10/32"]
}

run "etapa1_asg_sin_capacidad" {
  command = plan

  variables {
    portal_enabled = false
  }

  assert {
    condition     = module.portal_aws.capacity.minima == 0 && module.portal_aws.capacity.maxima == 0
    error_message = "En la etapa 1 el ASG no debe lanzar instancias."
  }
}

run "etapa2_capacidad_y_remediacion" {
  command = plan

  variables {
    portal_enabled       = true
    aws_capacity_initial = 2
    aws_capacity_min     = 2
    aws_capacity_max     = 3
    replacement_reserve  = 2
  }

  assert {
    condition     = module.portal_aws.capacity.minima == 2 && module.portal_aws.capacity.maxima == 3
    error_message = "Capacidad declarada: minima 2, maxima 3."
  }

  assert {
    condition     = module.portal_aws.capacity.salud == "ELB"
    error_message = "La remediacion requiere health_check_type = ELB en el ASG."
  }

  assert {
    condition     = module.portal_aws.capacity.gracia_s == 300
    error_message = "La gracia declarada es 300 s."
  }
}

run "nombres_y_alcance" {
  command = plan

  assert {
    condition     = module.portal_aws.asg_name == "na-u3-c50-a007-asg-et"
    error_message = "El nombre del ASG debe terminar en la version desplegada (clave del reemplazo)."
  }

  assert {
    condition     = output.coordinacion.prefijo == "na-u3-c50-a007/control"
    error_message = "Prefijo de control inesperado."
  }

  assert {
    condition     = output.azure.resource_group == "-"
    error_message = "El examen no debe desplegar Azure (definicion conservada)."
  }
}

run "rechaza_exceder_seis_ec2" {
  command = plan

  variables {
    aws_capacity_max    = 5
    replacement_reserve = 2
  }

  expect_failures = [var.replacement_reserve]
}

run "rechaza_alb_abierto_a_internet" {
  command = plan

  variables {
    allowed_http_cidrs = ["0.0.0.0/0"]
  }

  expect_failures = [var.allowed_http_cidrs]
}

run "rechaza_sin_margen_de_crecimiento" {
  command = plan

  variables {
    portal_enabled       = true
    aws_capacity_initial = 3
    aws_capacity_min     = 2
    aws_capacity_max     = 3
  }

  expect_failures = [var.aws_capacity_max]
}

# ---------- Requerimiento del examen ----------

run "politica_target_tracking_cpu_40" {
  command = plan

  assert {
    condition     = output.monitoreo.politica.tipo == "TargetTrackingScaling" && output.monitoreo.politica.objetivo == 40
    error_message = "La politica debe ser target tracking con objetivo de 40 %."
  }

  assert {
    condition     = output.monitoreo.politica.metrica == "ASGAverageCPUUtilization" && output.monitoreo.politica.reduce_auto
    error_message = "La politica debe usar la CPU media del grupo y permitir la reduccion automatica."
  }

  assert {
    condition     = output.monitoreo.politica.asg == "na-u3-c50-a007-asg-et"
    error_message = "La politica debe controlar el ASG de la version nueva."
  }
}

run "retorno_a_v3_disponible" {
  command = plan

  variables {
    app_version = "v3"
  }

  assert {
    condition     = module.portal_aws.asg_name == "na-u3-c50-a007-asg-v3"
    error_message = "El retorno debe crear su propio grupo (blue-green en sentido inverso)."
  }

  assert {
    condition     = local.paquete.plantilla == "user_data_u3.sh.tpl" && local.paquete.carga_s == 300 && local.paquete.cpu == 70
    error_message = "El retorno debe usar el paquete U3 y sus techos."
  }
}

run "rechaza_version_desconocida" {
  command = plan

  variables {
    app_version = "ET2"
  }

  expect_failures = [var.app_version]
}

run "et_corrige_permisos_del_venv" {
  command = plan

  assert {
    condition     = module.portal_aws.bootstrap_ajustado
    error_message = "El paquete ET 1.0.0 necesita los permisos del venv para iniciar."
  }
}

run "v3_no_requiere_ajuste" {
  command = plan

  variables {
    app_version = "v3"
  }

  assert {
    condition     = !module.portal_aws.bootstrap_ajustado
    error_message = "El paquete U3 0.1.2 ya trae la correccion: no debe duplicarse."
  }
}

run "reintento_usa_un_grupo_nuevo" {
  command = plan

  variables {
    asg_revision = 2
  }

  assert {
    condition     = module.portal_aws.asg_name == "na-u3-c50-a007-asg-et-r2"
    error_message = "El reintento debe crear un ASG con otro nombre."
  }
}
