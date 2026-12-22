#!/usr/bin/env bash
# Exporta, despues de un ensayo, las fuentes del proveedor para la ventana
# declarada (E05/E06). No modifica nada en AWS: solo consultas.
#
#   - Metricas CloudWatch por minuto: CPU del ASG (promedio y maximo),
#     capacidad deseada/en servicio, destinos sanos/no sanos.
#   - Historial de las alarmas propias y de las que crea target tracking (cambios de estado y acciones).
#   - Actividades del ASG (lanzamientos, terminaciones, causas).
#   - Eventos del ASG en CloudWatch Logs (EventBridge).
#   - Eventos UTC del Portal en S3 para ese ensayo (sin token).
#
# Uso:
#   scripts/exportar_ensayo_u3.sh <carpeta> <inicio_utc> <fin_utc> <ASG> <TG-ARN> <bucket> <prefijo> [trial_id]
#   <carpeta> es el nombre de la carpeta en evidencias/ (p. ej. demanda o falla);
#   [trial_id] es el ID que muestra el Portal (por defecto, el mismo <carpeta>).
# Ejemplo:
#   scripts/exportar_ensayo_u3.sh 20261210T010203Z-ab12 2026-12-10T01:00:00Z 2026-12-10T01:40:00Z \
#     na-u3-c50-a007-asg arn:aws:elasticloadbalancing:... na-u3-c50-a007-coord-7391 na-u3-c50-a007/control

set -u
export TZ=UTC
# Git Bash convierte argumentos que empiezan con / en rutas de Windows
# (/aws/events/... -> C:/Program Files/Git/aws/events/...). Se desactiva.
export MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*'
ID="${1:?id_ensayo}"; INI="${2:?inicio_utc}"; FIN="${3:?fin_utc}"
ASG="${4:?ASG}"; TG="${5:?TG-ARN}"; BUCKET="${6:?bucket}"; PREFIJO="${7:?prefijo}"
DIR="evidencias/${ID}/proveedor"
mkdir -p "$DIR"
PFX="${ASG%%-asg*}" # sirve para el ASG base (-asg) y los versionados (-asg-et)

TG_SUF="${TG#*:targetgroup/}"; TG_SUF="targetgroup/${TG_SUF}"
LB_ARN="$(aws elbv2 describe-target-groups --target-group-arns "$TG" --query 'TargetGroups[0].LoadBalancerArns[0]' --output text | tr -d '\r')"
LB_SUF="${LB_ARN#*:loadbalancer/}"

metrica() { # archivo namespace nombre estadistica dimensiones...
  local f="$1" ns="$2" m="$3" st="$4"; shift 4
  aws cloudwatch get-metric-statistics --namespace "$ns" --metric-name "$m" \
    --dimensions "$@" --start-time "$INI" --end-time "$FIN" --period 60 --statistics "$st" \
    --query "sort_by(Datapoints,&Timestamp)[].[Timestamp,$st,Unit]" --output text | tr -d '\r' > "$DIR/$f"
  echo "  $f: $(wc -l < "$DIR/$f" | tr -d ' ') muestras"
}

echo "Exportando ventana $INI -> $FIN del ensayo $ID"
echo "Consulta realizada (UTC): $(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$DIR/LEEME.txt"
{
  echo "Ensayo: $ID"; echo "Ventana: $INI -> $FIN"; echo "ASG: $ASG"; echo "TG: $TG_SUF"; echo "ALB: $LB_SUF"
  echo "Periodo de metricas: 60 s. Un minuto sin fila = ausencia de datos (no es 0)."
} >> "$DIR/LEEME.txt"

metrica cpu_promedio.txt AWS/EC2 CPUUtilization Average Name=AutoScalingGroupName,Value="$ASG"
metrica cpu_maxima.txt   AWS/EC2 CPUUtilization Maximum Name=AutoScalingGroupName,Value="$ASG"
metrica capacidad_deseada.txt    AWS/AutoScaling GroupDesiredCapacity    Maximum Name=AutoScalingGroupName,Value="$ASG"
metrica capacidad_en_servicio.txt AWS/AutoScaling GroupInServiceInstances Minimum Name=AutoScalingGroupName,Value="$ASG"
metrica destinos_sanos.txt    AWS/ApplicationELB HealthyHostCount   Minimum Name=TargetGroup,Value="$TG_SUF" Name=LoadBalancer,Value="$LB_SUF"
metrica destinos_no_sanos.txt AWS/ApplicationELB UnHealthyHostCount Maximum Name=TargetGroup,Value="$TG_SUF" Name=LoadBalancer,Value="$LB_SUF"

