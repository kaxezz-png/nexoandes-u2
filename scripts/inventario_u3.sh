#!/usr/bin/env bash
# Inventario previo a cada ensayo y comprobacion de limpieza (E02, E08).
# Cuenta TODAS las EC2 no terminadas en las dos regiones soportadas
# (pending, running, stopping, stopped, shutting-down) y los ASG con
# capacidad deseada > 0. Limite del curso: 6 EC2 por cuenta.
#
# Uso: scripts/inventario_u3.sh [archivo.txt]

set -u
export TZ=UTC
OUT="${1:-evidencias/inventario_$(date -u +%Y%m%dT%H%M%SZ).txt}"
mkdir -p "$(dirname "$OUT")"
{
  echo "Inventario U3 - consulta UTC: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "Identidad: $(aws sts get-caller-identity --query Arn --output text | tr -d '\r' | sed 's/[0-9]\{12\}/************/')"
  total=0
  for r in us-east-1 us-west-2; do
    echo
    echo "== Region $r =="
    echo "-- EC2 no terminadas (id, estado, tipo, Name, fase) --"
    aws ec2 describe-instances --region "$r" \
      --filters "Name=instance-state-name,Values=pending,running,stopping,stopped,shutting-down" \
      --query 'Reservations[].Instances[].[InstanceId,State.Name,InstanceType,Tags[?Key==`Name`]|[0].Value,Tags[?Key==`fase`]|[0].Value]' \
      --output text | tr -d '\r'
    n=$(aws ec2 describe-instances --region "$r" \
      --filters "Name=instance-state-name,Values=pending,running,stopping,stopped,shutting-down" \
      --query 'length(Reservations[].Instances[])' --output text | tr -d '\r')
    echo "Total EC2 no terminadas en $r: $n"
    total=$((total + n))
    echo "-- ASG (nombre, deseada, min, max) --"
    aws autoscaling describe-auto-scaling-groups --region "$r" \
      --query 'AutoScalingGroups[].[AutoScalingGroupName,DesiredCapacity,MinSize,MaxSize]' --output text | tr -d '\r'
  done
  echo
  echo "TOTAL EC2 no terminadas (ambas regiones): $total de 6"
} | tee "$OUT"
