#!/usr/bin/env python3
"""Contingencia del reemplazo a `et` (docs/plan_et.md, seccion 5).

  python scripts/contingencia_et.py diagnosticar   solo lectura: estado del servicio en una EC2 `et` via SSM
  python scripts/contingencia_et.py contener       ASG `et` a 0/0/0; no toca el ASG de partida (v3)
  python scripts/contingencia_et.py orden          simula en local (sin AWS) el reintento con este Terraform

Los resultados quedan en evidencias/et/reemplazo/.
"""
import re
import subprocess
import sys
import tempfile
import time
from datetime import datetime, timezone
from pathlib import Path

REGION, FALLIDO, PARTIDA = "us-east-1", "na-u3-c50-a007-asg-et", "na-u3-c50-a007-asg"
DIR = Path("evidencias/et/reemplazo")

CONSULTAS = r"""
echo "== Fecha UTC =="; date -u +%Y-%m-%dT%H:%M:%SZ
echo "== cloud-init =="; cloud-init status 2>&1 | head -3
echo "== Servicio =="; systemctl status nexoandes-et.service --no-pager -l 2>&1 | head -14
echo "== Journal =="; journalctl -u nexoandes-et.service --no-pager -n 14 2>&1
echo "== Permisos del venv =="; stat -c '%A %U:%G %n' /opt/nexoandes /opt/nexoandes/venv /opt/nexoandes/venv/bin 2>&1
echo "== Puede el usuario nexoandes ejecutar Python? =="
runuser -u nexoandes -- /opt/nexoandes/venv/bin/python -c 'print("SI")' 2>&1 || echo "NO"
"""


def utc():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def limpio(t):
    return re.sub(r"\d{12}", "************", t)


def cliente(n):
    import boto3
    return boto3.session.Session(region_name=REGION).client(n)


def grupo(nombre):
    g = cliente("autoscaling").describe_auto_scaling_groups(AutoScalingGroupNames=[nombre])["AutoScalingGroups"]
    return g[0] if g else None


def diagnosticar():
    ssm, ec2, limite, hechas = cliente("ssm"), cliente("ec2"), time.time() + 600, set()
    DIR.mkdir(parents=True, exist_ok=True)
    while time.time() < limite:
        g = grupo(FALLIDO)
        ids = [i["InstanceId"] for i in g["Instances"] if i["LifecycleState"] in ("Pending", "InService")] if g else []
        ids = [i for i in ids if i not in hechas]
        if ids:
            res = ec2.describe_instances(InstanceIds=ids)["Reservations"]
            edad = {i["InstanceId"]: (datetime.now(timezone.utc) - i["LaunchTime"]).total_seconds()
                    for r in res for i in r["Instances"] if i["State"]["Name"] == "running"}
            en_linea = {x["InstanceId"] for x in ssm.describe_instance_information()["InstanceInformationList"]
                        if x["PingStatus"] == "Online"}
            listas = [i for i, e in sorted(edad.items(), key=lambda p: p[1]) if e > 120 and i in en_linea]
            print(f"{utc()} instancias et: " + (", ".join(f"{i} ({int(e)} s)" for i, e in edad.items()) or "ninguna"), flush=True)
            for i in listas:
                hechas.add(i)
                cmd = ssm.send_command(InstanceIds=[i], DocumentName="AWS-RunShellScript",
                                       Parameters={"commands": [CONSULTAS]})["Command"]["CommandId"]
                for _ in range(20):
                    time.sleep(3)
                    try:
                        r = ssm.get_command_invocation(CommandId=cmd, InstanceId=i)
                    except ssm.exceptions.InvocationDoesNotExist:
                        continue
                    if r["Status"] not in ("Pending", "InProgress", "Delayed"):
                        break
                else:
                    continue
                texto = limpio(f"Instancia: {i}\nConsulta UTC: {utc()} (SSM, solo lectura)\n{r['StandardOutputContent']}{r['StandardErrorContent']}")
                if "could not be found" in texto:  # el arranque aun no crea el servicio
                    hechas.discard(i)
                    print("  el arranque todavia no termina; se reintenta", flush=True)
                    continue
                (DIR / "diagnostico.txt").write_text(texto, encoding="utf-8")
                print("\n" + texto + f"\nGuardado en {DIR / 'diagnostico.txt'}")
                return
        else:
            print(f"{utc()} sin instancias et disponibles; esperando...", flush=True)
        time.sleep(15)
    print("No se pudo leer ninguna instancia en 10 minutos. Continua con: contener")


