#!/usr/bin/env bash
# Observador HTTP independiente U3 (corre en el PC del alumno, fuera de AWS).
# - GET a /api/check cada 2 s (programado contra el reloj, sin deriva).
# - Timeout de 5 s y SIN reintentos: cada peticion es una muestra independiente.
# - Registra hora UTC de envio, codigo HTTP, instancia que respondio, zona,
#   version, build y estado funcional. Los fallos se conservan.
#
# Uso (Git Bash):
#   scripts/observar_http_u3.sh http://<DNS-del-ALB> evidencias/<ensayo>/http.csv
# Detener con Ctrl+C.

set -u
export TZ=UTC

ENDPOINT="${1:?Uso: $0 http://<endpoint> [archivo.csv]}"
ENDPOINT="${ENDPOINT%/}"
OUT="${2:-evidencias/http_u3_$(date -u +%Y%m%dT%H%M%SZ).csv}"
INTERVALO=2
TIMEOUT=5

mkdir -p "$(dirname "$OUT")"
echo "seq,enviado_utc,enviado_epoch,http,duracion_s,curl_rc,instance_id,zona,ip_privada,app_version,build,functional,alumno,curso,response_utc" > "$OUT"

campo_txt() { grep -o "\"$1\": \"[^\"]*\"" "$2" 2>/dev/null | head -1 | cut -d'"' -f4; }
campo_raw() { grep -o "\"$1\": [^,}]*" "$2" 2>/dev/null | head -1 | sed 's/^[^:]*: *//'; }

muestra() {
  local seq="$1" enviado_utc="$2" enviado_epoch="$3"
  local body salida rc code dur
  body="$(mktemp)"
  salida="$(curl -sS --max-time "$TIMEOUT" -o "$body" -w '%{http_code} %{time_total}' "$ENDPOINT/api/check" 2>/dev/null)"
  rc=$?
  code="${salida%% *}"; dur="${salida##* }"
  [ -z "$code" ] && code="000"
  printf '%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s\n' \
    "$seq" "$enviado_utc" "$enviado_epoch" "$code" "$dur" "$rc" \
    "$(campo_txt instanceId "$body")" "$(campo_txt availabilityZone "$body")" "$(campo_txt privateIp "$body")" \
    "$(campo_txt app_version "$body")" "$(campo_txt build "$body")" "$(campo_raw functional "$body")" \
    "$(campo_txt student "$body")" "$(campo_txt course "$body")" "$(campo_txt response_utc "$body")" >> "$OUT"
  rm -f "$body"
}

terminar() {
  echo
  echo "Deteniendo: esperando las peticiones en curso (max ${TIMEOUT} s)..."
  wait
  echo "Fin del registro (UTC): $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "Registro completo en: $OUT ($(($(wc -l < "$OUT") - 1)) muestras)"
  exit 0
}
trap terminar INT TERM

echo "Observando $ENDPOINT/api/check cada ${INTERVALO} s (timeout ${TIMEOUT} s). Registro: $OUT"
echo "Inicio del registro (UTC): $(date -u +%Y-%m-%dT%H:%M:%SZ). Ctrl+C para detener."

inicio_us=${EPOCHREALTIME/[.,]/}
seq=0
while true; do
  objetivo_us=$(( inicio_us + seq * INTERVALO * 1000000 ))
  ahora_us=${EPOCHREALTIME/[.,]/}
  espera_us=$(( objetivo_us - ahora_us ))
  if [ "$espera_us" -gt 0 ]; then
    printf -v espera '%d.%06d' $((espera_us / 1000000)) $((espera_us % 1000000))
    sleep "$espera"
  fi
  e=${EPOCHREALTIME/[.,]/}
  printf -v enviado_utc '%(%Y-%m-%dT%H:%M:%S)T.%03dZ' $((e / 1000000)) $(((e % 1000000) / 1000))
  printf -v enviado_epoch '%d.%03d' $((e / 1000000)) $(((e % 1000000) / 1000))
  muestra "$seq" "$enviado_utc" "$enviado_epoch" &
  if [ $((seq % 15)) -eq 0 ]; then
    echo "  ${enviado_utc:11:8}Z muestra #$seq enviada"
  fi
  seq=$((seq + 1))
done
