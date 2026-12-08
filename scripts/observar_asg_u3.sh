#!/usr/bin/env bash
# Observador de capacidad, salud y controlador U3: una consulta cada 15 s.
# Cada consulta corre en segundo plano (AWS CLI tarda en Windows) para no
# atrasar la cadencia. Fuente: APIs de AWS (no el Portal).
#
# Registra por consulta:
#   - ASG: deseada, min, max e instancias (id:estado:salud:zona)
#   - Target group: destinos (id:estado)
#   - Estado de las 3 alarmas U3
# Y en el .log: la ultima actividad de escalamiento (detalle JSON).
#
# Uso: scripts/observar_asg_u3.sh <ASG> <TG-ARN> evidencias/<ensayo>/asg
# Genera asg.csv y asg.log. Detener con Ctrl+C.

set -u
export TZ=UTC
ASG="${1:?Uso: $0 <ASG> <TG-ARN> [prefijo]}"
TG="${2:?Uso: $0 <ASG> <TG-ARN> [prefijo]}"
PREFIJO="${3:-evidencias/asg_$(date -u +%Y%m%dT%H%M%SZ)}"
INTERVALO=15
PFX_ALARMAS="${ASG%-asg}-alarma"

mkdir -p "$(dirname "$PREFIJO")"
CSV="$PREFIJO.csv"; LOG="$PREFIJO.log"; TMP="$PREFIJO.tmp"
mkdir -p "$TMP"
echo "consulta_utc,deseada,min,max,instancias(id:ciclo:salud:zona),destinos_sanos,destinos_total,destinos(id:estado),alarmas(nombre:estado)" > "$CSV"

cerrar() {
  echo; echo "Esperando consultas en curso..."; wait
  for f in $(ls "$TMP"/*.json 2>/dev/null | sort); do cat "$f" >> "$LOG"; done
  rm -rf "$TMP"
  echo "Fin (UTC): $(date -u +%Y-%m-%dT%H:%M:%SZ). Registro en $CSV y $LOG"; exit 0
}
trap cerrar INT TERM

limpiar() { tr -d '\r' | tr '\t\n' '  ' | sed 's/  */ /g; s/^ //; s/ $//'; }

consulta() {
  local utc="$1" d="$TMP/$1"
  aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" \
    --query 'AutoScalingGroups[0].[DesiredCapacity,MinSize,MaxSize]' --output text > "$d.cap" 2>&1 &
  aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" \
    --query 'AutoScalingGroups[0].Instances[].join(`:`, [InstanceId, LifecycleState, HealthStatus, AvailabilityZone])' \
    --output text > "$d.ins" 2>&1 &
  aws elbv2 describe-target-health --target-group-arn "$TG" \
    --query 'TargetHealthDescriptions[].join(`:`, [Target.Id, TargetHealth.State])' --output text > "$d.tg" 2>&1 &
  aws cloudwatch describe-alarms --alarm-name-prefix "$PFX_ALARMAS" \
    --query 'MetricAlarms[].join(`:`, [AlarmName, StateValue])' --output text > "$d.al" 2>&1 &
  {
    echo "=== $utc ==="
    aws autoscaling describe-scaling-activities --auto-scaling-group-name "$ASG" --max-items 3 \
      --query 'Activities[].{inicio:StartTime,fin:EndTime,estado:StatusCode,descripcion:Description,causa:Cause}' --output json
  } > "$d.json" 2>&1 &
  wait
  local cap ins tg al sanos total
  cap="$(limpiar < "$d.cap")"; ins="$(limpiar < "$d.ins")"; tg="$(limpiar < "$d.tg")"; al="$(limpiar < "$d.al" | sed "s/${PFX_ALARMAS}-//g")"
  sanos=$(echo "$tg" | grep -o ':healthy' | wc -l | tr -d ' ')
  total=$(echo "$tg" | wc -w | tr -d ' ')
  set -- $cap
  echo "$utc,${1:-?},${2:-?},${3:-?},$ins,$sanos,$total,$tg,$al" >> "$CSV"
  echo "  ${utc:11:8}Z deseada=${1:-?} min=${2:-?} max=${3:-?} sanos=$sanos/$total | $al"
  rm -f "$d.cap" "$d.ins" "$d.tg" "$d.al"
}

echo "Observando $ASG cada ${INTERVALO} s. Registro: $CSV. Ctrl+C para detener."
echo "Inicio (UTC): $(date -u +%Y-%m-%dT%H:%M:%SZ)"
inicio=$(date +%s); n=0
while true; do
  objetivo=$(( inicio + n * INTERVALO ))
  ahora=$(date +%s)
  [ "$objetivo" -gt "$ahora" ] && sleep $(( objetivo - ahora ))
  consulta "$(date -u +%Y-%m-%dT%H:%M:%SZ)" &
  n=$((n + 1))
done
