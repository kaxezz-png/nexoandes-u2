# NexoAndes · Portal Operacional (U2 → U3)

Evaluación Sumativa U3 · Automatización de Infraestructura con IaC (IC106TICL)
Alumno: a007 · Curso: c50 (por confirmar) · X = 7 · Docente: Emanuel Ypsent López Adaro

La **U3** extiende la base reproducible de la U2. En AWS agrega monitoreo con panel, una política de autoescalamiento por CPU y la **remediación automática** de instancias que fallan, mediante la salud ELB del ASG. Todo se despliega con Terraform desde el pipeline de GitHub Actions. Azure conserva la definición heredada de la U2 y en esta unidad no se vuelve a desplegar.

## 1. Diagrama de implementación

```mermaid
flowchart LR
  subgraph PC["PC del alumno (observador independiente)"]
    OBS["observar_http_u3.sh<br/>/api/check cada 2 s"]
    OBA["observar_asg_u3.sh<br/>APIs AWS cada 15 s"]
    RUN["Runner autoalojado<br/>pipeline u3-infra"]
    TOK["operator.json<br/>(carga manual, fuera de Git)"]
  end
  subgraph AWS["AWS us-east-1 · VPC 10.7.0.0/16"]
    ALB["ALB na-u2-…-alb<br/>HTTP 80, solo orígenes autorizados"]
    TG["Target group na-u2-…-tg<br/>salud /health 10 s × 2"]
    subgraph ASG["ASG na-u3-c50-a007-asg · min 2 / ini 2 / máx 3 · salud ELB"]
      EC2A["EC2 subred A 10.7.10.0/24"]
      EC2B["EC2 subred B 10.7.20.0/24"]
    end
    LT["Launch Template na-u3-…-lt<br/>Ubuntu 24.04 · Portal U3 · LabInstanceProfile"]
    CW["CloudWatch<br/>CPU 60 s · alarmas · panel"]
    POL["Políticas por pasos<br/>+1 / −1"]
    EVB["EventBridge → Logs<br/>eventos del ASG"]
    S3C["S3 na-u3-…-coord-7391<br/>token · bloqueo · eventos"]
    IGW["IGW (salida del bootstrap<br/>apt · PyPI · APIs AWS)"]
  end
  OBS -- HTTP --> ALB --> TG --> EC2A & EC2B
  EC2A & EC2B -- métricas CPU --> CW
  TG -- HealthyHostCount --> CW
  CW -- alarma cpu-alta/baja --> POL -- ajusta deseada --> ASG
  TG -- salud ELB --> ASG -- reemplaza no saludables --> LT
  ASG --> EVB --> CW
  EC2A & EC2B -- perfil de instancia: S3 y Describe --> S3C
  EC2A & EC2B --> IGW
  TOK -- aws s3 cp --> S3C
  OBA -- consultas API --> ASG & TG & CW
  RUN -- plan / gate / apply --> AWS
```

## 2. Estructura

```text
.
├── main.tf / variables.tf / outputs.tf / providers.tf / versions.tf
├── u2.auto.tfvars          # identidad heredada (X, curso, regiones)
├── u3.auto.tfvars          # parámetros U3: capacidad, umbrales, límites del generador, etapas
├── templates/
│   ├── user_data_u3.sh.tpl     # artefacto docente U3 0.1.2 (sin modificar, LF)
│   ├── README_PORTAL_U3.md     # guía docente del Portal U3
│   └── user_data_u2.sh.tpl     # artefacto U2 (Azure heredado, v1)
├── modules/
│   ├── portal_aws/         # red, ALB y TG heredados + Launch Template y ASG U3
│   ├── coordinacion_u3/    # bucket S3 privado de coordinación (stack de CloudFormation)
│   ├── monitoreo_u3/       # políticas, alarmas, EventBridge y panel
│   └── portal_azure/       # definición heredada U2 (azure_enabled = false)
├── tests/u3.tftest.hcl     # pruebas IaC con providers simulados
├── scripts/                # observadores U3 (y los heredados de U2)
├── docs/plan_u3.md         # E01 matriz de señales y E02 plan previo de ensayos
└── .github/workflows/u3-infra.yml
```

## 3. Recursos heredados y nuevos

