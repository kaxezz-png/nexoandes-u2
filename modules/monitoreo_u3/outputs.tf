output "dashboard_name" {
  value = aws_cloudwatch_dashboard.panel.dashboard_name
}

output "policy_names" {
  value = {
    aumentar = aws_autoscaling_policy.aumentar.name
    reducir  = aws_autoscaling_policy.reducir.name
  }
}

output "alarm_names" {
  value = {
    cpu_alta_accion             = aws_cloudwatch_metric_alarm.cpu_alta.alarm_name
    cpu_baja_accion             = aws_cloudwatch_metric_alarm.cpu_baja.alarm_name
    destino_no_sano_informativa = aws_cloudwatch_metric_alarm.destinos_no_saludables.alarm_name
  }
}

output "events_log_group" {
  value = var.asg_events_enabled ? aws_cloudwatch_log_group.eventos[0].name : "deshabilitado"
}
