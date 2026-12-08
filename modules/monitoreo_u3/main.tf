# Monitoreo, decisiones por politica y panel del Portal U3.
#
# Senales (ver docs/plan_u3.md, E01):
#   Demanda  -> CPUUtilization promedio del ASG (AWS/EC2, 60 s, monitoreo detallado)
#               ACCION AUTOMATICA: politicas de escalamiento por pasos (+1 / -1).
#   Salud    -> salud ELB del target group (/health)
#               ACCION AUTOMATICA: la ejecuta el ASG (health_check_type = ELB), no una alarma.
#               ALARMA INFORMATIVA: UnHealthyHostCount >= 1 (sin acciones).
#   Funcion  -> GET /api/check desde el observador independiente (fuera de AWS).
#
# Se usa escalamiento por pasos (step scaling) en vez de target tracking:
# target tracking crea alarmas de 3 periodos para subir y 15 para bajar; con
# la activacion maxima del paquete (300 s) y la sesion del laboratorio, la
# reduccion tardaria demasiado. Las alarmas propias permiten declarar periodo,
# datapoints y umbral exactos.

locals {
  cpu_dim = { AutoScalingGroupName = var.asg_name }
  tg_dims = { TargetGroup = var.target_group_arn_suffix, LoadBalancer = var.alb_arn_suffix }
  log_grp = "/aws/events/${var.u3_prefix}-asg-eventos"
}

# ---------------- Politicas (controlador de escalamiento) ----------------

resource "aws_autoscaling_policy" "aumentar" {
  name                      = "${var.u3_prefix}-pol-aumentar"
  autoscaling_group_name    = var.asg_name
  policy_type               = "StepScaling"
  adjustment_type           = "ChangeInCapacity"
  metric_aggregation_type   = "Average"
  estimated_instance_warmup = var.instance_warmup

  step_adjustment {
    scaling_adjustment          = 1
    metric_interval_lower_bound = 0
  }
}

resource "aws_autoscaling_policy" "reducir" {
  name                      = "${var.u3_prefix}-pol-reducir"
  autoscaling_group_name    = var.asg_name
  policy_type               = "StepScaling"
  adjustment_type           = "ChangeInCapacity"
  metric_aggregation_type   = "Average"
  estimated_instance_warmup = var.instance_warmup

  step_adjustment {
    scaling_adjustment          = -1
    metric_interval_upper_bound = 0
  }
}

# ---------------- Alarmas con accion automatica ----------------

resource "aws_cloudwatch_metric_alarm" "cpu_alta" {
  alarm_name          = "${var.u3_prefix}-alarma-cpu-alta"
  alarm_description   = "ACCION: CPU promedio del ASG >= ${var.cpu_high_threshold}% en ${var.cpu_high_datapoints} de ${var.cpu_high_periods} periodos de 60 s -> politica aumentar (+1)."
  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  dimensions          = local.cpu_dim
  statistic           = "Average"
  period              = 60
  evaluation_periods  = var.cpu_high_periods
  datapoints_to_alarm = var.cpu_high_datapoints
  threshold           = var.cpu_high_threshold
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "missing" # ausencia de datos no es CPU baja
  alarm_actions       = [aws_autoscaling_policy.aumentar.arn]
  tags                = var.tags
}

resource "aws_cloudwatch_metric_alarm" "cpu_baja" {
  alarm_name          = "${var.u3_prefix}-alarma-cpu-baja"
  alarm_description   = "ACCION: CPU promedio del ASG < ${var.cpu_low_threshold}% en ${var.cpu_low_periods} periodos de 60 s -> politica reducir (-1), sin bajar del minimo."
  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  dimensions          = local.cpu_dim
  statistic           = "Average"
  period              = 60
  evaluation_periods  = var.cpu_low_periods
  datapoints_to_alarm = var.cpu_low_periods
  threshold           = var.cpu_low_threshold
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "missing"
  alarm_actions       = [aws_autoscaling_policy.reducir.arn]
  tags                = var.tags
}

# ---------------- Alarma informativa (sin acciones) ----------------

