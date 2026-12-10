#!/bin/bash
# NexoAndes U3 - version 0.1.2. Ubuntu Server 24.04 LTS x86_64.
# Terraform templatefile: una sola entrada no secreta, portal_config_b64.
set -euo pipefail
umask 027
export DEBIAN_FRONTEND=noninteractive
retry_install() {
    local attempt
    for attempt in 1 2 3; do
        if "$@"; then
            return 0
        fi
        if [ "$attempt" -lt 3 ]; then
            printf 'Preparacion: intento %s fallido; reintento en 5 segundos.\n' "$attempt" >&2
            sleep 5
        fi
    done
    printf 'Preparacion interrumpida: no se completaron las dependencias. Revisar cloud-init.\n' >&2
    return 1
}
retry_install apt-get -o Acquire::Retries=3 -o APT::Update::Error-Mode=any update -qq
retry_install apt-get -o DPkg::Lock::Timeout=120 -o Acquire::Retries=3 install -y --no-install-recommends python3 python3-venv ca-certificates
id nexoandes >/dev/null 2>&1 || useradd --system --home /opt/nexoandes --shell /usr/sbin/nologin nexoandes
install -d -m 0750 -o root -g nexoandes /opt/nexoandes /etc/nexoandes
install -d -m 0750 -o nexoandes -g nexoandes /var/lib/nexoandes
cat >/etc/nexoandes/config.b64 <<'CONFIG_B64'
${portal_config_b64}
CONFIG_B64
python3 - <<'CONFIG_PY'
import base64, json, pathlib
p = pathlib.Path('/etc/nexoandes/config.b64')
data = json.loads(base64.b64decode(p.read_text().strip(), validate=True))
pathlib.Path('/etc/nexoandes/config.json').write_text(json.dumps(data), encoding='utf-8')
p.unlink()
CONFIG_PY
chmod 0640 /etc/nexoandes/config.json
chown root:nexoandes /etc/nexoandes/config.json
python3 -m venv /opt/nexoandes/venv
# Dependencia fijada para reproducibilidad.
retry_install /opt/nexoandes/venv/bin/pip install --disable-pip-version-check --timeout 20 --retries 3 'boto3==1.43.123'
# El venv se crea como root con umask 027. Permitir al servicio recorrerlo
# sin abrir /opt/nexoandes ni la configuracion a otros usuarios.
chgrp -R nexoandes /opt/nexoandes/venv
chmod -R g+rX /opt/nexoandes/venv
cat >/opt/nexoandes/portal.py <<'PORTAL_PY'
"""Portal didactico U3. Nunca modifica EC2, ASG, ELB ni CloudWatch."""
import concurrent.futures
import datetime as dt
import hashlib
import hmac
import json
import logging
import multiprocessing
import os
from pathlib import Path
import re
import secrets
import signal
import socket
import threading
import time
import urllib.request
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

VERSION = '0.1.2'
ALLOWED_REGIONS = ('us-east-1', 'us-west-2')
LOG = logging.getLogger('nexoandes')


def utc():
    return dt.datetime.now(dt.timezone.utc).isoformat(timespec='seconds')


class Refused(Exception):
    pass


def integer(value, low, high, name):
    if isinstance(value, bool) or not isinstance(value, int) or not low <= value <= high:
        raise Refused(name + ': valor entero fuera del rango autorizado')
    return value


def validate_config(c):
    for key in ('student', 'course', 'build', 'app_version', 'asg_name', 'target_group_arn',
                'coord_bucket', 'coord_prefix', 'aws_region', 'account_id'):
        if not isinstance(c.get(key), str) or not c[key].strip():
            raise Refused('Configuracion incompleta: ' + key)
    if c['aws_region'] not in ALLOWED_REGIONS or not re.fullmatch(r'\d{12}', c['account_id']):
        raise Refused('Region o cuenta no autorizada')
    if not re.fullmatch(r'[a-z0-9][a-z0-9/_-]{2,100}', c['coord_prefix']):
        raise Refused('Prefijo S3 invalido; use un prefijo exclusivo de la cuenta y alumno')
    integer(c.get('x'), 1, 254, 'X')
    integer(c.get('max_load_seconds'), 5, 300, 'Duracion maxima')
    integer(c.get('max_cpu_percent'), 10, 70, 'Intensidad maxima')
    integer(c.get('max_workers'), 1, 2, 'Procesos maximos')
    integer(c.get('replacement_reserve'), 1, 3, 'Reserva transitoria')
    if c.get('instance_limit') != 6:
        raise Refused('Esta revision utiliza el limite docente de seis')
    return c


