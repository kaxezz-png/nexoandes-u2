# Parametros U3 (versionados, sin secretos). Se cambian SOLO por commit + PR.
# Justificacion de cada valor: docs/plan_u3.md (E01/E02).

# ---- Portal U3 ----
app_version = "v3" # Portal U3, paquete docente 0.1.1
aws_ami_id  = ""   # vacio = ultima Ubuntu 24.04; fijarla despues del primer despliegue

# Etapa 1: false (bucket listo, ASG en 0). Cargar el token y pasar a true (etapa 2).
portal_enabled = false

# ---- Capacidad (limite del curso: 6 EC2 por cuenta, sumando regiones) ----
aws_instance_type    = "t3.micro" # 2 vCPU
aws_capacity_initial = 2
aws_capacity_min     = 2
aws_capacity_max     = 3
replacement_reserve  = 2 # 0 EC2 ajenas + max 3 + reserva 2 = 5 <= 6

# ---- Salud y remediacion ----
health_check_grace_period = 300 # bootstrap apt + pip ~3 min
instance_warmup           = 180
tg_health_interval        = 10
tg_unhealthy_threshold    = 2 # ~20 s para marcar no saludable

# ---- Politica de escalamiento (CPU promedio del ASG, 60 s) ----
cpu_high_threshold  = 25 # >= 25 % en 2 de 3 minutos -> +1
cpu_high_periods    = 3
cpu_high_datapoints = 2
cpu_low_threshold   = 12 # < 12 % durante 5 minutos -> -1
cpu_low_periods     = 5

# ---- Limites del generador del Portal ----
max_load_seconds = 300
max_cpu_percent  = 70
max_workers      = 2

# ---- Otros ----
coord_bucket_suffix = "7391"
asg_events_enabled  = true
azure_enabled       = false # definicion conservada; U3 no exige redesplegar Azure
