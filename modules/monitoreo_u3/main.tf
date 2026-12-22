# Monitoreo, politica de escalamiento y panel del Portal.
#
# Senales (ver docs/plan_et.md):
#   Demanda  -> CPU media del ASG (ASGAverageCPUUtilization, 60 s con monitoreo detallado)
#               ACCION AUTOMATICA: politica target tracking, objetivo var.cpu_target.
#   Salud    -> salud ELB del target group (/health)
#               ACCION AUTOMATICA: la ejecuta el ASG (health_check_type = ELB), no una alarma.
#               ALARMA INFORMATIVA: UnHealthyHostCount >= 1 (sin acciones).
#   Funcion  -> GET /api/check desde el observador independiente (fuera de AWS).
#
# El requerimiento del examen reemplaza el escalamiento por pasos de U3 por
# target tracking. Las alarmas de aumento y reduccion las crea y administra AWS
# (TargetTracking-<ASG>-AlarmHigh/AlarmLow-*): no se declaran ni se editan aqui.

locals {
  tg_dims = { TargetGroup = var.target_group_arn_suffix, LoadBalancer = var.alb_arn_suffix }
  log_grp = "/aws/events/${var.u3_prefix}-asg-eventos"
}

# ---------------- Politica (controlador de escalamiento) ----------------

resource "aws_autoscaling_policy" "cpu_objetivo" {
  name                      = "${var.u3_prefix}-pol-cpu-objetivo"
  autoscaling_group_name    = var.asg_name
  policy_type               = "TargetTrackingScaling"
  estimated_instance_warmup = var.instance_warmup

  target_tracking_configuration {
    target_value     = var.cpu_target
    disable_scale_in = false # el retorno a la base tambien es automatico

    predefined_metric_specification {
      predefined_metric_type = "ASGAverageCPUUtilization"
    }
  }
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
            "## NexoAndes · Portal Operacional · ${var.asg_name}",
            "Fuentes: **AWS/EC2** (CPU, monitoreo detallado 60 s), **AWS/AutoScaling** (capacidad, 1 min), **AWS/ApplicationELB** (salud y solicitudes, 60 s), alarmas y eventos del ASG. Escalamiento: target tracking, CPU media objetivo ${var.cpu_target}% (alarmas administradas por AWS), calentamiento ${var.instance_warmup} s. Capacidad min ${var.capacity_min} / max ${var.capacity_max}.",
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
              { label = "Objetivo de la politica", value = var.cpu_target },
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
          title = "Alarma informativa: destino no saludable (el reemplazo lo ejecuta el ASG)"
          alarms = [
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