def metadata():
    # Sin proxies y sin IMDSv1. Fallar no se convierte en identidad ficticia.
    op = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    req = urllib.request.Request('http://169.254.169.254/latest/api/token', method='PUT',
                                 headers={'X-aws-ec2-metadata-token-ttl-seconds': '300'})
    token = op.open(req, timeout=2).read().decode()
    req = urllib.request.Request('http://169.254.169.254/latest/dynamic/instance-identity/document',
                                 headers={'X-aws-ec2-metadata-token': token})
    d = json.loads(op.open(req, timeout=2).read())
    return {k: d[k] for k in ('instanceId', 'privateIp', 'availabilityZone', 'region', 'accountId')}


def error_code(exc):
    return str(getattr(exc, 'response', {}).get('Error', {}).get('Code', ''))


class AWS:
    def __init__(self, config):
        import boto3
        from botocore.config import Config
        self.c = config
        self.session = boto3.Session(region_name=config['aws_region'])
        self.opts = Config(connect_timeout=3, read_timeout=5, retries={'max_attempts': 1})
        self.s3 = self.client('s3')
        # Verificar API condicional al iniciar, no durante la primera prueba.
        for operation, field in [('DeleteObject', 'IfMatch'), ('PutObject', 'IfNoneMatch')]:
            if field not in self.s3.meta.service_model.operation_model(operation).input_shape.members:
                raise Refused('SDK sin soporte de bloqueo condicional')

    def client(self, name, region=None):
        return self.session.client(name, region_name=region or self.c['aws_region'], config=self.opts)

    def key(self, suffix):
        return self.c['coord_prefix'].rstrip('/') + '/' + suffix

    def get(self, suffix):
        try:
            r = self.s3.get_object(Bucket=self.c['coord_bucket'], Key=self.key(suffix),
                                   ExpectedBucketOwner=self.c['account_id'])
            return json.loads(r['Body'].read()), r['ETag']
        except Exception as exc:
            if error_code(exc) in ('NoSuchKey', '404'):
                return None, None
            raise

    def put(self, suffix, data, **condition):
        return self.s3.put_object(Bucket=self.c['coord_bucket'], Key=self.key(suffix),
                                  ExpectedBucketOwner=self.c['account_id'],
                                  Body=json.dumps(data).encode(), ContentType='application/json',
                                  ServerSideEncryption='AES256', **condition)

    def claim(self, trial):
        try:
            return self.put('active.json', trial, IfNoneMatch='*')['ETag']
        except Exception as exc:
            if error_code(exc) in ('PreconditionFailed', 'ConditionalRequestConflict', '412', '409'):
                raise Refused('Ya existe un ensayo abierto. Consulte su estado y cierre verificado.')
            raise

    def release(self, etag):
        self.s3.delete_object(Bucket=self.c['coord_bucket'], Key=self.key('active.json'),
                              ExpectedBucketOwner=self.c['account_id'], IfMatch=etag)

    def event(self, trial, kind, extra=None):
        data = {'at_utc': utc(), 'trial_id': trial['trial_id'], 'kind': kind,
                'instance_id': trial['instance_id'], 'build': self.c['build'], **(extra or {})}
        self.put('events/' + trial['trial_id'] + '/' + str(time.time_ns()) + '-' +
                 secrets.token_hex(3) + '.json', data, IfNoneMatch='*')
        LOG.info(json.dumps(data))

    def snapshot(self):
        instances, groups = [], []
        for region in ALLOWED_REGIONS:
            ec2 = self.client('ec2', region)
            for page in ec2.get_paginator('describe_instances').paginate():
                for res in page['Reservations']:
                    for i in res['Instances']:
                        if i['State']['Name'] != 'terminated':
                            instances.append({'id': i['InstanceId'], 'state': i['State']['Name'],
                                              'region': region, 'type': i['InstanceType']})
            ag = self.client('autoscaling', region)
            for page in ag.get_paginator('describe_auto_scaling_groups').paginate():
                for g in page['AutoScalingGroups']:
                    if region == self.c['aws_region'] and g['AutoScalingGroupName'] == self.c['asg_name']:
                        groups.append(g)
                    elif g['DesiredCapacity'] > 0:
                        raise Refused('Existe otro ASG con capacidad deseada: revisar coordinacion de cuenta')
        if len(groups) != 1:
            raise Refused('No se encontro el ASG configurado')
        g = groups[0]
        if self.c['target_group_arn'] not in g.get('TargetGroupARNs', []):
            raise Refused('El Target Group configurado no esta asociado al ASG')
        if g.get('DesiredCapacityType', 'units') != 'units' or g.get('MixedInstancesPolicy') or g.get('WarmPoolSize', 0):
            raise Refused('Esta revision requiere ASG homogeneo sin pesos ni warm pool')
        health = self.client('elbv2').describe_target_health(
            TargetGroupArn=self.c['target_group_arn'])['TargetHealthDescriptions']
        # Valor individual real de CloudWatch; no se presenta como promedio de la politica.
        cpu = []
        cw = self.client('cloudwatch')
        now = dt.datetime.now(dt.timezone.utc)
        for inst in g['Instances']:
            pts = cw.get_metric_statistics(Namespace='AWS/EC2', MetricName='CPUUtilization',
                Dimensions=[{'Name': 'InstanceId', 'Value': inst['InstanceId']}],
                StartTime=now-dt.timedelta(minutes=12), EndTime=now,
                Period=60, Statistics=['Average'])['Datapoints']
            point = max(pts, key=lambda p: p['Timestamp']) if pts else None
            cpu.append({'instance_id': inst['InstanceId'], 'average_percent': point['Average'] if point else None,
                        'sample_utc': point['Timestamp'].isoformat() if point else None})
        return {'observed_utc': utc(), 'source': 'AWS APIs EC2/ASG/ELB; CloudWatch AWS/EC2',
                'account_inventory': instances, 'count_conservative': len(instances),
                'group': {'name': g['AutoScalingGroupName'], 'min': g['MinSize'], 'max': g['MaxSize'],
                          'desired': g['DesiredCapacity'], 'health_check_type': g['HealthCheckType'],
                          'grace_seconds': g['HealthCheckGracePeriod'], 'instances': g['Instances']},
                'targets': health, 'cpu_per_instance': cpu}