alarmas="$( { aws cloudwatch describe-alarms --alarm-name-prefix "${PFX}-alarma-" --query 'MetricAlarms[].AlarmName' --output text
  aws cloudwatch describe-alarms --alarm-name-prefix "TargetTracking-${ASG}-Alarm" --query 'MetricAlarms[].AlarmName' --output text; } | tr -d '\r' | tr '\t' '\n' )"
# Definicion completa (umbral, periodo, estadistica) de las alarmas de la politica.
aws cloudwatch describe-alarms --alarm-name-prefix "TargetTracking-${ASG}-Alarm" \
  --query 'MetricAlarms[].{nombre:AlarmName,metrica:MetricName,estadistica:Statistic,periodo:Period,periodos:EvaluationPeriods,umbral:Threshold,comparacion:ComparisonOperator,estado:StateValue}' \
  --output json | tr -d '\r' > "$DIR/alarmas_target_tracking.json"
aws autoscaling describe-policies --auto-scaling-group-name "$ASG" --output json | tr -d '\r' | sed -E 's/:[0-9]{12}:/:************:/g' > "$DIR/politicas.json"
for n in $alarmas; do
  case "$n" in
    *AlarmHigh*) a="tt-alta" ;;
    *AlarmLow*) a="tt-baja" ;;
    *) a="${n#"${PFX}-alarma-"}" ;;
  esac
  aws cloudwatch describe-alarm-history --alarm-name "$n" \
    --start-date "$INI" --end-date "$FIN" --max-records 100 \
    --query 'AlarmHistoryItems[].[Timestamp,HistoryItemType,HistorySummary]' --output text | tr -d '\r' | sed -E 's/:[0-9]{12}:/:************:/g' | sort > "$DIR/alarma_${a}.txt"
  echo "  alarma_${a}.txt: $(wc -l < "$DIR/alarma_${a}.txt" | tr -d ' ') registros"
done

aws autoscaling describe-scaling-activities --auto-scaling-group-name "$ASG" --max-items 50 \
  --query 'Activities[].{inicio:StartTime,fin:EndTime,estado:StatusCode,descripcion:Description,causa:Cause}' \
  --output json | tr -d '\r' > "$DIR/actividades_asg.json"
echo "  actividades_asg.json"

ms_ini=$(( $(date -u -d "$INI" +%s) * 1000 )); ms_fin=$(( $(date -u -d "$FIN" +%s) * 1000 ))
aws logs filter-log-events --log-group-name "/aws/events/${PFX}-asg-eventos" \
  --start-time "$ms_ini" --end-time "$ms_fin" --query 'events[].message' --output json 2>&1 | tr -d '\r' | sed -E 's/([:"])[0-9]{12}([:"\\])/\1************\2/g' > "$DIR/eventos_asg_eventbridge.json"
echo "  eventos_asg_eventbridge.json"

TRIAL="${8:-$ID}"
mkdir -p "evidencias/${ID}/portal_eventos"
aws s3 cp "s3://${BUCKET}/${PREFIJO}/events/${TRIAL}/" "evidencias/${ID}/portal_eventos/" --recursive --only-show-errors
# El cierre por duracion (solo cargas) queda en done/<trial_id>.json
aws s3 cp "s3://${BUCKET}/${PREFIJO}/done/${TRIAL}.json" "evidencias/${ID}/portal_eventos/cierre.json" --only-show-errors 2>/dev/null || true
echo "  portal_eventos/: $(ls "evidencias/${ID}/portal_eventos" | wc -l | tr -d ' ') archivos"
echo "Listo: evidencias/${ID}/ (revisa que no haya tokens ni IDs de cuenta antes de publicar)"
