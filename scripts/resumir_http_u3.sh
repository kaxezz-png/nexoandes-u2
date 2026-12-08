#!/usr/bin/env bash
# Resume un registro de observar_http_u3.sh (apoyo para E05/E06/E07).
# No filtra nada: cuenta y lista todos los fallos.
#   - muestras, HTTP 200 funcionales, fallos (no 200, timeouts, functional=false)
#   - brechas: diferencia entre envios consecutivos > 3 s
#   - instancias que respondieron: primera y ultima hora, cantidad de respuestas
#
# Uso: scripts/resumir_http_u3.sh evidencias/<ensayo>/http.csv [inicio_utc fin_utc]

set -u
CSV="${1:?Uso: $0 archivo.csv [inicio_utc fin_utc]}"
INI="${2:-0000}"; FIN="${3:-9999}"
tr -d '\r' < "$CSV" | awk -F, -v ini="$INI" -v fin="$FIN" '
NR == 1 { next }
$2 < ini || $2 > fin { next }
{
  n++
  ok = ($4 == "200" && $12 == "true")
  if (ok) buenos++; else { malos++; fallos[malos] = $2 " HTTP=" $4 " rc=" $6 " instancia=" ($7 == "" ? "-" : $7) " functional=" ($12 == "" ? "-" : $12) }
  if (prev != "" && $3 - prev > 3) { gaps++; brechas[gaps] = sprintf("%s (%.1f s)", $2, $3 - prev) }
  prev = $3
  if ($7 != "") { c[$7]++; if (!($7 in pri)) pri[$7] = $2; ult[$7] = $2; z[$7] = $8 }
}
END {
  printf "Muestras: %d | HTTP 200 funcionales: %d | Fallos: %d | Brechas > 3 s: %d\n", n, buenos, malos, gaps
  print "\nInstancias que respondieron (id, zona, respuestas, primera, ultima):"
  for (i in c) printf "  %s %s %d %s %s\n", i, z[i], c[i], pri[i], ult[i]
  if (malos) { print "\nFallos (todos):"; for (i = 1; i <= malos; i++) print "  " fallos[i] }
  if (gaps) { print "\nBrechas:"; for (i = 1; i <= gaps; i++) print "  " brechas[i] }
}'
