#!/usr/bin/env bash
# Verificacion independiente del pipeline U3 despues de `terraform apply`.
# El exito de apply NO basta: se consulta al proveedor y al endpoint.
#
# Uso: scripts/verificar_u3.sh <ASG> <TG-ARN> <endpoint> <version> <portal_enabled> <bucket> <prefijo> [build]

set -euo pipefail
ASG="$1"; TG="$2"; ENDPOINT="${3%/}"; VERSION="$4"; HABILITADO="$5"; BUCKET="$6"; PREFIJO="$7"; BUILD="${8:-}"
t() { date -u +%Y-%m-%dT%H:%M:%SZ; }

echo "== Bucket de coordinacion (debe existir y ser privado) =="
aws s3api get-public-access-block --bucket "$BUCKET" --query 'PublicAccessBlockConfiguration' --output text || echo "(consulta de bloqueo publico no autorizada en Learner Lab; declarada en el stack de CloudFormation)"
if aws s3api head-object --bucket "$BUCKET" --key "$PREFIJO/operator.json" > /dev/null 2>&1; then
  echo "Token del operador: PRESENTE en s3://$BUCKET/$PREFIJO/ (contenido no se muestra)"; TOKEN=1
else
  echo "Token del operador: AUSENTE en s3://$BUCKET/$PREFIJO/"; TOKEN=0
fi

echo "== ASG, politicas y alarmas =="
aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" \
  --query 'AutoScalingGroups[0].{deseada:DesiredCapacity,min:MinSize,max:MaxSize,salud:HealthCheckType,gracia:HealthCheckGracePeriod}' --output table
aws autoscaling describe-policies --auto-scaling-group-name "$ASG" \
  --query 'ScalingPolicies[].[PolicyName,PolicyType,Alarms[0].AlarmName]' --output table
aws cloudwatch describe-alarms --alarm-name-prefix "${ASG%%-asg*}-alarma" \
  --query 'MetricAlarms[].[AlarmName,StateValue,length(AlarmActions)]' --output table

if [ "$HABILITADO" != "true" ]; then
  [ "$TOKEN" = "1" ] || echo "Siguiente paso: cargar operator.json (fuera del pipeline) y pasar a portal_enabled = true."
  echo "OK etapa 1: apoyos creados, ASG sin capacidad. Hora UTC: $(t)"
  exit 0
fi
[ "$TOKEN" = "1" ] || { echo "ERROR: falta el token del operador; el Portal no puede iniciar."; exit 1; }

echo "== Esperando instancias InService/Healthy y destinos sanos (max 12 min) =="
for i in $(seq 1 36); do
  deseada="$(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" --query 'AutoScalingGroups[0].DesiredCapacity' --output text | tr -d '\r')"
  sanas="$(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" \
    --query "length(AutoScalingGroups[0].Instances[?LifecycleState=='InService' && HealthStatus=='Healthy'])" --output text | tr -d '\r')"
  sanos="$(aws elbv2 describe-target-health --target-group-arn "$TG" --query 'length(TargetHealthDescriptions[?TargetHealth.State==`healthy`])' --output text | tr -d '\r')"
  echo "$(t) deseada=$deseada asg_sanas=$sanas destinos_sanos=$sanos"
  [ "$deseada" -gt 0 ] && [ "$sanas" -eq "$deseada" ] && [ "$sanos" -eq "$deseada" ] && break
  sleep 20
done
aws elbv2 describe-target-health --target-group-arn "$TG" --query 'TargetHealthDescriptions[].[Target.Id,TargetHealth.State]' --output text
[ "$sanos" -eq "$deseada" ] || { echo "ERROR: destinos sanos insuficientes"; exit 1; }
ids="$(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" \
  --query 'AutoScalingGroups[0].Instances[?LifecycleState==`InService`].InstanceId' --output text | tr -d '\r')"

echo "== Comprobacion funcional /api/check por el endpoint (20 muestras) =="
malas=0
for i in $(seq 1 20); do
  r="$(curl -sS --max-time 5 -w ' HTTP=%{http_code}' "$ENDPOINT/api/check" || echo 'ERROR HTTP=000')"
  v="$(echo "$r" | grep -o '"app_version": "[^"]*"' | head -1 | cut -d'"' -f4)"
  id="$(echo "$r" | grep -o '"instanceId": "[^"]*"' | head -1 | cut -d'"' -f4)"
  b="$(echo "$r" | grep -o '"build": "[^"]*"' | head -1 | cut -d'"' -f4)"
  f="$(echo "$r" | grep -o '"functional": [a-z]*' | head -1 | cut -d' ' -f2)"
  code="${r##*HTTP=}"
  echo "  #$i $(t) HTTP=$code version=$v build=$b functional=$f instancia=$id"
  if [ "$code" != "200" ] || [ "$v" != "$VERSION" ] || [ "$f" != "true" ] || ! echo "$ids" | grep -qw "$id"; then malas=$((malas + 1)); fi
  if [ -n "$BUILD" ] && [ "$b" != "$BUILD" ]; then malas=$((malas + 1)); fi
  sleep 1
done
[ "$malas" -eq 0 ] || { echo "ERROR: $malas respuesta(s) no funcionales o de otra version/build/instancia"; exit 1; }
echo "OK base operativa: $deseada instancias sanas, $VERSION funcional. Hora UTC: $(t)"
