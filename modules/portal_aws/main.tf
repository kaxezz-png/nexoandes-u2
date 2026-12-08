# Modulo AWS: red 10.X.0.0/16, ALB, Launch Template y ASG del Portal.
#
# Recursos HEREDADOS de U2 (conservan nombre na-u2-* y tag fase=U2):
#   VPC, subredes A/B, IGW, tabla de rutas, SG del ALB y de EC2, ALB,
#   listener y target group. U3 solo cambia la ruta de salud del target
#   group a /health (exigida por el Portal U3).
# Recursos NUEVOS de U3 (nombre na-u3-* y tag fase=U3):
#   Launch Template del Portal U3 y ASG con nombre estable.

locals {
  vpc_cidr = "10.${var.x}.0.0/16"
  subnets = {
    a = { cidr = "10.${var.x}.10.0/24", az_index = 0 }
    b = { cidr = "10.${var.x}.20.0/24", az_index = 1 }
  }
  ami_id = var.ami_id != "" ? var.ami_id : data.aws_ami.ubuntu[0].id

  # ---- user_data: plantilla docente intacta + complemento documentado ----
  # Hallazgo del despliegue (08-12-2026): la plantilla 0.1.1 fija `umask 027`
  # y crea el venv como root:root 0750, pero el servicio corre como el usuario
  # `nexoandes`. systemd no puede ejecutar /opt/nexoandes/venv/bin/python
  # (status=203/EXEC, Permission denied) y el Portal nunca escucha en :80.
  # El complemento solo da lectura/recorrido al grupo nexoandes sobre el venv
  # y reinicia el servicio. No toca la plantilla, la configuracion ni el token.
  portal_script = templatefile(var.portal_template_path, {
    portal_config_b64 = base64encode(jsonencode(local.portal_config))
  })

  complemento_permisos = <<-EOT
    #!/bin/bash
    # Complemento U3 de NexoAndes: permisos del venv del Portal (ver modules/portal_aws/main.tf).
    set -euo pipefail
    if [ -d /opt/nexoandes/venv ]; then
      chgrp -R nexoandes /opt/nexoandes/venv
      chmod -R g+rX /opt/nexoandes/venv
      systemctl reset-failed nexoandes-u3.service || true
      systemctl restart nexoandes-u3.service
      echo "Complemento U3: permisos del venv corregidos y servicio reiniciado."
    fi
  EOT

  # Entrega por cloud-config (2.o intento). El 1.er intento con MIME multipart
  # fallo: cloud-init no pudo procesar la parte de la plantilla
  # ("Failed calling handler ShellScriptPartHandler ... 01-portal-u3.sh"),
  # probablemente por los caracteres no ASCII de la plantilla (·) en una parte
  # MIME de 8 bits. Con write_files la plantilla viaja comprimida en
  # gzip+base64 (byte a byte, sin reinterpretar caracteres) y runcmd ejecuta
  # primero la plantilla intacta y despues el complemento.
  bootstrap_dir = "/var/lib/nexoandes-bootstrap"

  user_data_cloud_config = join("\n", [
    "#cloud-config",
    yamlencode({
      write_files = [
        {
          path        = "${local.bootstrap_dir}/01-portal-u3.sh"
          owner       = "root:root"
          permissions = "0700"
          encoding    = "gz+b64"
          content     = base64gzip(local.portal_script)
        },
        {
          path        = "${local.bootstrap_dir}/02-complemento-permisos.sh"
          owner       = "root:root"
          permissions = "0700"
          content     = local.complemento_permisos
        },
      ]
      runcmd = [
        ["bash", "${local.bootstrap_dir}/01-portal-u3.sh"],
        ["bash", "${local.bootstrap_dir}/02-complemento-permisos.sh"],
      ]
    }),
  ])

  tags_u2 = merge(var.tags, { fase = "U2" })
  tags_u3 = merge(var.tags, { fase = "U3" })

  # Capacidad efectiva. Etapa 1 (portal_enabled = false): todo en 0, para
  # preparar bucket y token antes de lanzar instancias (README del Portal U3).
  cap_min = var.portal_enabled ? var.capacity_min : 0
  cap_max = var.portal_enabled ? var.capacity_max : 0
  cap_ini = var.portal_enabled ? var.capacity_initial : 0

  # Parametros del Portal U3 (README_PORTAL_U3, "Parametros de la plantilla").
  # Sin secretos: el token vive solo en S3 privado.
  portal_config = {
    student             = var.student
    course              = var.course
    x                   = var.x
    build               = var.build_ref
    app_version         = var.app_version
    account_id          = data.aws_caller_identity.current.account_id
    aws_region          = data.aws_region.current.name
    asg_name            = var.asg_name
    target_group_arn    = aws_lb_target_group.portal.arn
    coord_bucket        = var.coord_bucket
    coord_prefix        = var.coord_prefix
    instance_limit      = 6
    replacement_reserve = var.replacement_reserve
    max_load_seconds    = var.max_load_seconds
    max_cpu_percent     = var.max_cpu_percent
    max_workers         = var.max_workers
  }
}