def check_capacity(c, snap, own_id, mode):
    g = snap['group']
    group_ids = {i['InstanceId'] for i in g['instances']}
    if own_id not in group_ids:
        raise Refused('La instancia receptora no pertenece al ASG autorizado')
    if len(group_ids) != g['desired']:
        raise Refused('El numero de miembros no coincide con la capacidad deseada')
    if mode == 'fault' and len(group_ids) < 2:
        raise Refused('Se requieren al menos dos miembros antes de iniciar la falla')
    others = sum(i['id'] not in group_ids for i in snap['account_inventory'])
    if snap['count_conservative'] + c['replacement_reserve'] > 6:
        raise Refused('No existe reserva de capacidad dentro de seis')
    if others + g['max'] + c['replacement_reserve'] > 6:
        raise Refused('Maximo ASG + EC2 ajenas + reserva supera seis')
    if any(i['LifecycleState'] != 'InService' or i['HealthStatus'] != 'Healthy' for i in g['instances']):
        raise Refused('El grupo no esta en condicion inicial estable')
    healthy = {t['Target']['Id'] for t in snap['targets'] if t['TargetHealth']['State'] == 'healthy'}
    if not group_ids or not group_ids.issubset(healthy):
        raise Refused('Faltan destinos saludables en el grupo')
    if mode == 'load' and g['desired'] >= g['max']:
        raise Refused('No hay margen para demostrar crecimiento')
    if mode == 'fault' and g['health_check_type'] != 'ELB':
        raise Refused('La referencia de falla requiere salud ELB habilitada en ASG')


def cpu_worker(stop, duty):
    # Procesos separados: evita el GIL. Un ciclo de 100 ms limita la ocupacion.
    data = b'NexoAndes U3'
    while not stop.is_set():
        start = time.monotonic()
        while time.monotonic() - start < duty / 1000 and not stop.is_set():
            data = hashlib.sha256(data).digest()
        stop.wait(max(0, .1 - (time.monotonic() - start)))


def operator_token(aws, attempts=4, delay=5):
    # Reintentos acotados; una lectura fallida nunca autoriza los controles.
    for attempt in range(attempts):
        try:
            token, _ = aws.get('operator.json')
            if not token or not isinstance(token.get('token'), str) or len(token['token']) < 32:
                raise Refused('Falta token de operador de al menos 32 caracteres en S3 privado')
            return token['token']
        except Exception as exc:
            LOG.warning('Token privado no disponible: intento %s/%s (%s)',
                        attempt + 1, attempts, type(exc).__name__)
            if attempt + 1 == attempts:
                raise Refused('No se pudo cargar el token privado; revisar preparacion, prefijo y permisos') from None
            time.sleep(delay)


