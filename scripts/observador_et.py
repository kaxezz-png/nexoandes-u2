#!/usr/bin/env python3
"""Observador independiente del Examen Transversal (corre en el PC del alumno).

Reemplaza a observar_http_u3.sh y observar_transicion_et.sh, que lanzaban
decenas de procesos por muestra y sobrecargaban el equipo. Conserva las mismas
condiciones declaradas en docs/plan_et.md y el mismo formato de registro:
  - HTTP: GET /api/check cada 2 s, timeout de 5 s, sin reintentos.
  - Proveedor: ASG, instancias, destinos y alarmas cada 15 s; actividades del
    ASG (incluidos grupos eliminados) cuando aparecen o cambian de estado.
Los fallos se conservan. No modifica nada en AWS: solo consultas.

Uso:  python scripts/observador_et.py <ventana>      (Ctrl+C para detener)
Crea: evidencias/et/<ventana>/http.csv, asg.csv y asg.log
Requiere boto3 y las credenciales del perfil por defecto.
"""
import csv
import json
import re
import socket
import sys
import threading
import time
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from pathlib import Path

import boto3
from botocore.config import Config

REGION = "us-east-1"
ALB = "na-u2-c50-a007-alb"
TG = "na-u2-c50-a007-tg"
ASG = "na-u3-c50-a007-asg"  # prefijo: sigue al grupo de partida y al nuevo
ALARMAS = ("na-u3-c50-a007-alarma", "TargetTracking-" + ASG)
CADA_HTTP, TIMEOUT, CADA_AWS = 2.0, 5.0, 15.0

fin = threading.Event()
candado = threading.Lock()
resumen = {"n": 0, "malas": 0, "version": "-", "aws": "esperando la primera consulta..."}
ABRIR = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def iso(epoch, ms=False):
    d = datetime.fromtimestamp(epoch, timezone.utc)
    return d.strftime("%Y-%m-%dT%H:%M:%S.") + f"{d.microsecond // 1000:03d}Z" if ms else d.strftime("%Y-%m-%dT%H:%M:%SZ")


def clientes():
    s = boto3.session.Session(region_name=REGION)  # relee credenciales renovadas
    c = Config(connect_timeout=5, read_timeout=10, retries={"max_attempts": 1})
    return {n: s.client(n, config=c) for n in ("autoscaling", "elbv2", "cloudwatch")}


# ---------------- Portal ----------------

def pedir(url):
    """Devuelve (codigo HTTP, rc, cuerpo). rc sigue a curl: 0 respuesta, 28 timeout, 7 sin conexion."""
    limite = time.monotonic() + TIMEOUT
    try:
        with ABRIR.open(url, timeout=TIMEOUT) as r:
            codigo, cuerpo = r.status, r.read()
    except urllib.error.HTTPError as e:  # 503 y otros: tambien son respuesta
        codigo = e.code
        try:
            cuerpo = e.read()
        except Exception:
            cuerpo = b""
    except Exception as e:
        causa = getattr(e, "reason", e)
        return "000", 28 if isinstance(causa, (socket.timeout, TimeoutError)) else 7, b""
    if time.monotonic() > limite:
        return "000", 28, b""
    return str(codigo), 0, cuerpo


class RegistroHTTP:
    """Escribe las muestras en orden de envio aunque respondan desordenadas."""

    def __init__(self, ruta):
        self.f = open(ruta, "x", newline="", encoding="utf-8")
        self.w = csv.writer(self.f, lineterminator="\n")
        self.w.writerow("seq,enviado_utc,enviado_epoch,http,duracion_s,curl_rc,instance_id,zona,ip_privada,"
                        "app_version,build,functional,alumno,curso,response_utc".split(","))
        self.espera, self.sigue = {}, 0

    def anotar(self, seq, fila, buena, version):
        with candado:
            self.espera[seq] = fila
            while self.sigue in self.espera:
                self.w.writerow(self.espera.pop(self.sigue))
                self.sigue += 1
            self.f.flush()
            resumen["n"] += 1
            resumen["malas"] += not buena
            if version:
                resumen["version"] = version


def muestra(seq, url, reg):
    enviado, t0 = time.time(), time.monotonic()
    codigo, rc, cuerpo = pedir(url)
    dur = time.monotonic() - t0
    try:
        d = json.loads(cuerpo)
        d = d if isinstance(d, dict) else {}
    except ValueError:
        d = {}
    i = d.get("identity") or {}
    fn = d.get("functional")
    fila = [seq, iso(enviado, True), f"{enviado:.3f}", codigo, f"{dur:.3f}", rc,
            i.get("instanceId", ""), i.get("availabilityZone", ""), i.get("privateIp", ""),
            d.get("app_version", ""), d.get("build", ""), "" if fn is None else str(fn).lower(),
            d.get("student", ""), d.get("course", ""), d.get("response_utc", "")]
    reg.anotar(seq, fila, codigo == "200" and fn is True, d.get("app_version", ""))


def ciclo_http(url, reg, grupo):
    inicio, seq = time.monotonic(), 0
    while not fin.wait(max(0.0, inicio + seq * CADA_HTTP - time.monotonic())):
        grupo.submit(muestra, seq, url, reg)
        seq += 1


# ---------------- Proveedor ----------------