resource "aws_cloudwatch_metric_alarm" "destinos_no_saludables" {
  alarm_name          = "${var.u3_prefix}-alarma-destino-no-saludable"
  alarm_description   = "INFORMATIVA (sin acciones): hay al menos un destino no saludable en el target group. La reparacion la ejecuta el ASG por salud ELB."
  namespace           = "AWS/ApplicationELB"
  metric_name         = "UnHealthyHostCount"
  dimensions          = local.tg_dims
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = []
  ok_actions          = []
  tags                = var.tags
}

# ---------------- Eventos del ASG -> CloudWatch Logs ----------------
# Registra lanzamientos/terminaciones del ASG fuera de las instancias, para el
# panel y como fuente independiente de la instancia afectada.

resource "aws_cloudwatch_log_group" "eventos" {
  #checkov:skip=CKV_AWS_338:Retencion de 14 dias suficiente para un laboratorio de una unidad.
  #checkov:skip=CKV_AWS_158:Cifrado por defecto de CloudWatch Logs; KMS propio no necesario en Learner Lab.
  count             = var.asg_events_enabled ? 1 : 0
  name              = local.log_grp
  retention_in_days = 14
  tags              = var.tags
}

resource "aws_cloudwatch_event_rule" "asg" {
  count       = var.asg_events_enabled ? 1 : 0
  name        = "${var.u3_prefix}-regla-asg"
  description = "Eventos de lanzamiento y terminacion del ASG ${var.asg_name}"
  event_pattern = jsonencode({
    source = ["aws.autoscaling"]
    detail = { AutoScalingGroupName = [var.asg_name] }
  })
  tags = var.tags
}

resource "aws_cloudwatch_event_target" "asg_logs" {
  count = var.asg_events_enabled ? 1 : 0
  rule  = aws_cloudwatch_event_rule.asg[0].name
  arn   = aws_cloudwatch_log_group.eventos[0].arn
}

data "aws_iam_policy_document" "eventos_logs" {
  count = var.asg_events_enabled ? 1 : 0
  statement {
    effect    = "Allow"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.eventos[0].arn}:*"]
    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com", "delivery.logs.amazonaws.com"]
    }
  }
}

resource "aws_cloudwatch_log_resource_policy" "eventos" {
  count           = var.asg_events_enabled ? 1 : 0
  policy_name     = "${var.u3_prefix}-eventbridge-logs"
  policy_document = data.aws_iam_policy_document.eventos_logs[0].json
}

# ---------------- Panel operacional ----------------