class Portal:
    def __init__(self, c, identity, aws, state_dir):
        self.c, self.identity, self.aws = validate_config(c), identity, aws
        if identity['accountId'] != c['account_id'] or identity['region'] != c['aws_region']:
            raise Refused('Metadata no coincide con cuenta y region configuradas')
        self.state = Path(state_dir)
        self.state.mkdir(parents=True, exist_ok=True)
        self.mutex = threading.Lock()
        self.pool = concurrent.futures.ThreadPoolExecutor(max_workers=1)
        self.running, self.cache, self.cache_error = False, None, 'Esperando consulta AWS'
        self.stop_event = threading.Event()
        self.token = operator_token(aws)

    def unhealthy(self):
        return (self.state / 'fault.json').exists()

    def functional_check(self):
        # Funcion local, sin consultar S3 ni presentar el panel como prueba de AWS.
        return {'application': 'NexoAndes', 'phase': 'U3', 'provider': 'AWS', 'package_version': VERSION,
                'app_version': self.c['app_version'], 'build': self.c['build'],
                'student': self.c['student'], 'course': self.c['course'], 'x': self.c['x'],
                'identity': self.identity, 'hostname': socket.gethostname(), 'response_utc': utc(),
                'functional': not self.unhealthy()}

    def status(self):
        lease, coordination_error = None, None
        try:
            lease, _ = self.aws.get('active.json')
        except Exception as exc:
            coordination_error = 'Coordinacion S3 no disponible: ' + type(exc).__name__
        return {**self.functional_check(), 'trial': lease, 'coordination_error': coordination_error,
                'snapshot': self.cache, 'snapshot_error': self.cache_error,
                'limits': {k: self.c[k] for k in ('instance_limit', 'replacement_reserve',
                    'max_load_seconds', 'max_cpu_percent', 'max_workers')}}

    def refresh(self):
        while not self.stop_event.is_set():
            try:
                self.cache = self.aws.snapshot()
                self.cache_error = None
            except Exception as exc:
                self.cache_error = 'Consulta no disponible; no iniciar ensayos: ' + type(exc).__name__
                LOG.warning(self.cache_error)
            self.stop_event.wait(30)

    def start(self, data, mode):
        if mode not in ('load', 'fault'):
            raise Refused('Tipo de ensayo invalido')
        if data.get('expected_instance') != self.identity['instanceId']:
            raise Refused('La confirmacion llego a otro backend. No se ejecuto la accion; consulte y confirme nuevamente.')
        if data.get('preflight_confirmed') is not True:
            raise Refused('Debe confirmar inventario, cuota, presupuesto y tiempo de sesion')
        if self.unhealthy():
            raise Refused('La candidata esta afectada por una falla; no iniciar otra prueba')
        if mode == 'fault' and data.get('confirmation') != 'FALLA ' + self.identity['instanceId']:
            raise Refused('Confirmacion de falla incorrecta')
        duration, duty, workers = 0, 0, 0
        if mode == 'load':
            duration = integer(data.get('seconds'), 5, self.c['max_load_seconds'], 'Duracion')
            duty = integer(data.get('cpu_percent'), 10, self.c['max_cpu_percent'], 'Intensidad')
            workers = integer(data.get('workers'), 1, min(self.c['max_workers'], os.cpu_count() or 1), 'Procesos')
        snap = self.aws.snapshot()  # Consulta fresca; no autorizar con cache ni datos ausentes.
        check_capacity(self.c, snap, self.identity['instanceId'], mode)
        self.cache, self.cache_error = snap, None
        if mode == 'fault':
            # LaunchTime es anterior a InService: NO sirve para acreditar fin de gracia.
            # El operador acredita la espera con registros antes de confirmar.
            if data.get('grace_confirmed') is not True:
                raise Refused('Confirme con registros que la instancia supero la gracia desde InService')
        trial = {'trial_id': str(uuid.uuid4()), 'mode': mode, 'instance_id': self.identity['instanceId'],
                 'started_utc': utc(), 'duration_seconds': duration, 'duty_percent_per_worker': duty,
                 'workers': workers, 'build': self.c['build']}
        with self.mutex:
            if self.running:
                raise Refused('Prueba local activa')
            self.aws.claim(trial)
            try:
                self.aws.event(trial, 'trial_started', {'inventory_count': snap['count_conservative']})
                if mode == 'fault':
                    self.aws.event(trial, 'fault_armed', {'condition': 'HTTP 503 en /health y /api/check'})
                    injected = utc()
                    (self.state / 'fault.json').write_text(json.dumps({**trial, 'injected_utc': injected}))
                    LOG.warning('Falla local activada trial=%s instance=%s', trial['trial_id'], trial['instance_id'])
                    self.aws.event(trial, 'fault_injected', {'injected_utc': injected,
                        'condition': 'HTTP 503 en /health y /api/check'})
                else:
                    self.running = True
                    self.pool.submit(self.load, trial)
            except Exception:
                # Mantener bloqueo si la evidencia/inicio falla: revision independiente antes de cerrar.
                self.running = False
                raise
        return trial

    def load(self, trial):
        stop, deadline = None, None
        children = []
        reason = 'duration_elapsed'
        try:
            ctx = multiprocessing.get_context('spawn')
            stop = ctx.Event()
            # Temporizador independiente de las consultas AWS: si una llamada tarda,
            # los procesos CPU reciben igualmente la orden de finalizar.
            deadline = threading.Timer(trial['duration_seconds'], stop.set)
            deadline.daemon = True
            deadline.start()
            for _ in range(trial['workers']):
                p = ctx.Process(target=cpu_worker, args=(stop, trial['duty_percent_per_worker']))
                p.start()
                children.append(p)
            end = time.monotonic() + trial['duration_seconds']
            while not stop.is_set() and time.monotonic() < end and not self.stop_event.wait(min(2, max(0, end-time.monotonic()))):
                if any(p.exitcode is not None for p in children):
                    reason = 'worker_exited_early'
                    break
                request, _ = self.aws.get('stop/' + trial['trial_id'] + '.json')
                if request:
                    reason = 'operator_stop'
                    break
                # Verificar lease y capacidad cada ciclo de control. Error => parar carga.
                active, _ = self.aws.get('active.json')
                if not active or active['trial_id'] != trial['trial_id']:
                    reason = 'lease_changed'
                    break
                if self.cache_error or not self.cache or self.cache['count_conservative'] >= 6:
                    reason = 'inventory_unavailable_or_limit'
                    break
            if self.stop_event.is_set():
                reason = 'service_stopping'
        except Exception as exc:
            reason = 'control_error_' + type(exc).__name__
        finally:
            if deadline is not None:
                deadline.cancel()
            if stop is not None:
                stop.set()
            for p in children:
                p.join(2)
                if p.is_alive():
                    p.terminate()
                    p.join(2)
            try:
                self.aws.event(trial, 'load_stopped', {'reason': reason})
                self.aws.put('done/' + trial['trial_id'] + '.json', {'at_utc': utc(), 'reason': reason}, IfNoneMatch='*')
            except Exception:
                LOG.exception('No se pudo registrar fin; conservar journal y bloqueo')
            self.running = False
        # No liberar ensayo: todavia deben observarse reduccion y estabilizacion.

    def stop_load(self, data):
        trial, _ = self.aws.get('active.json')
        if not trial or trial['mode'] != 'load' or data.get('trial_id') != trial['trial_id']:
            raise Refused('No coincide con el ensayo de carga abierto')
        key = 'stop/' + trial['trial_id'] + '.json'
        if self.aws.get('done/' + trial['trial_id'] + '.json')[0]:
            return {'requested': False, 'already_stopped': True, 'trial_id': trial['trial_id'],
                    'note': 'Carga finalizada; comprobar reduccion y cerrar tras verificar'}
        already_requested = False
        try:
            self.aws.put(key, {'at_utc': utc()}, IfNoneMatch='*')
        except Exception as exc:
            if error_code(exc) not in ('PreconditionFailed', '412', 'ConditionalRequestConflict', '409'):
                raise
            if not self.aws.get(key)[0]:
                raise Refused('Solicitud concurrente sin confirmar; consultar el ensayo antes de repetir') from None
            already_requested = True
        return {'requested': True, 'already_requested': already_requested, 'trial_id': trial['trial_id'],
                'note': 'Esperar registro load_stopped'}

    def close_trial(self, data):
        trial, etag = self.aws.get('active.json')
        if not trial or data.get('trial_id') != trial['trial_id'] or data.get('confirmation') != 'CIERRE VERIFICADO':
            raise Refused('ID o confirmacion de cierre incorrectos')
        if trial['mode'] == 'load' and not self.aws.get('done/' + trial['trial_id'] + '.json')[0]:
            raise Refused('La carga no tiene fin registrado; detener y verificar antes de cerrar')
        snap = self.aws.snapshot()
        group = snap['group']
        healthy = {t['Target']['Id'] for t in snap['targets'] if t['TargetHealth']['State'] == 'healthy'}
        ids = {i['InstanceId'] for i in group['instances'] if i['LifecycleState'] == 'InService' and i['HealthStatus'] == 'Healthy'}
        if group['desired'] < max(1, group['min']) or len(ids) != group['desired'] or not ids.issubset(healthy) or snap['count_conservative'] > 6:
            raise Refused('Capacidad o salud sin estabilizar')
        if trial['mode'] == 'fault':
            old_id = trial['instance_id']
            if (any(i['InstanceId'] == old_id for i in group['instances']) or
                    any(t['Target']['Id'] == old_id for t in snap['targets'])):
                raise Refused('La instancia fallada aun figura en ASG o Target Group; espere el retiro completo')
        self.aws.event(trial, 'operator_closed_after_independent_verification',
                       {'note': 'Declaracion del operador; no sustituye pruebas HTTP ni evento del controlador'})
        self.aws.release(etag)
        return {'closed': True, 'trial_id': trial['trial_id']}