| Recurso | Nombre | Fase (tag) | Cambio en U3 |
|---|---|---|---|
| VPC, subredes A/B, IGW, rutas, SG del ALB y de EC2 | `na-u2-c50-a007-*` | U2 | Sin cambios. Se agregó el SG por defecto sin reglas |
| ALB, listener | `na-u2-c50-a007-alb` | U2 | `drop_invalid_header_fields`; orígenes limitados (ya no `0.0.0.0/0`) |
| Target group | `na-u2-c50-a007-tg` | U2 | Salud en `/health` (antes `/api/check`), exigida por el Portal U3 |
| Launch Template | `na-u3-c50-a007-lt` | U3 | Nuevo: Ubuntu 24.04, Portal U3, `LabInstanceProfile`, monitoreo detallado |
| ASG | `na-u3-c50-a007-asg` | U3 | Nuevo, con **nombre estable** (reemplaza el blue-green de la U2) |
| Políticas, alarmas, panel, EventBridge, bucket | `na-u3-c50-a007-*` | U3 | Nuevos |
| Azure (RG, VNet, VM) | `na-u2-c50-a007-az-*` | U2 | Definición conservada; no se despliega (`azure_enabled = false`) |

No se renombraron recursos heredados solo por cambiar de fase.

## 4. Decisiones técnicas