data "aws_caller_identity" "current" {}

data "aws_region" "current" {}

data "aws_availability_zones" "available" {
  #checkov:skip=CKV_AWS_394:Se usan las dos primeras zonas disponibles de la region; la referencia U2 solo exige zonas distintas.
  state = "available"
}

# El Portal U3 exige Ubuntu Server 24.04 LTS x86_64 (U2 usaba 22.04).
data "aws_ami" "ubuntu" {
  count       = var.ami_id == "" ? 1 : 0
  most_recent = true
  owners      = ["099720109477"] # Canonical

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }

  filter {
    name   = "architecture"
    values = ["x86_64"]
  }
}

# ---------------- Red (heredada U2) ----------------

resource "aws_vpc" "this" {
  #checkov:skip=CKV2_AWS_11:Flow logs fuera del alcance U3 (sin plataforma avanzada de observabilidad); costo adicional en Learner Lab.
  #checkov:skip=CKV2_AWS_12:El SG por defecto se restringe con aws_default_security_group (falso positivo del analisis estatico).
  cidr_block           = local.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = merge(local.tags_u2, { Name = "${var.name_prefix}-aws-vpc" })
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = merge(local.tags_u2, { Name = "${var.name_prefix}-aws-igw" })
}

resource "aws_subnet" "public" {
  #checkov:skip=CKV_AWS_130:Subredes publicas heredadas de U2: salida del bootstrap sin NAT (decision de costo documentada). Entrada a EC2 solo desde el SG del ALB.
  for_each = local.subnets

  vpc_id                  = aws_vpc.this.id
  cidr_block              = each.value.cidr
  availability_zone       = data.aws_availability_zones.available.names[each.value.az_index]
  map_public_ip_on_launch = true

  tags = merge(local.tags_u2, { Name = "${var.name_prefix}-aws-subnet-${each.key}" })
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id

  # Salida autorizada del bootstrap: IGW + IP publica (sin NAT, sin costo
  # adicional). Las EC2 solo aceptan entrada desde el SG del ALB.
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.this.id
  }

  tags = merge(local.tags_u2, { Name = "${var.name_prefix}-aws-rt" })
}

resource "aws_route_table_association" "public" {
  for_each = aws_subnet.public

  subnet_id      = each.value.id
  route_table_id = aws_route_table.public.id
}

# ---------------- Seguridad (heredada U2) ----------------

# SG por defecto del VPC sin reglas (nadie lo usa). Agregado en U3 por el
# analisis de seguridad del pipeline.
resource "aws_default_security_group" "default" {
  vpc_id = aws_vpc.this.id
  tags   = merge(local.tags_u2, { Name = "${var.name_prefix}-default-sg-sin-reglas" })
}