HTML = r'''<!doctype html><html lang="es"><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>NexoAndes U3</title><style>
:root{font-family:system-ui;color:#17374b;background:#f1f5f9}body{max-width:1150px;margin:auto;padding:26px}
header{background:#12384b;color:white;padding:25px;border-radius:18px;border-top:5px solid #d3ad58}
section{background:white;border:1px solid #dce6ee;border-radius:15px;padding:20px;margin:18px 0;box-shadow:0 5px 15px #17374b08}
.grid{display:grid;grid-template-columns:1fr 1fr;gap:18px}.tag{background:#d2f5ef;color:#12665c;padding:6px 12px;border-radius:30px}
button{padding:12px 18px;border:0;border-radius:8px;background:#6941ce;color:white;cursor:pointer;margin:8px 5px 0 0}
.danger{background:#c14e29}.stop{background:#425b70}input{padding:10px;border:1px solid #aabcca;border-radius:7px;max-width:95%}
label{display:block;margin:10px 0}pre{white-space:pre-wrap;overflow-wrap:anywhere;background:#122c3c;color:#dbf6ee;padding:15px;border-radius:8px}
#message{white-space:pre-wrap;padding:12px;border-left:4px solid #d3ad58}small{color:#536979}@media(max-width:800px){.grid{display:block}}
</style><header><span class="tag">AWS · U3</span><h1>Portal Operacional NexoAndes</h1><p>Monitoreo · Demanda controlada · Falla y recuperacion</p></header>
<section><h2>Identidad de esta respuesta</h2><div id="identity">Consultando...</div><p><small>El backend puede cambiar entre solicitudes al ALB. Cada accion comprueba nuevamente su identidad.</small></p></section>
<section><h2>Autorizar controles</h2><label>Token de operador del laboratorio <input id="token" type="password" autocomplete="off"></label>
<small>Token de la aplicacion; nunca introduzcas access keys ni credenciales AWS. Se conserva solo en memoria de esta pagina.</small>
<label><input id="preflight" type="checkbox"> He comprobado cuenta, inventario total, reserva, cuota vCPU, presupuesto y tiempo restante de sesion.</label></section>
<div class="grid"><section><h2>Generar carga</h2><p>Ocupacion acotada de procesos CPU en una instancia. No crea EC2.</p>
<label>Duracion en segundos <input id="seconds" type="number" min="5" value="30"></label>
<label>Intensidad por proceso (%) <input id="duty" type="number" min="10" value="40"></label>
<label>Procesos CPU <input id="workers" type="number" min="1" value="1"></label>
<button id="load">Generar carga</button><button id="stop" class="stop">Detener carga</button></section>
<section><h2>Iniciar falla controlada</h2><p>La instancia seleccionada devolvera HTTP 503 en /health y /api/check. El Portal no la repara.</p>
<label><input id="grace" type="checkbox"> He verificado el fin de gracia desde InService y la salud inicial.</label>
<button id="fault" class="danger">Iniciar falla controlada</button><p><small>Confirmacion obligatoria del ID. Si llega a otra instancia, se rechaza.</small></p></section></div>
<section><h2>Ensayo compartido</h2><pre id="trial">Sin consulta</pre><button id="close" class="stop">Cerrar ensayo tras verificar</button>
<p><small>El cierre libera el bloqueo; no ejecuta recuperacion ni acredita por si solo el resultado.</small></p></section>
<section><h2>Consulta operacional</h2><p>Inventario y salud: API AWS. CPU: muestras individuales CloudWatch, periodo de 60 s; no son el promedio de la politica. Sin datos no significa cero.</p><pre id="cloud"></pre></section>
<section><h2>Resultado de la solicitud</h2><div id="message">Esperando accion.</div></section>
<script>
let state=null;const el=id=>document.getElementById(id);
async function refresh(){state=null;try{const r=await fetch('/api/status',{cache:'no-store'});if(!r.ok)throw new Error('HTTP '+r.status);const next=await r.json();if(!next.identity||!next.limits)throw new Error('Respuesta incompleta');state=next;
el('identity').textContent=state.student+' · '+state.course+' · X='+state.x+' · '+state.identity.instanceId+' · '+state.identity.availabilityZone+' · IP '+state.identity.privateIp+' · Version '+state.app_version+' · Build '+state.build+' · '+state.response_utc;
el('trial').textContent=state.coordination_error||JSON.stringify(state.trial,null,2);el('cloud').textContent=JSON.stringify({error:state.snapshot_error,coordination_error:state.coordination_error,data:state.snapshot},null,2);
el('seconds').max=state.limits.max_load_seconds;el('duty').max=state.limits.max_cpu_percent;el('workers').max=state.limits.max_workers;
return !state.coordination_error;}catch(e){state=null;el('identity').textContent='Identidad no disponible';el('trial').textContent='Consultar nuevamente antes de actuar';el('message').textContent='Consulta no disponible: '+e.message;return false;}}
async function post(path,data){try{const r=await fetch(path,{method:'POST',headers:{'Content-Type':'application/json','X-Operator-Token':el('token').value},body:JSON.stringify(data)});const j=await r.json();el('message').textContent=JSON.stringify(j,null,2);await refresh();}catch(e){el('message').textContent='Sin confirmacion de resultado. Consultar ensayo antes de repetir: '+e.message}}
el('load').onclick=async()=>{if(!await refresh())return;const id=state.identity.instanceId;
if(confirm('Iniciar carga en '+id+' durante '+el('seconds').value+' s, intensidad '+el('duty').value+'%, procesos '+el('workers').value+'?'))
post('/api/load',{expected_instance:id,preflight_confirmed:el('preflight').checked,seconds:Number(el('seconds').value),cpu_percent:Number(el('duty').value),workers:Number(el('workers').value)});};
el('fault').onclick=async()=>{if(!await refresh())return;const id=state.identity.instanceId;const answer=prompt('Para afectar '+id+' escribe FALLA '+id);
if(answer!==null)post('/api/fault',{expected_instance:id,confirmation:answer,preflight_confirmed:el('preflight').checked,grace_confirmed:el('grace').checked});};
el('stop').onclick=()=>{if(state&&state.trial)post('/api/stop',{trial_id:state.trial.trial_id});};
el('close').onclick=()=>{if(!state||!state.trial)return;const answer=prompt('Tras comprobar controlador, capacidad, version y funcion de forma independiente, escribe CIERRE VERIFICADO');if(answer!==null)post('/api/close',{trial_id:state.trial.trial_id,confirmation:answer});};
refresh();setInterval(refresh,15000);
</script></html>'''


