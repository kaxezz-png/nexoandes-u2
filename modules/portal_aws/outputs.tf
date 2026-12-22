output "vpc_id" {
  value = aws_vpc.this.id
}

output "vpc_cidr" {
  value = aws_vpc.this.cidr_block
}

output "subnet_ids" {
  value = { for k, s in aws_subnet.public : k => s.id }
}

output "subnet_cidrs" {
  value = { for k, s in aws_subnet.public : k => "${s.cidr_block} (${s.availability_zone})" }
}

output "alb_dns_name" {
  value = aws_lb.this.dns_name
}

output "alb_arn_suffix" {
  value = aws_lb.this.arn_suffix
}

output "target_group_arn" {
  value = aws_lb_target_group.portal.arn
}

output "target_group_arn_suffix" {
  value = aws_lb_target_group.portal.arn_suffix
}

output "asg_name" {
  value = aws_autoscaling_group.portal.name
}

output "asg_arn" {
  value = aws_autoscaling_group.portal.arn
}

output "capacity" {
  description = "Capacidad declarada (la deseada real la administra el controlador)."
  value = {
    habilitada = var.portal_enabled
    inicial    = var.capacity_initial
    minima     = aws_autoscaling_group.portal.min_size
    maxima     = aws_autoscaling_group.portal.max_size
    gracia_s   = aws_autoscaling_group.portal.health_check_grace_period
    salud      = aws_autoscaling_group.portal.health_check_type
  }
}

output "launch_template_id" {
  value = aws_launch_template.portal.id
}

output "launch_template_version" {
  value = aws_launch_template.portal.latest_version
}

output "ami_id" {
  value = local.ami_id
}

output "region" {
  value = data.aws_region.current.name
}

output "bootstrap_ajustado" {
  description = "true si el user_data agrega los permisos del venv a la plantilla docente."
  value       = local.requiere_ajuste
}
