variable "name_prefix" {
  description = "Prefijo heredado na-u2-cNN-aNNN (recursos de red y balanceo de U2)."
  type        = string
}

variable "u3_prefix" {
  description = "Prefijo na-u3-cNN-aNNN para los recursos nuevos de U3."
  type        = string
}

variable "x" {
  description = "Numero X del alumno (define 10.X.0.0/16)."
  type        = number
}

variable "student" {
  description = "Identificador aNNN."
  type        = string
}

variable "course" {
  description = "Codigo de curso cNN."
  type        = string
}

variable "app_version" {
  description = "Version funcional del Portal."
  type        = string
}

variable "build_ref" {
  description = "Referencia del commit desplegado."
  type        = string
}

variable "portal_template_path" {
  description = "Ruta de la plantilla del paquete docente (U3 o ET, sin modificar)."
  type        = string
}

variable "instance_profile_name" {
  description = "Perfil de instancia autorizado del Learner Lab."
  type        = string
}

variable "instance_type" {
  description = "Tipo de instancia EC2."
  type        = string
}

variable "ami_id" {
  description = "AMI fija; vacio = ultima Ubuntu 24.04 LTS x86_64 de Canonical."
  type        = string
  default     = ""
}

variable "allowed_http_cidrs" {
  description = "Origenes autorizados para HTTP 80 hacia el ALB."
  type        = list(string)
}

variable "tags" {
  description = "Tags comunes (proyecto, alumno, curso, proveedor). La fase la agrega el modulo."
  type        = map(string)
}

# ---- Capacidad ----

variable "portal_enabled" {
  description = "false = etapa 1 (ASG en 0, se preparan bucket y token). true = etapa 2 (capacidad prevista)."
  type        = bool
}

variable "asg_name" {
  description = "Nombre del ASG, con la version como sufijo (tambien lo recibe el Portal)."
  type        = string
}

variable "capacity_initial" {
  description = "Capacidad inicial (deseada al crear/habilitar)."
  type        = number
}

variable "capacity_min" {
  description = "Capacidad minima admisible."
  type        = number
}

variable "capacity_max" {
  description = "Capacidad maxima del grupo."
  type        = number
}

variable "health_check_grace_period" {
  description = "Gracia (s) desde InService antes de evaluar la salud ELB."
  type        = number
}

variable "instance_warmup" {
  description = "Calentamiento (s) de instancias nuevas antes de contar en las metricas de escalamiento."
  type        = number
}

variable "tg_health_interval" {
  description = "Intervalo (s) del health check del target group."
  type        = number
}

variable "tg_unhealthy_threshold" {
  description = "Chequeos fallidos consecutivos para marcar un destino no saludable."
  type        = number
}

# ---- Parametros del Portal U3 ----

variable "coord_bucket" {
  description = "Bucket S3 privado de coordinacion."
  type        = string
}

variable "coord_prefix" {
  description = "Prefijo de control comun a todos los backends."
  type        = string
}

variable "replacement_reserve" {
  description = "Posiciones EC2 reservadas para reemplazos/rebalanceos."
  type        = number
}

variable "max_load_seconds" {
  description = "Techo de duracion de una activacion de carga."
  type        = number
}

variable "max_cpu_percent" {
  description = "Techo de ocupacion nominal por proceso CPU."
  type        = number
}

variable "max_workers" {
  description = "Procesos CPU maximos."
  type        = number
}