def make_handler(portal):
    class Handler(BaseHTTPRequestHandler):
        server_version = 'NexoAndesU3'

        def setup(self):
            super().setup()
            self.connection.settimeout(8)

        def reply(self, code, data, html=False):
            raw = data.encode() if html else json.dumps(data, default=str).encode()
            self.send_response(code)
            self.send_header('Content-Type', 'text/html; charset=utf-8' if html else 'application/json; charset=utf-8')
            self.send_header('Content-Length', str(len(raw)))
            self.send_header('Cache-Control', 'no-store')
            self.send_header('X-Content-Type-Options', 'nosniff')
            self.send_header('Referrer-Policy', 'no-referrer')
            self.send_header('Content-Security-Policy', "default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'")
            self.end_headers()
            self.wfile.write(raw)

        def do_GET(self):
            try:
                if self.path == '/':
                    self.reply(200, HTML, True)
                elif self.path == '/health':
                    self.reply(503 if portal.unhealthy() else 200,
                               {'health': 'failed' if portal.unhealthy() else 'ok',
                                'instance_id': portal.identity['instanceId'], 'at_utc': utc()})
                elif self.path == '/api/check':
                    result = portal.functional_check()
                    self.reply(200 if result['functional'] else 503, result)
                elif self.path == '/api/status':
                    self.reply(200, portal.status())
                else:
                    self.reply(404, {'error': 'Ruta no disponible'})
            except Exception as exc:
                LOG.warning('GET no disponible: %s', type(exc).__name__)
                self.reply(503, {'error': 'Consulta no disponible; no iniciar pruebas', 'at_utc': utc()})

        def do_POST(self):
            if not hmac.compare_digest(self.headers.get('X-Operator-Token', ''), portal.token):
                self.reply(403, {'error': 'Token de operador incorrecto'})
                return
            # No CORS ni autenticacion por cookies. Origen remoto no autorizado.
            origin = self.headers.get('Origin')
            if origin and origin not in ('http://' + self.headers.get('Host', ''), 'https://' + self.headers.get('Host', '')):
                self.reply(403, {'error': 'Origen no permitido'})
                return
            try:
                length = int(self.headers.get('Content-Length', '0'))
                if not 0 < length <= 4096:
                    raise Refused('Solicitud demasiado grande o vacia')
                data = json.loads(self.rfile.read(length))
                if not isinstance(data, dict):
                    raise Refused('Se requiere objeto JSON')
                if self.path == '/api/load':
                    result = portal.start(data, 'load')
                elif self.path == '/api/fault':
                    result = portal.start(data, 'fault')
                elif self.path == '/api/stop':
                    result = portal.stop_load(data)
                elif self.path == '/api/close':
                    result = portal.close_trial(data)
                else:
                    self.reply(404, {'error': 'Ruta no disponible'})
                    return
                self.reply(200, result)
            except (Refused, ValueError, TypeError) as exc:
                self.reply(409, {'error': str(exc), 'at_utc': utc()})
            except Exception as exc:
                LOG.exception('Accion rechazada o no confirmada')
                self.reply(503, {'error': 'AWS/control no disponible; consultar ensayo antes de repetir',
                                 'detail_type': type(exc).__name__, 'at_utc': utc()})

        def log_message(self, format, *args):
            LOG.info('%s %s', self.address_string(), format % args)
    return Handler


