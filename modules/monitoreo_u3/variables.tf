variable "u3_prefix" {
  description = "Prefijo na-u3-cNN-aNNN."
  type        = string
}

variable "region" {
  description = "Region del panel."
  type        = string
}

variable "asg_name" {
  description = "Nombre del ASG controlado."
  type        = string
}

variable "alb_arn_suffix" {
  description = "Sufijo ARN del ALB (dimension LoadBalancer)."
  type        = string
}

variable "target_group_arn_suffix" {
  description = "Sufijo ARN del target group (dimension TargetGroup)."
  type        = string
}

variable "capacity_min" {
  description = "Capacidad minima declarada (para el texto del panel)."
  type        = number
}

variable "capacity_max" {
  description = "Capacidad maxima declarada (para el texto del panel)."
  type        = number
}

variable "instance_warmup" {
  description = "Calentamiento (s) declarado en las politicas."
  type        = number
}

variable "cpu_high_threshold" {
  description = "Umbral (%) de CPU promedio para aumentar."
  type        = number
}

variable "cpu_high_periods" {
  description = "Periodos de 60 s evaluados para aumentar."
  type        = number
}

variable "cpu_high_datapoints" {
  description = "Datapoints sobre el umbral (de cpu_high_periods) para aumentar."
  type        = number
}

variable "cpu_low_threshold" {
  description = "Umbral (%) de CPU promedio para reducir."
  type        = number
}

variable "cpu_low_periods" {
  description = "Periodos consecutivos de 60 s bajo el umbral para reducir."
  type        = number
}

variable "asg_events_enabled" {
  description = "Registrar eventos del ASG en CloudWatch Logs mediante EventBridge."
  type        = bool
}

variable "tags" {
  description = "Tags U3."
  type        = map(string)
}
