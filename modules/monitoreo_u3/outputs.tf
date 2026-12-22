output "dashboard_name" {
  value = aws_cloudwatch_dashboard.panel.dashboard_name
}

output "policy" {
  value = {
    nombre      = aws_autoscaling_policy.cpu_objetivo.name
    tipo        = aws_autoscaling_policy.cpu_objetivo.policy_type
    asg         = aws_autoscaling_policy.cpu_objetivo.autoscaling_group_name
    objetivo    = aws_autoscaling_policy.cpu_objetivo.target_tracking_configuration[0].target_value
    metrica     = aws_autoscaling_policy.cpu_objetivo.target_tracking_configuration[0].predefined_metric_specification[0].predefined_metric_type
    reduce_auto = !aws_autoscaling_policy.cpu_objetivo.target_tracking_configuration[0].disable_scale_in
  }
}

output "alarm_names" {
  value = {
    destino_no_sano_informativa = aws_cloudwatch_metric_alarm.destinos_no_saludables.alarm_name
  }
}

output "events_log_group" {
  value = var.asg_events_enabled ? aws_cloudwatch_log_group.eventos[0].name : "deshabilitado"
}