def main():
    logging.basicConfig(level=logging.INFO, format='%(asctime)s %(levelname)s %(message)s')
    c = validate_config(json.loads(Path('/etc/nexoandes/config.json').read_text()))
    ident = metadata()
    portal = Portal(c, ident, AWS(c), '/var/lib/nexoandes')
    threading.Thread(target=portal.refresh, daemon=True).start()
    server = ThreadingHTTPServer(('0.0.0.0', 80), make_handler(portal))
    server.daemon_threads = True
    def finish(*_):
        portal.stop_event.set()
        threading.Thread(target=server.shutdown, daemon=True).start()
    signal.signal(signal.SIGTERM, finish)
    signal.signal(signal.SIGINT, finish)
    try:
        server.serve_forever()
    finally:
        portal.stop_event.set()
        portal.pool.shutdown(wait=True)
        server.server_close()


if __name__ == '__main__':
    main()
PORTAL_PY
chmod 0640 /opt/nexoandes/portal.py
chown root:nexoandes /opt/nexoandes/portal.py
cat >/etc/systemd/system/nexoandes-u3.service <<'UNIT'
[Unit]
Description=NexoAndes U3 Portal de laboratorio
After=network-online.target
Wants=network-online.target
StartLimitIntervalSec=300
StartLimitBurst=5

[Service]
Type=simple
User=nexoandes
Group=nexoandes
WorkingDirectory=/opt/nexoandes
ExecStart=/opt/nexoandes/venv/bin/python /opt/nexoandes/portal.py
Restart=on-failure
RestartSec=10
TimeoutStopSec=20
KillMode=control-group
Environment=PYTHONUNBUFFERED=1
Environment=AWS_EC2_METADATA_V1_DISABLED=true
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ReadWritePaths=/var/lib/nexoandes
CPUQuota=160%
MemoryMax=256M
TasksMax=32
LimitNOFILE=256

[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable nexoandes-u3.service
systemctl restart nexoandes-u3.service
python3 - <<'HEALTH_PY'
import time
import urllib.request

for _ in range(30):
    try:
        with urllib.request.urlopen('http://127.0.0.1/health', timeout=2) as response:
            if response.status == 200:
                break
    except Exception:
        pass
    time.sleep(1)
else:
    raise SystemExit('El Portal no respondio HTTP 200 en /health; revisar journalctl')
HEALTH_PY
systemctl is-active --quiet nexoandes-u3.service
