# NexoAndes · Portal Operacional

Examen Transversal Final · Automatización de Infraestructura con IaC (IC106TICL)
Alumno: a007 · Curso: c50 · X = 7 · Docente: Emanuel Ypsent López Adaro

El examen publica en AWS la versión **`et`** del Portal mediante un reemplazo inmutable sin interrupción, cambia el autoescalamiento a **target tracking con CPU media de 40 %** y comprueba la recuperación automática ante una falla. Reutiliza la solución acumulada en U2 y U3. Azure conserva su definición heredada (`v1`) solo en código. El análisis y los criterios previos están en [`docs/plan_et.md`](docs/plan_et.md).

## 1. Diagrama de implementación

```mermaid
flowchart LR
  subgraph PC["PC del alumno (observador independiente)"]
    OBS["observador_et.py<br/>/api/check cada 2 s"]
    OBA["observador_et.py<br/>APIs AWS cada 15 s"]
    RUN["Runner autoalojado<br/>pipeline u3-infra"]
    TOK["operator.json<br/>(carga manual, fuera de Git)"]
  end
  subgraph AWS["AWS us-east-1 · VPC 10.7.0.0/16"]
    ALB["ALB na-u2-…-alb<br/>HTTP 80, solo orígenes autorizados"]
    TG["Target group na-u2-…-tg<br/>salud /health 10 s × 2"]
    OLD["ASG de partida na-u3-c50-a007-asg · v3<br/>se retira cuando et tiene 2 saludables"]
    subgraph ASG["ASG na-u3-c50-a007-asg-et-r2 · et · min 2 / máx 3 · salud ELB"]
      EC2A["EC2 subred A 10.7.10.0/24"]
      EC2B["EC2 subred B 10.7.20.0/24"]
    end
    LT["Launch Template na-u3-…-lt · versión nueva<br/>Ubuntu 24.04 · Portal ET · LabInstanceProfile"]
    CW["CloudWatch<br/>CPU 60 s · alarmas de AWS · panel"]
    POL["Target tracking<br/>CPU media 40 %"]
    EVB["EventBridge → Logs<br/>eventos del ASG"]
    S3C["S3 na-u3-…-coord-7391<br/>token · bloqueo · eventos"]
    IGW["IGW (salida del bootstrap<br/>apt · PyPI · APIs AWS)"]
  end
  OBS -- HTTP --> ALB --> TG --> EC2A & EC2B
  TG -. solo durante el reemplazo .-> OLD
  EC2A & EC2B -- métricas CPU --> CW
  TG -- HealthyHostCount --> CW
  CW -- AlarmHigh / AlarmLow --> POL -- ajusta deseada --> ASG
  TG -- salud ELB --> ASG -- reemplaza no saludables --> LT
  ASG --> EVB --> CW
  EC2A & EC2B -- perfil de instancia: S3 y Describe --> S3C
  EC2A & EC2B --> IGW
  TOK -- aws s3 cp --> S3C
  OBA -- consultas API --> ASG & TG & CW
  RUN -- plan / gate / apply --> AWS
  subgraph AZ["Azure · definición conservada, no operada"]
    AZD["modules/portal_azure · v1<br/>azure_enabled = false"]
  end
```

No existe conexión ni conmutación entre nubes.

## 2. Estructura

```text
.
├── main.tf / variables.tf / outputs.tf / providers.tf / versions.tf
├── u2.auto.tfvars          # identidad heredada (X, curso, regiones)
├── u3.auto.tfvars          # parámetros U3: versión, capacidad, objetivo de CPU y límites del generador
├── templates/
│   ├── user_data_et.sh.tpl     # artefacto docente ET 1.0.0 (sin modificar, LF)
│   ├── README_PORTAL_ET.md     # guía docente del Portal ET
│   ├── user_data_u3.sh.tpl     # artefacto U3 0.1.2: versión de partida y de retorno
│   ├── README_PORTAL_U3.md     # guía docente del Portal U3
│   └── user_data_u2.sh.tpl     # artefacto U2 (Azure heredado, v1)
├── modules/
│   ├── portal_aws/         # red, ALB y TG heredados + Launch Template y ASG versionado (blue-green)
│   ├── coordinacion_u3/    # bucket S3 privado de coordinación (stack de CloudFormation)
│   ├── monitoreo_u3/       # target tracking, alarma informativa, EventBridge y panel
│   └── portal_azure/       # definición heredada U2 (azure_enabled = false)
├── tests/u3.tftest.hcl     # pruebas IaC con providers simulados
├── scripts/                # observadores U3 (y los heredados de U2)
├── docs/plan_et.md         # análisis, aceptación y contingencia del examen
├── docs/bitacora_et.md     # intentos, errores, contingencia y decisiones
├── docs/plan_u3.md         # plan de la unidad anterior
└── .github/workflows/u3-infra.yml
```

## 3. Recursos heredados, modificados y reemplazados