resource "aws_cloudwatch_dashboard" "panel" {
  dashboard_name = "${var.u3_prefix}-panel"
  dashboard_body = jsonencode({
    widgets = concat([
      {
        type = "text", x = 0, y = 0, width = 24, height = 3
        properties = {
          markdown = join("\n", [
            "## NexoAndes U3 · Portal Operacional · ${var.asg_name}",
            "Fuentes: **AWS/EC2** (CPU, monitoreo detallado 60 s), **AWS/AutoScaling** (capacidad, 1 min), **AWS/ApplicationELB** (salud y solicitudes, 60 s), alarmas y eventos del ASG. Escalamiento: CPU >= ${var.cpu_high_threshold}% (${var.cpu_high_datapoints} de ${var.cpu_high_periods} min) -> +1; CPU < ${var.cpu_low_threshold}% (${var.cpu_low_periods} min) -> -1. Capacidad min ${var.capacity_min} / max ${var.capacity_max}.",
            "La hora de la ultima muestra se ve al pasar el cursor por cada grafico. **Un hueco en la linea es ausencia de datos: no equivale a 0 ni a estado saludable.**",
          ])
        }
      },
      {
        type = "metric", x = 0, y = 3, width = 12, height = 7
        properties = {
          title  = "Demanda: CPU del ASG (%) · periodo 60 s"
          region = var.region
          view   = "timeSeries"
          period = 60
          stat   = "Average"
          metrics = [
            ["AWS/EC2", "CPUUtilization", "AutoScalingGroupName", var.asg_name, { stat = "Average", label = "CPU promedio del grupo (senal de la politica)" }],
            ["AWS/EC2", "CPUUtilization", "AutoScalingGroupName", var.asg_name, { stat = "Maximum", label = "CPU maxima de una instancia" }],
          ]
          yAxis = { left = { min = 0, max = 100 } }
          annotations = {
            horizontal = [
              { label = "Umbral aumento", value = var.cpu_high_threshold },
              { label = "Umbral reduccion", value = var.cpu_low_threshold },
            ]
          }
        }
      },
      {
        type = "metric", x = 12, y = 3, width = 12, height = 7
        properties = {
          title  = "Capacidad del ASG (instancias) · 1 min"
          region = var.region
          view   = "timeSeries"
          period = 60
          stat   = "Maximum"
          metrics = [
            ["AWS/AutoScaling", "GroupDesiredCapacity", "AutoScalingGroupName", var.asg_name, { label = "Deseada" }],
            ["AWS/AutoScaling", "GroupInServiceInstances", "AutoScalingGroupName", var.asg_name, { label = "En servicio (disponible)" }],
            ["AWS/AutoScaling", "GroupPendingInstances", "AutoScalingGroupName", var.asg_name, { label = "Pendientes" }],
            ["AWS/AutoScaling", "GroupTerminatingInstances", "AutoScalingGroupName", var.asg_name, { label = "Terminando" }],
            ["AWS/AutoScaling", "GroupMinSize", "AutoScalingGroupName", var.asg_name, { label = "Minima" }],
            ["AWS/AutoScaling", "GroupMaxSize", "AutoScalingGroupName", var.asg_name, { label = "Maxima" }],
          ]
          yAxis = { left = { min = 0, max = 6 } }
        }
      },
      {
        type = "metric", x = 0, y = 10, width = 12, height = 6
        properties = {
          title  = "Salud de destinos del Target Group · 60 s"
          region = var.region
          view   = "timeSeries"
          period = 60
          metrics = [
            ["AWS/ApplicationELB", "HealthyHostCount", "TargetGroup", var.target_group_arn_suffix, "LoadBalancer", var.alb_arn_suffix, { stat = "Minimum", label = "Destinos saludables (min)" }],
            ["AWS/ApplicationELB", "UnHealthyHostCount", "TargetGroup", var.target_group_arn_suffix, "LoadBalancer", var.alb_arn_suffix, { stat = "Maximum", label = "Destinos NO saludables (max)" }],
          ]
          yAxis = { left = { min = 0, max = 6 } }
        }
      },
      {
        type = "metric", x = 12, y = 10, width = 12, height = 6
        properties = {
          title  = "Solicitudes y errores en el ALB · suma por 60 s"
          region = var.region
          view   = "timeSeries"
          period = 60
          stat   = "Sum"
          metrics = [
            ["AWS/ApplicationELB", "RequestCount", "TargetGroup", var.target_group_arn_suffix, "LoadBalancer", var.alb_arn_suffix, { label = "Solicitudes" }],
            ["AWS/ApplicationELB", "HTTPCode_Target_5XX_Count", "TargetGroup", var.target_group_arn_suffix, "LoadBalancer", var.alb_arn_suffix, { label = "5XX del destino" }],
            ["AWS/ApplicationELB", "HTTPCode_ELB_5XX_Count", "LoadBalancer", var.alb_arn_suffix, { label = "5XX del ALB" }],
          ]
        }
      },
      {
        type = "alarm", x = 0, y = 16, width = 24, height = 3
        properties = {
          title = "Estado de alarmas (accion automatica e informativa)"
          alarms = [
            aws_cloudwatch_metric_alarm.cpu_alta.arn,
            aws_cloudwatch_metric_alarm.cpu_baja.arn,
            aws_cloudwatch_metric_alarm.destinos_no_saludables.arn,
          ]
        }
      },
      ],
      [for w in [
        {
          type = "log", x = 0, y = 19, width = 24, height = 7
          properties = {
            title  = "Eventos/acciones del ASG (EventBridge -> CloudWatch Logs)"
            region = var.region
            view   = "table"
            query  = "SOURCE '${local.log_grp}' | fields @timestamp, `detail-type` as evento, detail.EC2InstanceId as instancia, detail.Cause as causa | sort @timestamp desc | limit 25"
          }
        }
      ] : w if var.asg_events_enabled]
    )
  })
}
