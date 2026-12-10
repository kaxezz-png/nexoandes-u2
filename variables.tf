# ---------- Parametros comunes (identidad) ----------

variable "x" {
  description = "Numero asignado por el docente (1-254). Define redes y alumno aNNN."
  type        = number

  validation {
    condition     = var.x >= 1 && var.x <= 254 && floor(var.x) == var.x
    error_message = "x debe ser un entero entre 1 y 254."
  }
}

variable "course" {
  description = "Codigo de curso con formato cNN."
  type        = string

  validation {
    condition     = can(regex("^c[0-9]{2}$", var.course))
    error_message = "course debe tener el formato cNN (ej. c01)."
  }
}

variable "build_ref" {
  description = "Referencia real del codigo desplegado. El pipeline entrega el SHA del commit."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9._-]{4,80}$", var.build_ref))
    error_message = "build_ref: 4 a 80 caracteres (letras, numeros, punto, guion o guion bajo)."
  }
}

variable "app_version" {
  description = "Version funcional del Portal en AWS (U3: v3, paquete 0.1.2). Azure conserva v1."
  type        = string

  validation {
    condition     = can(regex("^v[0-9]+$", var.app_version))
    error_message = "app_version debe tener el formato vN."
  }
}

variable "allowed_http_cidrs" {
  description = "Origenes autorizados para HTTP 80 (ALB en AWS y NSG en Azure). El pipeline los entrega desde la variable ALLOWED_HTTP_CIDRS."
  type        = list(string)

  validation {
    condition     = length(var.allowed_http_cidrs) > 0 && !contains(var.allowed_http_cidrs, "0.0.0.0/0")
    error_message = "U3: el ALB con controles debe limitarse a origenes autorizados (no 0.0.0.0/0)."
  }
}

# ---------- AWS: contexto ----------

variable "aws_region" {
  description = "Region autorizada de AWS."
  type        = string
  default     = "us-east-1"

  validation {
    condition     = contains(["us-east-1", "us-west-2"], var.aws_region)
    error_message = "Regiones soportadas por el Portal U3: us-east-1 o us-west-2."
  }
}

variable "aws_instance_type" {
  description = "Tipo de instancia EC2 del Portal."
  type        = string
  default     = "t3.micro"
}

variable "aws_ami_id" {
  description = "AMI fija. Vacio = ultima Ubuntu 24.04 LTS x86_64 de Canonical."
  type        = string
  default     = ""
}

variable "aws_instance_profile" {
  description = "Perfil de instancia autorizado del Learner Lab."
  type        = string
  default     = "LabInstanceProfile"
}

# ---------- AWS: capacidad U3 ----------

variable "portal_enabled" {
  description = "false = etapa 1 (ASG en 0). true = etapa 2 (capacidad prevista, con bucket y token listos)."
  type        = bool
  default     = false
}

variable "aws_capacity_initial" {
  description = "Capacidad inicial del ASG."
  type        = number
  default     = 2
}

variable "aws_capacity_min" {
  description = "Capacidad minima admisible (una instancia por zona)."
  type        = number
  default     = 2

  validation {
    condition     = var.aws_capacity_min >= 2
    error_message = "Se requieren al menos 2 instancias para cubrir dos zonas y conservar servicio durante un reemplazo."
  }
}

variable "aws_capacity_max" {
  description = "Capacidad maxima del grupo."
  type        = number
  default     = 3

  # Para demostrar crecimiento: minima <= inicial < maxima.
  validation {
    condition     = var.aws_capacity_min <= var.aws_capacity_initial && var.aws_capacity_initial < var.aws_capacity_max
    error_message = "Se requiere minima <= inicial < maxima para poder demostrar crecimiento."
  }
}

variable "replacement_reserve" {
  description = "Posiciones EC2 reservadas para reemplazos y rebalanceos (1 a 3)."
  type        = number
  default     = 2

  validation {
    condition     = var.replacement_reserve >= 1 && var.replacement_reserve <= 3
    error_message = "replacement_reserve debe estar entre 1 y 3 (README del Portal U3)."
  }

  # Limite del curso: EC2 ajenas (0) + maximo del grupo + reserva <= 6.
  validation {
    condition     = var.aws_capacity_max + var.replacement_reserve <= 6
    error_message = "Maximo del ASG + reserva supera el limite de 6 EC2 del curso."
  }
}

