#!/usr/bin/env bash
# Resume la continuidad del reemplazo: version y build servidos, instancias y
# minimo de destinos saludables. No filtra fallos ni consultas incompletas.
#
# Uso: scripts/resumir_transicion_et.sh <http.csv> <asg.csv> [inicio_utc fin_utc]

set -u
HTTP="${1:?Uso: $0 http.csv asg.csv [inicio_utc fin_utc]}"
ASG="${2:?Uso: $0 http.csv asg.csv [inicio_utc fin_utc]}"
INI="${3:-0000}"; FIN="${4:-9999}"

bash "$(dirname "$0")/resumir_http_u3.sh" "$HTTP" "$INI" "$FIN"

echo
echo "Version y build servidos (respuestas, primera, ultima):"
tr -d '\r' < "$HTTP" | awk -F, -v ini="$INI" -v fin="$FIN" '
NR == 1 || $2 < ini || $2 > fin { next }
{ k = ($10 == "" ? "sin-version" : $10) " " ($11 == "" ? "-" : $11); c[k]++; if (!(k in p)) p[k] = $2; u[k] = $2 }
END { for (k in c) printf "  %s %d %s %s\n", k, c[k], p[k], u[k] }' | sort -k4

echo
tr -d '\r' < "$ASG" | awk -F, -v ini="$INI" -v fin="$FIN" '
NR == 1 || $1 < ini || $1 > fin { next }
{
  n++
  # Sin grupos o sin destinos = consulta fallida: se informa, no se cuenta como 0.
  if ($2 !~ /:[0-9]+:[0-9]+:[0-9]+/ || $6 !~ /^i-/) { inc++; next }
  if (min == "" || $4 < min) { min = $4; cuando = $1 }
  k = split($3, x, " "); if (k > max) max = k
}
END { printf "Consultas al proveedor: %d (incompletas: %d) | Minimo de destinos saludables: %s (%s) | Maximo de instancias en los ASG: %d\n", n, inc, min, cuando, max }'