def consultar(c, tg_arn):
    grupos = [g for p in c["autoscaling"].get_paginator("describe_auto_scaling_groups").paginate()
              for g in p["AutoScalingGroups"] if g["AutoScalingGroupName"].startswith(ASG)]
    cap = " ".join(f"{g['AutoScalingGroupName']}:{g['DesiredCapacity']}:{g['MinSize']}:{g['MaxSize']}" for g in grupos)
    ins = " ".join(":".join((i["InstanceId"], i["LifecycleState"], i["HealthStatus"], i["AvailabilityZone"],
                             i.get("LaunchTemplate", {}).get("Version", "-"))) for g in grupos for i in g["Instances"])
    des = [(t["Target"]["Id"], t["TargetHealth"]["State"])
           for t in c["elbv2"].describe_target_health(TargetGroupArn=tg_arn)["TargetHealthDescriptions"]]
    al = []
    for p in ALARMAS:
        for a in c["cloudwatch"].describe_alarms(AlarmNamePrefix=p)["MetricAlarms"]:
            n = re.sub(r"^TargetTracking-.*-Alarm(High|Low)-.*$", r"tt-\1", a["AlarmName"]).replace(ALARMAS[0] + "-", "")
            al.append(f"{n}:{a['StateValue']}")
    sanos = sum(e == "healthy" for _, e in des)
    return [cap, ins, sanos, len(des), " ".join(f"{i}:{e}" for i, e in des), " ".join(al)]


def ciclo_aws(c, tg_arn, carpeta):
    vistas, inicio, n = {}, time.monotonic(), 0
    with open(carpeta / "asg.csv", "x", newline="", encoding="utf-8") as f, \
         open(carpeta / "asg.log", "x", encoding="utf-8") as log:
        w = csv.writer(f, lineterminator="\n")
        w.writerow(["consulta_utc", "grupos(nombre:deseada:min:max)", "instancias(id:ciclo:salud:zona:plantilla)",
                    "destinos_sanos", "destinos_total", "destinos(id:estado)", "alarmas(nombre:estado)"])
        while not fin.wait(max(0.0, inicio + n * CADA_AWS - time.monotonic())):
            n = int((time.monotonic() - inicio) // CADA_AWS) + 1
            hora = iso(time.time())
            try:
                fila = consultar(c, tg_arn)
                w.writerow([hora] + fila)
                f.flush()
                resumen["aws"] = f"sanos={fila[2]}/{fila[3]} | {fila[0]} | {fila[5]}"
                acts = c["autoscaling"].describe_scaling_activities(IncludeDeletedGroups=True, MaxRecords=20)["Activities"]
                for a in reversed(acts):
                    if a["AutoScalingGroupName"].startswith(ASG) and vistas.get(a["ActivityId"]) != a["StatusCode"]:
                        vistas[a["ActivityId"]] = a["StatusCode"]
                        log.write(json.dumps({
                            "consulta_utc": hora, "grupo": a["AutoScalingGroupName"], "estado": a["StatusCode"],
                            "inicio": iso(a["StartTime"].timestamp()),
                            "fin": iso(a["EndTime"].timestamp()) if a.get("EndTime") else None,
                            "descripcion": a.get("Description"), "causa": a.get("Cause")}, ensure_ascii=False) + "\n")
                        log.flush()
            except Exception as e:  # se registra como consulta incompleta, no como 0
                msg = re.sub(r"\d{12}", "************", f"{type(e).__name__}: {e}")[:200]
                w.writerow([hora, "ERROR " + msg, "", "", "", "", ""])
                f.flush()
                resumen["aws"] = "ERROR DE CONSULTA: " + msg
                try:
                    c = clientes()
                except Exception:
                    pass


def main():
    if len(sys.argv) != 2 or not re.fullmatch(r"[a-z0-9_-]+", sys.argv[1]):
        sys.exit("Uso: python scripts/observador_et.py <ventana>   (ej. reemplazo, demanda, falla)")
    carpeta = Path("evidencias/et") / sys.argv[1]
    if not Path("scripts/observador_et.py").exists():
        sys.exit("Ejecuta el comando desde la carpeta del proyecto.")
    if any((carpeta / n).exists() for n in ("http.csv", "asg.csv", "asg.log")):
        sys.exit(f"Ya existe un registro en {carpeta}. Usa otro nombre de ventana para no mezclarlos.")
    try:
        c = clientes()
        url = "http://" + c["elbv2"].describe_load_balancers(Names=[ALB])["LoadBalancers"][0]["DNSName"] + "/api/check"
        tg_arn = c["elbv2"].describe_target_groups(Names=[TG])["TargetGroups"][0]["TargetGroupArn"]
    except Exception as e:
        sys.exit("No se pudo consultar AWS: " + re.sub(r"\d{12}", "************", str(e)))
    carpeta.mkdir(parents=True, exist_ok=True)
    if sys.platform == "win32":  # evita que el PC se suspenda durante la ventana
        import ctypes
        ctypes.windll.kernel32.SetThreadExecutionState(0x80000001)

    reg = RegistroHTTP(carpeta / "http.csv")
    print(f"Observando {url}\nRegistro en {carpeta} | inicio UTC {iso(time.time())} | Ctrl+C para detener", flush=True)
    grupo = ThreadPoolExecutor(max_workers=16)
    hilos = [threading.Thread(target=ciclo_http, args=(url, reg, grupo)),
             threading.Thread(target=ciclo_aws, args=(c, tg_arn, carpeta))]
    for h in hilos:
        h.start()
    try:
        while all(h.is_alive() for h in hilos):
            time.sleep(CADA_AWS)
            with candado:
                n, malas, v = resumen["n"], resumen["malas"], resumen["version"]
            print(f"{iso(time.time())[11:]} http={n} fallos={malas} version={v} | {resumen['aws']}", flush=True)
        print("ERROR: un registro se detuvo; avisa antes de continuar.")
    except KeyboardInterrupt:
        print("\nDeteniendo: esperando las consultas en curso...")
    fin.set()
    for h in hilos:
        h.join()
    grupo.shutdown(wait=True)
    reg.f.close()
    print(f"Fin UTC {iso(time.time())} | muestras {resumen['n']} | fallos {resumen['malas']}")


if __name__ == "__main__":
    main()
