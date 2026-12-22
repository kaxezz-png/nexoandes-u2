# Parametros U3 + Examen Transversal (versionados, sin secretos). Se cambian SOLO por commit + PR.
# Justificacion de cada valor: docs/plan_et.md (E01).

# ---- Portal U3 ----
app_version = "et" # Examen, paquete docente ET 1.0.0. Retorno: "v3" (paquete U3 0.1.2)

# Revision 2: el primer intento fallo por permisos del venv (docs/bitacora_et.md).
asg_revision = 2

aws_ami_id = "" # vacio = ultima Ubuntu 24.04; fijarla despues del primer despliegue

# Etapa 1: false (bucket listo, ASG en 0). Cargar el token y pasar a true (etapa 2).
portal_enabled = true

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

# ---- Politica de escalamiento (target tracking) ----
cpu_target = 40 # CPU media del ASG (%), periodo de 60 s; lo fija el requerimiento

# ---- Limites del generador del Portal ----
max_load_seconds = 600
max_cpu_percent  = 90
max_workers      = 2

# ---- Otros ----
coord_bucket_suffix = "7391"
asg_events_enabled  = true
azure_enabled       = false # definicion heredada de U2 conservada; el examen opera solo en AWS