resource "aws_security_group" "alb" {
  #checkov:skip=CKV_AWS_260:Origenes limitados por var.allowed_http_cidrs; la validacion de la variable rechaza 0.0.0.0/0.
  name        = "${var.name_prefix}-alb-sg"
  description = "HTTP 80 desde origenes autorizados hacia el ALB"
  vpc_id      = aws_vpc.this.id

  ingress {
    description = "HTTP desde origenes autorizados"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = var.allowed_http_cidrs
  }

  egress {
    description = "Salida hacia los destinos del VPC"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = [local.vpc_cidr]
  }

  tags = merge(local.tags_u2, { Name = "${var.name_prefix}-alb-sg" })
}

resource "aws_security_group" "ec2" {
  #checkov:skip=CKV_AWS_382:El bootstrap necesita salida HTTPS a apt, PyPI y APIs AWS de IP variables; sin NAT ni endpoints.
  name        = "${var.name_prefix}-ec2-sg"
  description = "Puerto 80 solo desde el SG del ALB. Sin SSH."
  vpc_id      = aws_vpc.this.id

  ingress {
    description     = "HTTP solo desde el ALB"
    from_port       = 80
    to_port         = 80
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }

  egress {
    description = "Salida HTTPS/HTTP del bootstrap (apt, PyPI) y APIs AWS"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(local.tags_u2, { Name = "${var.name_prefix}-ec2-sg" })
}

# ---------------- Balanceador (heredado U2) ----------------

resource "aws_lb" "this" {
  #checkov:skip=CKV_AWS_150:Proteccion contra borrado desactivada para permitir la limpieza por pipeline (E08).
  #checkov:skip=CKV_AWS_91:Access logs del ALB fuera del alcance U3; el observador HTTP independiente registra cada muestra.
  #checkov:skip=CKV2_AWS_28:WAF no disponible/necesario en Learner Lab; el ALB se limita a origenes autorizados.
  #checkov:skip=CKV2_AWS_20:Sin certificado TLS autorizado en Learner Lab; no hay listener HTTPS al cual redirigir.
  name                       = "${var.name_prefix}-alb"
  load_balancer_type         = "application"
  internal                   = false
  security_groups            = [aws_security_group.alb.id]
  subnets                    = [for s in aws_subnet.public : s.id]
  drop_invalid_header_fields = true

  tags = merge(local.tags_u2, { Name = "${var.name_prefix}-alb" })
}

resource "aws_lb_target_group" "portal" {
  #checkov:skip=CKV_AWS_378:Trafico ALB->EC2 dentro del VPC en HTTP; el Portal didactico escucha solo en 80.
  name                 = "${var.name_prefix}-tg"
  port                 = 80
  protocol             = "HTTP"
  vpc_id               = aws_vpc.this.id
  target_type          = "instance"
  deregistration_delay = 30 # drenaje al retirar destinos

  # U3: el Portal exige /health como ruta de salud. Con falla inyectada
  # devuelve 503 persistente -> 2 chequeos x 10 s = ~20 s para "unhealthy".
  # El ASG usa esta salud (health_check_type = ELB) para reemplazar.
  health_check {
    path                = "/health"
    matcher             = "200"
    interval            = var.tg_health_interval
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = var.tg_unhealthy_threshold
  }

  tags = merge(local.tags_u2, { Name = "${var.name_prefix}-tg" })
}

resource "aws_lb_listener" "http" {
  #checkov:skip=CKV_AWS_2:Sin certificado TLS autorizado (ACM) en Learner Lab; riesgo mitigado limitando origenes (README Portal U3).
  #checkov:skip=CKV_AWS_103:No aplica sin listener HTTPS.
  load_balancer_arn = aws_lb.this.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.portal.arn
  }

  tags = local.tags_u2
}

# ---------------- Computo U3 ----------------

