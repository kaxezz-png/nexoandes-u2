#!/usr/bin/env bash
# Observador de proveedor del Examen Transversal: una consulta cada 15 s.
# A diferencia de observar_asg_u3.sh sigue a TODOS los ASG del Portal
# (prefijo comun), porque en el reemplazo blue-green coexisten el grupo de
# partida y el nuevo. Sirve tambien para los ensayos de demanda y falla.
#
# Registra: grupos (deseada/min/max), instancias (ciclo, salud, zona, version de
# plantilla), destinos del target group, alarmas y, en el .log, las ultimas
# actividades de escalamiento, incluidas las de grupos ya eliminados.
#
# Uso: scripts/observar_transicion_et.sh <prefijo-ASG> <TG-ARN> evidencias/et/<ventana>/asg
#   ej. prefijo-ASG: na-u3-c50-a007-asg
# Detener con Ctrl+C.

set -u
export TZ=UTC
PFX="${1:?Uso: $0 <prefijo-ASG> <TG-ARN> [salida]}"
TG="${2:?Uso: $0 <prefijo-ASG> <TG-ARN> [salida]}"
SALIDA="${3:-evidencias/et/asg_$(date -u +%Y%m%dT%H%M%SZ)}"
INTERVALO=15
BASE="${PFX%%-asg*}"

mkdir -p "$(dirname "$SALIDA")"
CSV="$SALIDA.csv"; LOG="$SALIDA.log"; TMP="$SALIDA.tmp"
mkdir -p "$TMP"
echo "consulta_utc,grupos(nombre:deseada:min:max),instancias(id:ciclo:salud:zona:plantilla),destinos_sanos,destinos_total,destinos(id:estado),alarmas(nombre:estado)" > "$CSV"

cerrar() {
  echo; echo "Esperando consultas en curso..."; wait
  for f in "$TMP"/*.json; do [ -e "$f" ] && cat "$f" >> "$LOG"; done
  rm -rf "$TMP"
  echo "Fin (UTC): $(date -u +%Y-%m-%dT%H:%M:%SZ). Registro en $CSV y $LOG"; exit 0
}
trap cerrar INT TERM

limpiar() { tr -d '\r' | tr '\t\n,' '   ' | sed 's/  */ /g; s/^ //; s/ $//'; }

consulta() {
  local utc="$1" d="$TMP/$1"
  aws autoscaling describe-auto-scaling-groups \
    --query "AutoScalingGroups[?starts_with(AutoScalingGroupName, '$PFX')].join(':', [AutoScalingGroupName, to_string(DesiredCapacity), to_string(MinSize), to_string(MaxSize)])" \
    --output text > "$d.cap" 2>&1 &
  aws autoscaling describe-auto-scaling-groups \
    --query "AutoScalingGroups[?starts_with(AutoScalingGroupName, '$PFX')].Instances[].join(':', [InstanceId, LifecycleState, HealthStatus, AvailabilityZone, LaunchTemplate.Version])" \
    --output text > "$d.ins" 2>&1 &
  aws elbv2 describe-target-health --target-group-arn "$TG" \
    --query "TargetHealthDescriptions[].join(':', [Target.Id, TargetHealth.State])" --output text > "$d.tg" 2>&1 &
  {
    aws cloudwatch describe-alarms --alarm-name-prefix "$BASE-alarma" \
      --query "MetricAlarms[].join(':', [AlarmName, StateValue])" --output text
    aws cloudwatch describe-alarms --alarm-name-prefix "TargetTracking-$PFX" \
      --query "MetricAlarms[].join(':', [AlarmName, StateValue])" --output text
  } > "$d.al" 2>&1 &
  {
    echo "=== $utc ==="
    aws autoscaling describe-scaling-activities --include-deleted-groups --max-items 8 \
      --query 'Activities[].{grupo:AutoScalingGroupName,inicio:StartTime,fin:EndTime,estado:StatusCode,descripcion:Description,causa:Cause}' --output json
  } > "$d.json" 2>&1 &
  wait
  local cap ins tg al sanos total
  cap="$(limpiar < "$d.cap")"; ins="$(limpiar < "$d.ins")"; tg="$(limpiar < "$d.tg")"
  al="$(limpiar < "$d.al" | sed -E "s/${BASE}-alarma-//g; s/TargetTracking-[^ ]*-Alarm(High|Low)-[0-9a-f-]+/tt-\1/g")"
  sanos=$(echo "$tg" | grep -o ':healthy' | wc -l | tr -d ' ')
  total=$(echo "$tg" | wc -w | tr -d ' ')
  echo "$utc,$cap,$ins,$sanos,$total,$tg,$al" >> "$CSV"
  echo "  ${utc:11:8}Z sanos=$sanos/$total | $cap | $al"
  rm -f "$d.cap" "$d.ins" "$d.tg" "$d.al"
}

echo "Observando ASG $PFX* cada ${INTERVALO} s. Registro: $CSV. Ctrl+C para detener."
echo "Inicio (UTC): $(date -u +%Y-%m-%dT%H:%M:%SZ)"
inicio=$(date +%s); n=0
while true; do
  objetivo=$(( inicio + n * INTERVALO ))
  ahora=$(date +%s)
  [ "$objetivo" -gt "$ahora" ] && sleep $(( objetivo - ahora ))
  consulta "$(date -u +%Y-%m-%dT%H:%M:%SZ)" &
  n=$((n + 1))
done