| Recurso | Nombre | Procedencia | Efecto del examen |
|---|---|---|---|
| VPC, subredes, IGW, rutas, SG | `na-u2-c50-a007-*` | U2 | Sin cambios |
| ALB, listener, target group | `na-u2-c50-a007-*` | U2 | Sin cambios; mismo endpoint |
| Bucket de coordinación, EventBridge | `na-u3-c50-a007-*` | U3 | Sin cambios de función; el filtro de eventos sigue al ASG nuevo |
| Launch Template | `na-u3-c50-a007-lt` | U3 | Versión nueva con el paquete ET |
| ASG e instancias | `na-u3-c50-a007-asg` → `…-asg-et-r2` | U3 → ET | **Reemplazados** (blue-green) |
| Políticas por pasos y alarmas de CPU | `na-u3-c50-a007-pol-*` | U3 | Retiradas |
| Política target tracking | `na-u3-c50-a007-pol-cpu-objetivo` | ET | Nueva |
| Panel | `na-u3-c50-a007-panel` | U3 | Actualizado |
| Azure (RG, VNet, VM) | `na-u2-c50-a007-az-*` | U2 | Definición conservada en `v1`; no se opera |

El ASG cambia de nombre porque la versión es la clave del reemplazo. No se renombró ningún otro recurso.

## 4. Decisiones técnicas