resource "aws_launch_template" "portal" {
  #checkov:skip=CKV_AWS_88:IP publica para la salida del bootstrap sin NAT; el SG solo admite entrada desde el ALB.
  name                   = "${var.u3_prefix}-lt"
  description            = "Portal U3 ${var.app_version} build ${var.build_ref}"
  image_id               = local.ami_id
  instance_type          = var.instance_type
  update_default_version = true

  # Plantilla autocontenida > 16 KiB: el README del Portal U3 exige base64gzip.
  # Se entrega como cloud-config: write_files con la plantilla docente SIN
  # MODIFICAR (gzip+base64) y el complemento de permisos; runcmd los ejecuta
  # en ese orden (ver locals).
  user_data = base64gzip(local.user_data_cloud_config)

  # Perfil autorizado de Learner Lab (S3 de coordinacion y consultas Describe).
  iam_instance_profile {
    name = var.instance_profile_name
  }

  # Monitoreo detallado: CPUUtilization cada 60 s (basico = 300 s). Sin el,
  # la carga maxima del paquete (300 s) no alcanza para evaluar la alarma.
  monitoring {
    enabled = true
  }

  network_interfaces {
    associate_public_ip_address = true
    security_groups             = [aws_security_group.ec2.id]
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required" # IMDSv2 obligatorio
    http_put_response_hop_limit = 1
  }

  tag_specifications {
    resource_type = "instance"
    # default_tags del provider no llegan a las instancias que lanza el ASG.
    tags = merge(local.tags_u3, {
      Name           = "${var.u3_prefix}-ec2"
      portal_version = var.app_version
      build_ref      = var.build_ref
    })
  }

  tag_specifications {
    resource_type = "volume"
    tags          = merge(local.tags_u3, { Name = "${var.u3_prefix}-ec2-vol" })
  }

  tags = merge(local.tags_u3, { Name = "${var.u3_prefix}-lt" })
}

# ASG con NOMBRE ESTABLE (el Portal lo recibe como parametro; en U2 el nombre
# cambiaba con cada version del Launch Template por el blue-green).
#
# Division de responsabilidades:
#   Terraform administra: min, max, plantilla, salud, gracia, metricas, politica de mantenimiento.
#   El controlador de escalamiento (politicas + alarmas) administra: desired_capacity.
#   -> ignore_changes = [desired_capacity] para que un apply posterior no
#      deshaga un ajuste legitimo de capacidad.
resource "aws_autoscaling_group" "portal" {
  name                      = var.asg_name
  min_size                  = local.cap_min
  max_size                  = local.cap_max
  desired_capacity          = local.cap_ini
  vpc_zone_identifier       = [for s in aws_subnet.public : s.id]
  target_group_arns         = [aws_lb_target_group.portal.arn]
  health_check_type         = "ELB" # remediacion: el ASG reemplaza destinos no saludables
  health_check_grace_period = var.health_check_grace_period
  default_instance_warmup   = var.instance_warmup
  wait_for_capacity_timeout = "15m"
  min_elb_capacity          = local.cap_min

  # Metricas del grupo para el panel (capacidad deseada / en servicio).
  metrics_granularity = "1Minute"
  enabled_metrics = [
    "GroupMinSize",
    "GroupMaxSize",
    "GroupDesiredCapacity",
    "GroupInServiceInstances",
    "GroupPendingInstances",
    "GroupTerminatingInstances",
    "GroupTotalInstances",
  ]

  launch_template {
    id      = aws_launch_template.portal.id
    version = aws_launch_template.portal.latest_version
  }

  # Reemplazo por salud: lanzar antes de terminar (100 %) y como maximo
  # 150 % de la deseada. Con deseada 2 -> pico 3; con deseada 3 -> pico 4.
  instance_maintenance_policy {
    min_healthy_percentage = 100
    max_healthy_percentage = 150
  }

  lifecycle {
    ignore_changes = [desired_capacity]

    precondition {
      condition     = var.capacity_min <= var.capacity_initial && var.capacity_initial < var.capacity_max
      error_message = "Se requiere minima <= inicial < maxima para poder demostrar crecimiento."
    }
  }

  dynamic "tag" {
    for_each = merge(local.tags_u3, { Name = var.asg_name })
    content {
      key                 = tag.key
      value               = tag.value
      propagate_at_launch = false # las instancias reciben tags desde el Launch Template
    }
  }
}