- **Escalamiento por pasos sobre la CPU promedio del ASG.** El generador del paquete produce CPU en una sola instancia, y el promedio del grupo se diluye: 70 % en 1 de 2 instancias da ≈ 36 %. Por eso el umbral es 25 %. Target tracking se descartó porque reduce recién después de 15 minutos. El detalle está en `docs/plan_u3.md`.
- **Monitoreo detallado (60 s).** Con monitoreo básico (300 s), la carga máxima de 300 s no alcanza para que la alarma evalúe 2 datos.
- **Remediación por salud ELB.** El ASG usa `health_check_type = "ELB"` con 300 s de gracia, que cubren el bootstrap con apt y pip. El Portal no repara nada. La política de mantenimiento (100 % mínimo, 150 % máximo) lanza la sustituta antes de terminar la afectada.
- **Despliegue en dos etapas.** En la etapa 1 (`portal_enabled = false`) se crean la red, el ALB, el bucket, las alarmas y el ASG en 0. Luego se carga el token. En la etapa 2 (`portal_enabled = true`) se habilita la capacidad. Así no se lanzan instancias con el Portal sin preparar.
- **Capacidad administrada.** `desired_capacity` está en `ignore_changes`: la administra el controlador, y Terraform no la deshace.
- **Salida del bootstrap.** Por subredes públicas, IGW e IP pública, sin NAT y sin costo extra. Las EC2 solo aceptan entrada desde el SG del ALB.
- **Hallazgo en la plantilla 0.1.1 y actualización a la 0.1.2.** Con la plantilla 0.1.1, el Portal no iniciaba: fijaba `umask 027` y creaba el entorno virtual de Python como `root:root 0750`, pero el servicio corre con el usuario `nexoandes`. Por eso systemd no podía ejecutar `/opt/nexoandes/venv/bin/python` (`status=203/EXEC`, *Permission denied*), el Portal no escuchaba en el puerto 80 y el ASG reemplazaba las instancias en ciclo. El diagnóstico se hizo con SSM (`journalctl`). Sin modificar la plantilla, se agregó un complemento de permisos entregado por *cloud-config* (PR #14 y #15); un primer intento con MIME multipart falló porque cloud-init no procesó la parte de la plantilla. El hallazgo se informó al docente con evidencia, y él publicó la **0.1.2**, que corrige los permisos en la propia plantilla y comprueba `/health` antes de terminar el bootstrap. Con la 0.1.2, el complemento se retiró y la plantilla se integra tal como indica su README: `base64gzip(templatefile(...))`. Para que todas las instancias ejecuten la 0.1.2, la capacidad se bajó a 0 y se volvió a habilitar por pipeline, porque Learner Lab deniega `StartInstanceRefresh`.
- **Bucket de coordinación mediante CloudFormation.** La SCP del Learner Lab deniega `s3:GetBucketObjectLockConfiguration`, que el recurso `aws_s3_bucket` consulta en cada lectura. El primer apply falló por eso. El bucket se declara en Terraform como `aws_cloudformation_stack` (cifrado SSE-S3, bloqueo público, propietario forzado y política solo TLS), y sigue desplegándose por el pipeline.
- **State.** Se usa el mismo backend S3 de la U2 (`nexoandes-u2/terraform.tfstate`), con bloqueo nativo y fuera de Git.
- **Token del operador.** Vive solo en `s3://na-u3-c50-a007-coord-7391/na-u3-c50-a007/control/operator.json` y se carga desde el PC del alumno. Nunca entra en Git, en Terraform, en el ZIP ni en las evidencias.

## 5. Preparación (una vez)

1. Requisitos de la U2: bucket del state, runner autoalojado y environment `u2-aprobacion` con revisor.
2. Herramientas en el PC del runner: `terraform`, `aws`, `tflint` y `checkov`.
3. En GitHub, en *Settings → Secrets and variables → Actions → Variables*, se agrega `ALLOWED_HTTP_CIDRS` con la IP pública del alumno, por ejemplo `["190.20.30.40/32"]`.
4. Antes de cada sesión: credenciales nuevas del Learner Lab en `~/.aws/credentials`.

## 6. Ejecución

| Paso | Cambio en el repo | Pipeline | Evidencia |
|---|---|---|---|
| Etapa 1: apoyos | `portal_enabled = false` | `apply` | E03 |
| Token | Ninguno: `aws s3 cp` desde el PC | — | E03 (sin contenido) |
| Etapa 2: capacidad | PR con `portal_enabled = true` | `apply` | E03, E04 |
| Ensayo de demanda | Ninguno (botones del Portal) | — | E05 |
| Ensayo de falla | Ninguno (botones del Portal) | — | E06 |
| Plan posterior | Ninguno | `plan` | E07 |
| Limpieza | Ninguno | `destroy` | E08 |

Durante cada ensayo, en dos ventanas de Git Bash:

```bash
scripts/observar_http_u3.sh http://<DNS-del-ALB> evidencias/<id>/http.csv
scripts/observar_asg_u3.sh na-u3-c50-a007-asg <ARN-del-TG> evidencias/<id>/asg
```

Después: `scripts/exportar_ensayo_u3.sh` y `scripts/resumir_http_u3.sh`.

## 7. Limpieza

1. Descargar los registros del Portal (`exportar_ensayo_u3.sh`) y revisar que no contengan secretos.
2. Ejecutar el pipeline con `destroy`. Antes del apply, el pipeline vacía el bucket de coordinación (incluido el token), porque CloudFormation no elimina buckets con objetos.
3. Comprobar con `scripts/inventario_u3.sh` que no quedan EC2 ni ASG en us-east-1 ni en us-west-2.
4. El bucket del state de Terraform **no** se elimina.

## 8. Uso de IA

Se utilizó Claude (Anthropic) para orientar la estructura del código Terraform, del pipeline y de los scripts de observación, y para redactar borradores de documentación. Todas las ejecuciones, evidencias y decisiones fueron realizadas y revisadas por el alumno. *(Ajusta este texto a lo que realmente usaste.)*

## 9. Referencias

- Amazon Web Services. (s. f.). *About the health checks for your Auto Scaling group*. https://docs.aws.amazon.com/autoscaling/ec2/userguide/health-checks-overview.html
- Amazon Web Services. (s. f.). *Instance maintenance policy*. https://docs.aws.amazon.com/autoscaling/ec2/userguide/instance-maintenance-policy-overview-and-considerations.html
- Amazon Web Services. (s. f.). *Step and simple scaling policies for Amazon EC2 Auto Scaling*. https://docs.aws.amazon.com/autoscaling/ec2/userguide/as-scaling-simple-step.html
- Amazon Web Services. (s. f.). *Target tracking scaling policies for Amazon EC2 Auto Scaling*. https://docs.aws.amazon.com/autoscaling/ec2/userguide/as-scaling-target-tracking.html
- AWS Academy. (2025). *AWS Academy Learner Lab: Student guide* [Guía del curso, actualizada el 24 de junio de 2025].
- HashiCorp. (s. f.). *Manage AWS Auto Scaling Groups*. https://developer.hashicorp.com/terraform/tutorials/aws/aws-asg
- HashiCorp. (s. f.). *base64gzip function*. https://developer.hashicorp.com/terraform/language/functions/base64gzip