- **Reemplazo blue-green por versión.** `app_version` decide la plantilla, los techos del generador y el nombre del ASG. Con `create_before_destroy` y `min_elb_capacity = 2`, Terraform espera dos destinos saludables del grupo nuevo antes de retirar el anterior. Instance Refresh se descartó porque la SCP del Learner Lab deniega `StartInstanceRefresh`.
- **Ajuste de permisos del paquete ET 1.0.0.** El primer intento falló con `203/EXEC`: la plantilla no incluye la corrección de la 0.1.2 y el usuario del servicio no puede ejecutar el Python del venv. El archivo docente no se edita; Terraform agrega al `user_data` las mismas dos órdenes de la 0.1.2 y una precondición impide desplegar sin ellas.
- **Reintentos.** `asg_revision` da un nombre nuevo al ASG cuando se reintenta la misma versión.
- **Retorno.** Se cambia `app_version = "v3"` por PR; el mismo mecanismo crea un grupo con el paquete anterior.
- **Target tracking con CPU media de 40 %.** Reemplaza las políticas por pasos de U3, según el requerimiento. AWS crea y administra las alarmas. Dos procesos al 90 % en una de dos instancias aportan ≈ 45 % al promedio; el ensayo de U3, con 70 %, solo llegó a 35 %.
- **Monitoreo detallado (60 s).** Es el periodo efectivo de la señal de la política; con monitoreo básico serían 300 s.
- **Remediación por salud ELB.** El ASG usa `health_check_type = "ELB"` con 300 s de gracia, que cubren el bootstrap con apt y pip. El Portal no repara nada. La política de mantenimiento (100 % mínimo, 150 % máximo) lanza la sustituta antes de terminar la afectada.
- **Base en dos etapas.** El pipeline se ejecuta primero con `etapa = apoyos`, que crea la red, el ALB, el bucket, las alarmas y el ASG en 0. Luego se carga el token y se ejecuta con `etapa = completa`, que habilita la capacidad. Así no se lanzan instancias con el Portal sin preparar.
- **Capacidad administrada.** `desired_capacity` está en `ignore_changes`: la administra el controlador, y Terraform no la deshace.
- **Salida del bootstrap.** Por subredes públicas, IGW e IP pública, sin NAT y sin costo extra. Las EC2 solo aceptan entrada desde el SG del ALB.
- **Antecedente de U3: hallazgo en la plantilla 0.1.1 y actualización a la 0.1.2.** Con la plantilla 0.1.1, el Portal no iniciaba: fijaba `umask 027` y creaba el entorno virtual de Python como `root:root 0750`, pero el servicio corre con el usuario `nexoandes`. Por eso systemd no podía ejecutar `/opt/nexoandes/venv/bin/python` (`status=203/EXEC`, *Permission denied*), el Portal no escuchaba en el puerto 80 y el ASG reemplazaba las instancias en ciclo. El diagnóstico se hizo con SSM (`journalctl`). Sin modificar la plantilla, se agregó un complemento de permisos entregado por *cloud-config* (PR #14 y #15); un primer intento con MIME multipart falló porque cloud-init no procesó la parte de la plantilla. El hallazgo se informó al docente con evidencia, y él publicó la **0.1.2**, que corrige los permisos en la propia plantilla y comprueba `/health` antes de terminar el bootstrap. Con la 0.1.2, el complemento se retiró y la plantilla se integra tal como indica su README: `base64gzip(templatefile(...))`. Para que todas las instancias ejecuten la 0.1.2, la capacidad se bajó a 0 y se volvió a habilitar por pipeline, porque Learner Lab deniega `StartInstanceRefresh`.
- **Bucket de coordinación mediante CloudFormation.** La SCP del Learner Lab deniega `s3:GetBucketObjectLockConfiguration`, que el recurso `aws_s3_bucket` consulta en cada lectura. El primer apply falló por eso. El bucket se declara en Terraform como `aws_cloudformation_stack` (cifrado SSE-S3, bloqueo público, propietario forzado y política solo TLS), y sigue desplegándose por el pipeline.
- **State.** Se usa el mismo backend S3 de la U2 (`nexoandes-u2/terraform.tfstate`), con bloqueo nativo y fuera de Git.
- **Token del operador.** Vive solo en `s3://na-u3-c50-a007-coord-7391/na-u3-c50-a007/control/operator.json` y se carga desde el PC del alumno. Nunca entra en Git, en Terraform, en el ZIP ni en las evidencias.

## 5. Preparación (una vez)

1. Requisitos de la U2: bucket del state, runner autoalojado y environment `u2-aprobacion` con revisor.
2. Herramientas en el PC del runner: `terraform`, `aws`, `tflint` y `checkov`.
3. En GitHub, en *Settings → Secrets and variables → Actions → Variables*, se agrega `ALLOWED_HTTP_CIDRS` con la IP pública del alumno, por ejemplo `["190.20.30.40/32"]`.
4. Antes de cada sesión: credenciales nuevas del Learner Lab en `~/.aws/credentials`.

## 6. Ejecución

| Paso | Commit | Pipeline (operación / etapa) | Evidencia |
|---|---|---|---|
| Base: apoyos | Partida | `apply` / `apoyos` | E01 |
| Token | Ninguno: se carga desde el PC | — | E01 (sin contenido) |
| Base `v3` | Partida | `apply` / `completa` | E01 |
| **Cambio a `et`** | PR del examen | `apply` / `completa` | E02, E03 |
| Ensayo de demanda | Ninguno | — | E04 |
| Ensayo de falla | Ninguno | — | E05 |
| Plan posterior | El mismo del cambio | `plan` / `completa` | E06 |
| Limpieza | El mismo del cambio | `destroy` / `completa` | E07 |

En cada ventana corre un observador independiente (Portal cada 2 s y proveedor cada 15 s):

```powershell
python scripts/observador_et.py <ventana>   # reemplazo-r2, demanda, falla
```

Después: `scripts/resumir_transicion_et.sh` y `scripts/exportar_ensayo_u3.sh`.

### Resultados

| Ventana | Muestras HTTP | Fallos | Resultado |
|---|---|---|---|
| Reemplazo, intento 1 (#14) | 1425 | 0 | No aceptado: `et` no inició; `v3` siguió atendiendo |
| **Reemplazo, intento 2 (#15)** | 602 | 0 | Aceptado: mínimo 2 destinos saludables, máximo 4 instancias |
| **Demanda** | 1614 | 0 | Aceptado: 2 → 3 → 2 por la política |
| **Falla** | 645 | 3 | Aceptado: B responde a los 2 min 53 s |

Commit desplegado y evaluado: `d187f39`. Detalle con horas UTC en [`docs/bitacora_et.md`](docs/bitacora_et.md); registros en `evidencias/et/`. La infraestructura fue retirada (ejecución #17).

## 7. Limpieza

1. Descargar los registros del Portal (`exportar_ensayo_u3.sh`) y revisar que no contengan secretos.
2. Ejecutar el pipeline con `destroy`. Antes del apply, el pipeline vacía el bucket de coordinación (incluido el token), porque CloudFormation no elimina buckets con objetos.
3. Comprobar con `scripts/inventario_u3.sh` que no quedan EC2 ni ASG en us-east-1 ni en us-west-2.
4. El bucket del state de Terraform **no** se elimina.

## 8. Uso de IA

Se utilizó Claude (Anthropic) para analizar el enunciado, proponer el código Terraform, las pruebas, los cambios del pipeline y los scripts de observación, y redactar borradores de documentación. El alumno revisó los cambios, ejecutó los despliegues y ensayos en su entorno y obtuvo las evidencias.

## 9. Referencias

- Amazon Web Services. (s. f.). *About the health checks for your Auto Scaling group*. https://docs.aws.amazon.com/autoscaling/ec2/userguide/health-checks-overview.html
- Amazon Web Services. (s. f.). *Instance maintenance policy*. https://docs.aws.amazon.com/autoscaling/ec2/userguide/instance-maintenance-policy-overview-and-considerations.html
- Amazon Web Services. (s. f.). *Step and simple scaling policies for Amazon EC2 Auto Scaling*. https://docs.aws.amazon.com/autoscaling/ec2/userguide/as-scaling-simple-step.html
- Amazon Web Services. (s. f.). *Target tracking scaling policies for Amazon EC2 Auto Scaling*. https://docs.aws.amazon.com/autoscaling/ec2/userguide/as-scaling-target-tracking.html
- AWS Academy. (2025). *AWS Academy Learner Lab: Student guide* [Guía del curso, actualizada el 24 de junio de 2025].
- HashiCorp. (s. f.). *Manage AWS Auto Scaling Groups*. https://developer.hashicorp.com/terraform/tutorials/aws/aws-asg
- HashiCorp. (s. f.). *base64gzip function*. https://developer.hashicorp.com/terraform/language/functions/base64gzip