def contener():
    p = grupo(PARTIDA)
    sanas = [i for i in p["Instances"] if i["LifecycleState"] == "InService" and i["HealthStatus"] == "Healthy"] if p else []
    if len(sanas) < 2:
        sys.exit("ALTO: el ASG de partida no tiene 2 instancias sanas. No se cambio nada.")
    if not grupo(FALLIDO):
        sys.exit("El ASG et no existe; nada que contener.")
    lineas = [f"{utc()} ASG de partida {PARTIDA}: {len(sanas)} sanas, no se modifica",
              f"{utc()} Contencion: {FALLIDO} pasa a min 0, max 0, deseada 0"]
    cliente("autoscaling").update_auto_scaling_group(AutoScalingGroupName=FALLIDO, MinSize=0, MaxSize=0, DesiredCapacity=0)
    print("\n".join(lineas), flush=True)
    for _ in range(40):
        n = len(grupo(FALLIDO)["Instances"])
        print(f"{utc()} instancias et restantes: {n}", flush=True)
        if n == 0:
            lineas.append(f"{utc()} {FALLIDO} sin instancias")
            break
        time.sleep(15)
    DIR.mkdir(parents=True, exist_ok=True)
    (DIR / "contencion.txt").write_text("\n".join(lineas) + "\n", encoding="utf-8")
    print("Contencion terminada." if n == 0 else "Aun quedan instancias; repite el comando en unos minutos.")


SIMULACION = r"""
variable "n" { type = string }
variable "orden" { type = string }
resource "terraform_data" "asg" {
  triggers_replace = [var.n]
  lifecycle { create_before_destroy = true }
  provisioner "local-exec" { command = var.orden }
}
"""


def orden():
    # Sin comillas: cmd de Windows no interpreta bien las que escapa Terraform.
    lento = ("python" if sys.platform == "win32" else "python3") + " espera.py"
    with tempfile.TemporaryDirectory() as d:
        Path(d, "espera.py").write_text("import time\ntime.sleep(3)\n", encoding="utf-8")
        Path(d, "main.tf").write_text(SIMULACION, encoding="utf-8")

        def tf(*a):
            return subprocess.run(["terraform", *a, "-no-color"], cwd=d, capture_output=True, text=True, encoding="utf-8", errors="replace")
        print(tf("version").stdout.splitlines()[0])
        tf("init", "-input=false")
        for n, cmd in (("v3", lento), ("et", "exit 1"), ("r2", lento)):
            Path(d, "terraform.tfvars.json").write_text(__import__("json").dumps({"n": n, "orden": cmd}), encoding="utf-8")
            r = tf("apply", "-auto-approve", "-input=false")
            if (r.returncode == 0) != (n != "et"):
                sys.exit(f"Simulacion no concluyente en {n}:\n{r.stdout[-800:]}{r.stderr[-800:]}")
        pasos = [l for l in r.stdout.splitlines() if re.search(r"Creating\.\.\.|Creation complete|Destroying\.\.\.", l)]
    print("\n".join(pasos))
    creado = next(i for i, l in enumerate(pasos) if "Creation complete" in l)
    borrados = [i for i, l in enumerate(pasos) if "Destroying" in l]
    ok = len(borrados) == 2 and min(borrados) > creado
    print("RESULTADO: " + ("OK, el reintento crea el grupo nuevo ANTES de eliminar los anteriores." if ok
                           else "NO SEGURO: eliminaria antes de crear. No continuar."))


if __name__ == "__main__":
    ops = {"diagnosticar": diagnosticar, "contener": contener, "orden": orden}
    if len(sys.argv) != 2 or sys.argv[1] not in ops:
        sys.exit(__doc__)
    if not Path("scripts/contingencia_et.py").exists():
        sys.exit("Ejecuta el comando desde la carpeta del proyecto.")
    ops[sys.argv[1]]()