variable "health_check_grace_period" {
  description = "Gracia (s) desde InService antes de evaluar la salud ELB."
  type        = number
  default     = 300
}

variable "instance_warmup" {
  description = "Calentamiento (s) de instancias nuevas."
  type        = number
  default     = 180
}

variable "tg_health_interval" {
  description = "Intervalo (s) del health check del target group."
  type        = number
  default     = 10
}

variable "tg_unhealthy_threshold" {
  description = "Chequeos fallidos consecutivos para marcar no saludable."
  type        = number
  default     = 2
}

# ---------- AWS: politica de escalamiento ----------

variable "cpu_high_threshold" {
  description = "Umbral (%) de CPU promedio del ASG para aumentar."
  type        = number
  default     = 25

  validation {
    condition     = var.cpu_high_threshold > 0 && var.cpu_high_threshold < 100
    error_message = "cpu_high_threshold debe estar entre 0 y 100."
  }
}

variable "cpu_high_periods" {
  description = "Periodos de 60 s evaluados para aumentar."
  type        = number
  default     = 3
}

variable "cpu_high_datapoints" {
  description = "Datapoints sobre el umbral requeridos para aumentar."
  type        = number
  default     = 2

  validation {
    condition     = var.cpu_high_datapoints >= 1 && var.cpu_high_datapoints <= var.cpu_high_periods
    error_message = "cpu_high_datapoints debe estar entre 1 y cpu_high_periods."
  }
}

variable "cpu_low_threshold" {
  description = "Umbral (%) de CPU promedio del ASG para reducir."
  type        = number
  default     = 12

  validation {
    condition     = var.cpu_low_threshold < var.cpu_high_threshold
    error_message = "El umbral de reduccion debe ser menor que el de aumento (evita oscilacion)."
  }
}

variable "cpu_low_periods" {
  description = "Periodos consecutivos de 60 s bajo el umbral para reducir."
  type        = number
  default     = 5
}

# ---------- AWS: Portal U3 ----------

variable "coord_bucket_suffix" {
  description = "Sufijo para que el nombre del bucket de coordinacion sea unico global."
  type        = string
  default     = "7391"
}

variable "max_load_seconds" {
  description = "Techo de duracion de una activacion de carga (5-300 s)."
  type        = number
  default     = 300

  validation {
    condition     = var.max_load_seconds >= 5 && var.max_load_seconds <= 300
    error_message = "max_load_seconds debe estar entre 5 y 300."
  }
}

variable "max_cpu_percent" {
  description = "Techo de ocupacion nominal por proceso CPU (10-70)."
  type        = number
  default     = 70

  validation {
    condition     = var.max_cpu_percent >= 10 && var.max_cpu_percent <= 70
    error_message = "max_cpu_percent debe estar entre 10 y 70."
  }
}

variable "max_workers" {
  description = "Procesos CPU maximos (1-2)."
  type        = number
  default     = 2

  validation {
    condition     = var.max_workers >= 1 && var.max_workers <= 2
    error_message = "max_workers debe ser 1 o 2."
  }
}

variable "asg_events_enabled" {
  description = "Registrar eventos del ASG en CloudWatch Logs (EventBridge) para el panel."
  type        = bool
  default     = true
}

# ---------- Azure (heredado U2) ----------

variable "azure_enabled" {
  description = "Desplegar el contexto Azure heredado. U3 no exige redesplegarlo."
  type        = bool
  default     = false
}

variable "azure_location" {
  description = "Ubicacion autorizada de Azure."
  type        = string
  default     = "eastus"
}

variable "azure_vm_size" {
  description = "Tamano de la VM Linux."
  type        = string
  default     = "Standard_B1s"
}

variable "azure_admin_username" {
  description = "Usuario administrativo que exige la plataforma (no se abre SSH)."
  type        = string
  default     = "nexoadmin"
}

variable "azure_admin_ssh_public_key" {
  description = "Clave PUBLICA SSH exigida por Azure (solo si azure_enabled). La privada nunca sale del PC del alumno."
  type        = string
  default     = ""

  validation {
    condition     = !var.azure_enabled || length(var.azure_admin_ssh_public_key) > 0
    error_message = "Con azure_enabled = true se requiere la clave publica SSH."
  }
}
