# Pruebas IaC U3 (terraform test). Usan providers simulados: no requieren
# credenciales ni crean recursos. Comprueban decisiones de diseno declaradas
# en docs/plan_u3.md antes de que el plan llegue a la nube.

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
    target = module.coordinacion_u3.data.aws_iam_policy_document.solo_tls
    values = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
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
  app_version        = "v3"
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

run "nombres_estables_u3" {
  command = plan

  assert {
    condition     = module.portal_aws.asg_name == "na-u3-c50-a007-asg"
    error_message = "El ASG debe tener nombre estable na-u3-cNN-aNNN-asg (entrada del Portal)."
  }

  assert {
    condition     = output.coordinacion.prefijo == "na-u3-c50-a007/control"
    error_message = "Prefijo de control inesperado."
  }

  assert {
    condition     = output.azure.resource_group == "-"
    error_message = "U3 no debe desplegar Azure (definicion conservada)."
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
