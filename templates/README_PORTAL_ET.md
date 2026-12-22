# Portal Operacional NexoAndes — Examen Transversal

## Propósito y contenido

Este paquete contiene la plantilla `user_data_et.sh.tpl` y las instrucciones para integrar el Portal Operacional NexoAndes del Examen Transversal en AWS Academy Learner Lab. Permite iniciar ensayos controlados de carga y falla, con límites y registros para observar la respuesta de la infraestructura.

Integre la plantilla con Terraform y el pipeline de infraestructura. Configure los parámetros, permisos, monitoreo y políticas de su solución. Las dos acciones principales son **Generar carga** e **Iniciar falla controlada**. Los controles **Detener carga** y **Cerrar ensayo tras verificar** permiten gestionar su finalización. La lógica de la aplicación está incluida en la plantilla; su programación interna no forma parte del encargo.

Instale esta plantilla únicamente en AWS. Conserve la definición Azure heredada de U2 en el repositorio, con su contexto separado. Este paquete no instala el Portal en Azure ni requiere un nuevo despliegue, consultas o ensayos allí. Antes de comenzar, complete los requisitos y parámetros de esta guía. Aplique las instrucciones del Examen Transversal y su rúbrica: los prerrequisitos del paquete no crean entregables ni puntajes adicionales.

## Funciones del Portal

| Componente | Comportamiento |
|---|---|
| Identidad | Obtiene cuenta, ID, zona e IP privada mediante IMDSv2 y muestra identificación, curso, X, versión y build parametrizados. El arranque exige metadata válida y coherente con la cuenta y región configuradas; no sustituye datos ausentes por valores inventados. |
| Carga | Procesos Python separados generan ocupación CPU acotada en la instancia receptora. La duración máxima configurable es 600 segundos; use el valor autorizado para el laboratorio. |
| Detención | Botón de detener y temporizador del servidor. La carga finaliza aunque se cierre la página. |
| Falla | Deja un marcador local persistente y devuelve HTTP 503 en `/health` y `/api/check`. El proceso sigue ejecutándose para permitir observación. |
| Remediación | La realiza el ASG que configure mediante salud ELB y reemplazo. El Portal no reinicia, termina, crea ni repara EC2. |
| Ensayo único | Un objeto privado S3 adquirido con escritura condicional bloquea otro ensayo, incluso en otra instancia del grupo. |
| Cierre | Registra la declaración del operador tras las comprobaciones independientes y libera el bloqueo si supera los controles del servidor. No ejecuta por sí mismo la prueba HTTP ni comprueba el retorno a la capacidad inicial. |
| Panel | Muestra inventario EC2, capacidad ASG, salud del Target Group y muestras individuales de CPU consultadas a AWS. Un dato ausente permanece ausente. |

El panel no implementa una política ni crea alarmas. La política, sus alarmas y el panel CloudWatch de la solución se configuran mediante IaC. La consulta del Portal complementa esas fuentes; no reemplaza los registros del controlador ni un observador independiente.

## Plataforma y dependencias

- Sistema requerido para este paquete: **Ubuntu Server 24.04 LTS x86_64**, cloud-init y systemd. Use una AMI autorizada por el laboratorio.
- El bootstrap instala Python 3, venv y `boto3==1.43.123` al preparar cada instancia nueva. Necesita salida HTTPS a repositorios Ubuntu, PyPI y endpoints AWS; no reinstala estas dependencias por cada reinicio del servicio. No incluye NAT: el diseño debe proporcionar salida autorizada; documente su costo y alcance.
- Puerto 80 libre. No instalar simultáneamente el Portal U1/U2 en la misma instancia: competirían por ese puerto.
- Perfil de instancia autorizado, normalmente **LabInstanceProfile**, con sus permisos reales. El bootstrap no crea ni modifica IAM.
- ASG homogéneo, capacidad medida en instancias, sin Mixed Instances Policy ni warm pool, asociado al Target Group configurado.
- Target Group de tipo `instance`, HTTP y ruta de salud **`/health`**. Configure los tiempos de gracia, salud y calentamiento con el docente; el Portal no los configura.
- SG de EC2: acceso a 80 desde el SG del ALB. ALB: solo orígenes autorizados. No se requiere abrir SSH por esta plantilla.
- No instale el paquete sobre una instancia con datos que deban conservarse: es un bootstrap de una instancia nueva del laboratorio.

El servicio se ejecuta como usuario `nexoandes`, con acceso limitado a su directorio de estado y capacidad para escuchar en 80. La capacidad efectiva de llamar a AWS la otorga el perfil de Learner Lab: restringir operaciones en la aplicación no reduce los permisos IAM de LabRole.

## Bucket S3 de apoyo y token del operador

Prepare un bucket S3 privado de apoyo para coordinar los ensayos entre las instancias y conservar los registros. Todas las instancias del grupo deben utilizar el mismo prefijo de control. Este almacenamiento es independiente del backend de Terraform.

Provisione el bucket mediante el flujo autorizado antes de lanzar las instancias. Active bloqueo de acceso público y cifrado. Debe pertenecer a la cuenta indicada en `account_id` y estar en la región indicada en `aws_region`.

Use un prefijo exclusivo para su cuenta e identificación, compartido por **todos los backends de su Portal**. Ejemplo de organización:

```text
na-u3-c01-a007/control/
├── operator.json              # token de la aplicación, privado
├── active.json                # bloqueo compartido del ensayo abierto
├── stop/<id_ensayo>.json      # solicitud de detener carga
├── done/<id_ensayo>.json      # fin de carga registrado por el servidor
└── events/<id_ensayo>/*.json   # registros UTC del Portal
```

Cree `operator.json` en su entorno autorizado, fuera del repositorio, ZIP, Terraform y evidencias. Su contenido es un objeto JSON con una propiedad `token`, cuyo valor sea aleatorio de al menos 32 caracteres. Puede generar un valor con `python3 -c 'import secrets; print(secrets.token_urlsafe(32))'`. Mantenga el token fuera del chat y de las capturas.

Cargue el objeto privado desde la consola S3 del laboratorio o mediante su mecanismo autorizado. Todas las instancias leen el mismo token; el usuario lo escribe en el campo de contraseña del Portal. No es una credencial AWS. No introduzca access keys ni session tokens AWS en ese campo.

La página conserva el token solo en memoria y lo envía como encabezado de autorización propio a las acciones POST. No lo escribe en eventos. Al recargar, debe introducirse otra vez. Para tránsito protegido, utilice HTTPS si dispone de terminación TLS autorizada en el ALB. Con HTTP, el token viaja sin cifrar: limite estrictamente los orígenes del laboratorio; no publique el Portal de controles en Internet sin restricciones.

Compruebe que el perfil autorizado permita `s3:GetObject`, `s3:PutObject` y `s3:DeleteObject` sobre ese prefijo, incluidas las operaciones condicionales. Requiere además consultas `ec2:DescribeInstances`, `autoscaling:DescribeAutoScalingGroups`, `elasticloadbalancing:DescribeTargetHealth` y `cloudwatch:GetMetricStatistics`. Utilice el perfil existente permitido por Learner Lab.

Si falta un permiso, detenga la preparación, registre el error y consulte al docente antes de iniciar ensayos. El Portal requiere que el bucket y el token existan previamente.

## Secuencia de preparación y despliegue

1. **Preparar el contexto.** Confirme cuenta, región, inventario, presupuesto, sesión y perfil autorizado. Revise en ambas regiones que no exista otro ASG con capacidad deseada positiva. Defina nombres estables para evitar dependencias circulares en Terraform.
2. **Crear los apoyos mediante pipeline.** Provisione red, salida autorizada, bucket privado y demás dependencias. Puede dividir el despliegue en etapas o ejecuciones; mantenga el ASG sin iniciar instancias hasta completar la preparación.
3. **Cargar el token privado.** Prepare y cargue `operator.json` en el prefijo común desde la consola S3 o el mecanismo autorizado. Este paso fuera del pipeline está permitido. Compruebe su ubicación y los permisos efectivos del perfil sin publicar su contenido ni incorporarlo a Terraform.
4. **Preparar el plan del ASG.** Complete parámetros, Launch Template y configuración de salud, monitoreo y políticas. Use el nombre estable del grupo como entrada de la plantilla y revise el plan antes de autorizarlo.
5. **Lanzar mediante pipeline.** Habilite la capacidad prevista cuando bucket y token estén preparados. Compruebe bootstrap, servicio y `/health`, y después la respuesta funcional `/api/check` desde el observador independiente.
6. **Habilitar los ensayos.** Registre la base saludable y el plan autorizado, con rangos de carga y tiempos compatibles con las métricas y la sesión. La sola existencia de instancias no acredita que el Portal esté listo.

Si falta el token o su lectura está denegada, el servicio no inicia correctamente. No utilice el reemplazo repetido del ASG para intentar completar esa preparación: resuelva la causa mediante el flujo autorizado antes de iniciar los ensayos.

## Identificación e integración del examen

Coloque `user_data_et.sh.tpl` en la carpeta de plantillas de su proyecto y conserve este README con el código. Use UTF-8 y saltos de línea LF. Esta plantilla instala el Portal mediante cloud-init al crear una EC2; no se carga desde la página web. No se instala encima de U1, U2 o U3 en una máquina en uso.

Complete las entradas de Terraform o del pipeline; no escriba datos personales ni credenciales dentro del código de la aplicación:

| Entrada de ejemplo | Propiedad JSON | Qué configurar |
|---|---|---|
| `var.alumno` | `student` | Código `aNNN` correspondiente a X con tres dígitos. |
| `var.curso` | `course` | Curso con formato `cNN`. |
| `var.x` | `x` | Entero asignado, entre 1 y 254. No asumir que es el número de lista sin confirmación. |
| `var.portal_version` | `app_version` | Versión de partida o `et`, según el momento del cambio. |
| `var.build_ref` | `build` | Referencia real del código/artefacto desplegado. |

`app_version` y `build` admiten de 1 a 80 caracteres: letras, números, punto, guion y guion bajo; comienzan por letra o número. La fase del paquete es `ET` y su versión interna es `1.0.0`; estos campos son distintos de la versión funcional `app_version` y del build. La referencia declarada se contrasta con el repositorio y el pipeline; la página no certifica Git por sí sola.

Nombre y apellidos completos se incluyen en la portada de la ficha, junto con curso, código académico y X. No se publican en HTML, user data ni tags. Para la entrega, siga los nombres `EXAMEN_IAC_APELLIDOS_NOMBRE.pdf` y `EXAMEN_IAC_APELLIDOS_NOMBRE.zip` y el contenido exigido en el examen.

Conserve una configuración de partida recuperable y distinga su ejecución del cambio evaluado. Parametrice la versión; no cambie manualmente el HTML ni los archivos de una instancia para simular un reemplazo. La nueva instancia debe devolver su identidad real y la versión/build previstos.

El prefijo S3 mostrado en esta guía puede conservar el nombre heredado `na-u3-...`: no es necesario renombrar recursos para cambiar de fase. Si prepara uno nuevo, use por ejemplo `na-et-c01-a007/control/`. Todos los backends que coexistan durante el cambio deben compartir **el mismo bucket, prefijo y token**. No use espacios de coordinación separados para la base y la versión nueva. Antes del cambio confirme que no existe un ensayo abierto pendiente; no borre su bloqueo para continuar.

El paquete proporciona la aplicación y su integración. La red, ALB, ASG, salud, política, métricas, panel CloudWatch, pipeline y comprobaciones independientes se desarrollan según el examen; no se incluyen resueltos aquí.

## Planificar una carga que pueda observarse

El generador actúa en una sola EC2 y admite hasta dos trabajadores. El techo de intensidad del paquete ET es 90 % nominal por trabajador y el de duración es 600 segundos por activación. Son techos técnicos: los valores efectivos de cada ensayo se declaran antes de iniciarlo y pueden ser menores. Los valores iniciales del formulario son conservadores, no una configuración de aceptación ni una garantía de crecimiento.

Con dos instancias equivalentes de dos vCPU, dos trabajadores al 90 % en una sola EC2 aportan nominalmente alrededor de 45 % al promedio del grupo si la otra está ociosa. Con un solo trabajador, la contribución ronda 22,5 %. Son estimaciones de planificación, no mediciones ni valores que deban escribirse como evidencia. La señal real depende de CPU disponible, créditos cuando correspondan, otras cargas y agregación CloudWatch. Para más de dos vCPU por instancia, vuelva a calcular la viabilidad: este generador no aumenta sus trabajadores por encima de dos.

La unidad systemd limita todo el servicio y sus procesos hijos a `CPUQuota=190%` (1,9 CPU lógicas), sin reservar esa capacidad ni garantizar que se alcance. El techo deja margen nominal respecto de dos trabajadores al 90 %, pero el trabajo auxiliar del Portal también consume esa cuota. Conserve los límites de memoria, procesos, autenticación, duración y detención.

Relacione el objetivo indicado en el examen con la CPU media, el periodo de publicación, la evaluación y el calentamiento. Si utiliza monitoreo detallado, compruebe autorización y costo. Una carga de pocos segundos o un periodo sin datos no demuestra la respuesta de la política. No cambie unilateralmente el objetivo para que un ensayo pase ni pulse repetidamente para prolongar carga; registre el resultado y revise la viabilidad antes de otro ensayo. La ventana de observación continúa después de terminar el generador.

## Parámetros de la plantilla

La única variable interpolada por Terraform es `portal_config_b64`: JSON codificado en Base64, **sin secretos**. Base64 no cifra datos.

| Propiedad JSON | Contenido |
|---|---|
| `student`, `course`, `x` | Identificadores asignados y X entre 1 y 254. |
| `build` | Referencia del artefacto o commit realmente desplegado. |
| `app_version` | Versión funcional del Portal prevista para los ensayos del examen. |
| `account_id` | ID real de la cuenta Learner Lab de 12 dígitos. |
| `aws_region` | Región del despliegue: `us-east-1` o `us-west-2`. |
| `asg_name` | Nombre real del ASG de este Portal. |
| `target_group_arn` | ARN real del Target Group asociado a ese ASG. |
| `coord_bucket` | Bucket privado de apoyo existente. |
| `coord_prefix` | Prefijo exclusivo de control, igual en todos los backends; caracteres minúsculos, dígitos, `/`, `_`, `-`. |
| `instance_limit` | Exactamente `6`, máximo operativo docente por cuenta, sumando regiones. |
| `replacement_reserve` | Entre 1 y 3 posiciones reservadas; debe justificarse según mantenimiento y operaciones permitidas. No es una garantía universal de pico físico. |
| `max_load_seconds` | Entre 5 y 600 segundos. Techo del paquete por activación, no tiempo total del ensayo ni garantía de disparar escalamiento. |
| `max_cpu_percent` | Entre 10 y 90, ocupación nominal por proceso CPU. No es el objetivo CloudWatch ni un porcentaje exacto medido. |
| `max_workers` | Uno o dos procesos, limitados también por las CPU de la instancia. |

Ejemplo **parcial** de conexión del artefacto al Launch Template:

```hcl
locals {
  portal_et_config = {
    student             = var.alumno
    course              = var.curso
    x                   = var.x
    build               = var.build_ref
    app_version         = var.portal_version
    account_id          = var.aws_account_id
    aws_region          = var.aws_region
    asg_name            = var.portal_asg_name
    target_group_arn    = aws_lb_target_group.portal.arn
    coord_bucket        = var.portal_control_bucket
    coord_prefix        = var.portal_control_prefix
    instance_limit      = 6
    replacement_reserve = var.replacement_reserve
    max_load_seconds    = var.max_load_seconds
    max_cpu_percent     = var.max_cpu_percent
    max_workers         = var.max_workers
  }
}

# Dentro del recurso aws_launch_template correspondiente:
user_data = base64gzip(templatefile(
  "${path.root}/templates/user_data_et.sh.tpl",
  { portal_config_b64 = base64encode(jsonencode(local.portal_et_config)) }
))
```

**Compresión obligatoria:** el archivo es autocontenido y supera 16 KiB sin comprimir. Use `base64gzip` en el `user_data` del Launch Template; no lo envuelva en otro `base64encode`. cloud-init recibe el contenido gzip. Si usa `aws_instance`, el atributo correspondiente es `user_data_base64`, con la misma expresión, no `user_data`. El tamaño gzip debe comprobarse contra el máximo de user data EC2.

El ejemplo no crea red, ALB, ASG, políticas, bucket, roles o pipeline. Las referencias de recursos/variables son ilustrativas y deben adaptarse. El nombre del ASG se suministra como entrada estable; no referencie el ASG desde su propio Launch Template creando un ciclo de dependencias.

Complete todos los parámetros con los valores reales de su despliegue antes de ejecutar el pipeline.

## Seis instancias y comprobaciones previas

El máximo de seis es una regla del curso; no sustituye la guía de Learner Lab. La guía descargada el 2 de noviembre de 2026 documenta restricciones adicionales de EC2, vCPU y servicios, y advierte sobre consecuencias de exceder límites. Nunca pruebe esos límites.

Antes de **cada** ensayo:

1. Confirme cuenta, región y tiempo restante de sesión suficiente para prueba, observación, contingencia y cierre.
2. Revise presupuesto estimado y saldo, considerando el retraso de actualización. No use el saldo como medición instantánea.
3. Inventaríe EC2 en ambas regiones, incluidas auxiliares y restos de unidades anteriores.
4. Declare capacidad inicial, mínimo, máximo y margen transitorio de mantenimiento/rebalanceo.
5. Confirme que la base y los destinos están saludables, sin otra actualización ni ensayo.
6. Verifique el panel del proveedor, la política, el observador independiente y el registro previo.
7. Registre la autorización docente del plan: generador, métrica, intensidad, procesos, duración, cadencias, aceptación y condiciones de detención. Los rangos de la aplicación son techos técnicos; no sustituyen esos valores autorizados ni garantizan una acción de escalamiento.

La aplicación consulta un inventario fresco antes del inicio y cuenta conservadoramente **todas las EC2 no terminadas**, incluso detenidas, pending y shutting-down. Es más estricto que el conteo de instancias running de la plataforma. Si existen recursos detenidos que no se utilizarán, gestione su retirada por el flujo autorizado; no borre recursos compartidos.

Comprueba `EC2 ajenas + máximo ASG + reserva declarada ≤ 6` y que `inventario actual + reserva ≤ 6`. Rechaza otro ASG con capacidad deseada positiva en cualquiera de las regiones soportadas. La carga se detiene si la consulta del panel falla o detecta seis posiciones ocupadas; la consulta de inventario del panel ocurre cada 30 segundos, no continuamente.

**Alcance de estas comprobaciones:** no leen el temporizador de Learner Lab, no comprueban automáticamente el saldo ni todas las cuotas vCPU, no bloquean lanzamientos ajenos ni cambian políticas. La reserva es una decisión que debe validar el docente con el comportamiento real del ASG. No constituyen un límite global infalible. Detener carga tampoco detiene una actividad AWS ya iniciada.

## Uso de los controles

### Identificar el backend

Abra el DNS/URL del ALB. El Portal muestra el ID real de **esa respuesta**. Cada clic consulta la identidad y exige que el POST llegue a la misma instancia. Si el ALB lo envía a otra, recibe un rechazo sin inyección ni carga. No reintenta automáticamente una acción destructiva.

La afinidad de destino del ALB puede facilitar la interacción si la autoriza el docente. El paquete no la configura y no exige acceso público directo a EC2. Sin afinidad, pueden ser necesarios nuevos intentos confirmados. Conserve los rechazos como tales; no afirme que hubo una falla si se rechazó la solicitud.

### Generar carga y detenerla

Complete duración, intensidad y procesos dentro del plan autorizado y los máximos configurados. Confirme la revisión previa, escriba el token y pulse **Generar carga**. Revise recurso y parámetros antes de aceptar. El ID del ensayo se asigna al iniciar: regístrelo después de la respuesta de inicio y relaciónelo con el commit, la ejecución y las horas UTC; no se solicita conocerlo antes de crearlo.

Se adquiere primero el bloqueo común en S3. La carga ocurre en **una instancia**: 40 % con un proceso significa aproximadamente 40 % de una CPU, no 40 % de la instancia completa ni del grupo. Con dos vCPU, un proceso al 90 % aporta aproximadamente 45 % de CPU de esa instancia; dos procesos al 90 % pueden aportar aproximadamente 90 %, antes de otras cargas y restricciones. El promedio del ASG se diluye aún más. Estos valores son orientativos; el resultado real se consulta en CloudWatch.

Compare la señal observada con la condición de su política: una activación puede no alcanzar el objetivo de escalamiento. Si no lo alcanza, conserve el resultado y revise el plan con el docente antes de repetir. Mantenga los máximos autorizados y ejecute una prueba a la vez. Este generador actúa en una instancia; no distribuye carga a todo el grupo ni genera solicitudes al ALB.

Para este generador, use una política vinculada a la demanda CPU que puede producir. Una alternativa basada en solicitudes requiere un generador documentado y autorizado antes del ensayo; el botón incluido no lo proporciona. Justifique la relación entre carga por instancia y promedio del grupo. Revise también el periodo efectivo de publicación, la evaluación de la política y el calentamiento: consultar cada minuto no habilita monitoreo detallado. Si se utiliza monitoreo detallado, compruebe su autorización y costo. No aumente manualmente la capacidad para suplir una señal insuficiente.

Una activación admite entre 5 y 600 segundos y no se puede superponer ni reiniciar dentro del mismo ensayo abierto. La observación del ensayo continúa después de terminar la carga. Para repetir, conserve el intento, complete su cierre y restablezca la base; no elimine el bloqueo para prolongar una activación.

El botón **Detener carga** escribe una solicitud compartida que el backend ejecutor consulta aproximadamente cada dos segundos, además del tiempo de respuesta de S3. El temporizador del servidor actúa sin depender del navegador. Al cerrar la página, la carga sigue solo hasta el límite autorizado; no se prolonga indefinidamente.

El fin de carga genera `load_stopped` y `done/<id>.json`, pero conserva el bloqueo del ensayo: todavía se debe observar la reducción y la estabilidad. No iniciar otra carga mientras se espera el scale-in. Si el tiempo configurado no permite el resultado previsto, registrarlo y revisar el plan con el docente.

### Iniciar falla controlada

Use un ensayo separado, después de cerrar demanda y restablecer la capacidad base prevista. Compruebe inventario, reserva de reemplazo dentro de seis, destinos saludables y sesión suficiente. Confirme con registros de ASG que la instancia ya pasó la gracia desde `InService`; no use solamente la hora de lanzamiento EC2 como prueba.

Pulse **Iniciar falla controlada** y escriba exactamente `FALLA i-...` con el ID mostrado. El servidor valida identidad, salud inicial, integración ELB, capacidad y bloqueo.

La condición inyectada es **HTTP 503 persistente en `/health` y `/api/check`**. La raíz `/` y la consulta `/api/status` siguen disponibles si se puede alcanzar ese backend. El marcador se conserva al reiniciar el proceso: systemd no lo elimina. No se ejecutan `stop-instances`, `terminate-instances`, `set-instance-health` ni acciones de reparación.

El ASG debe detectar la salud ELB y reemplazar según su configuración. Una instancia nueva arranca sin el marcador. Compruebe IDs distintos, salud, capacidad, versión y función. No borre el marcador para presentar una reparación manual como automática. Si se conserva un disco/imagen con ese directorio, revise el diseño: no reutilice el marcador de falla en imágenes nuevas.

La marca `fault_armed` es previa; `fault_injected.injected_utc` corresponde al instante registrado de activación local. El evento S3 puede publicarse después. Conserve los registros externos; el journal local puede perderse al retirar la instancia. Si una escritura S3 falla después de la inyección, la respuesta puede no confirmar el éxito: consulte el estado antes de repetir.

Utilice este procedimiento para **reemplazo por ASG con salud ELB**. Si su diseño requiere otra remediación autorizada, consulte el procedimiento correspondiente antes de inyectar la falla.

### Cerrar el ensayo

Una vez realizadas las comprobaciones independientes, use **Cerrar ensayo tras verificar** y escriba `CIERRE VERIFICADO`.

El cierre comprueba capacidad ASG, salud de destinos y máximo de seis; en carga exige un fin registrado y en falla exige que la identidad afectada ya no figure entre las instancias saludables en servicio. Libera el bloqueo mediante ETag condicional.

Antes de cerrar, compruebe por separado la respuesta funcional de `/api/check`, la ventana de observación, el fin de scale-in cuando corresponda y el resultado final del controlador. Confirme el retorno a la capacidad base prevista antes de iniciar el siguiente ensayo. El servidor verifica salud y capacidad respecto de sus controles, pero no compara con la capacidad inicial del ensayo: ese retorno requiere consulta y registro independientes. El botón registra su declaración; conserve las evidencias que la respaldan.

El bloqueo no caduca ni se roba automáticamente, para evitar iniciar otra prueba sobre una recuperación pendiente. Si muere el ejecutor antes de registrar el fin, puede quedar bloqueado. El docente debe comprobar que cesó la carga, revisar capacidad y registros y resolver el bloqueo por el flujo autorizado. No elimine `active.json` a ciegas.

## Rutas y registros

| Ruta | Uso |
|---|---|
| `GET /` | Interfaz de operación. |
| `GET /health` | Salud técnica, 200 normal o 503 con falla. |
| `GET /api/check` | Identidad, versión y estado funcional; 503 con falla. |
| `GET /api/status` | Consulta de contexto, ensayo y panel; puede ser 200 aun con falla funcional. |
| `POST /api/load` | Inicio de carga autenticado y confirmado. |
| `POST /api/fault` | Inyección confirmada y autenticada. |
| `POST /api/stop` | Solicitud compartida de detener carga. |
| `POST /api/close` | Liberación de ensayo tras declaración y comprobaciones. |

**Comprobación funcional aceptada.** Desde el endpoint del ALB, `/api/check` debe devolver HTTP 200, `functional: true` y los valores esperados de `identity`, `app_version` y `build`. Contraste la identidad real con AWS; tras un reemplazo, una respuesta de otra instancia no demuestra por sí sola que la sustituta funciona. Un 200 de `/health` o de la raíz `/` no sustituye esta comprobación. No se exige una operación de negocio adicional.

**Separación de función y coordinación.** `/api/check` comprueba la función local y no consulta S3; `/health` también es local. `/api/status` intenta consultar el bloqueo compartido y expone `coordination_error` si falla. Un HTTP 200 de `/api/status` no acredita coordinación disponible ni función correcta. Una caída de S3 no inyecta por sí sola el marcador de falla; puede impedir los controles y detener la carga por un error de coordinación. Conserve y contraste cada error con su fuente.

Las rutas POST requieren `X-Operator-Token`; no hay botones anónimos ni CORS abierto. Las rutas GET son accesibles a quien alcance el ALB y pueden mostrar cuenta, inventario y datos del ASG. Restrinja los orígenes autorizados y depure tokens e ID de cuenta de las capturas; conserve IDs de recursos y correlaciones necesarios. El código usa un servidor didáctico, no un servidor de producción. No use los controles como un servicio público.

La instantánea del panel incluye hora de consulta. Cada muestra CPU tiene su propia hora CloudWatch; un periodo solicitado de 60 segundos no convierte monitoreo básico en detallado. Una muestra antigua o ausente no se presenta como CPU actual ni cero. La consulta cada 30 segundos no garantiza nuevos datapoints.

Consulte también:

```bash
# En la instancia, solo mediante acceso administrativo autorizado:
systemctl status nexoandes-et --no-pager
journalctl -u nexoandes-et --since '15 minutes ago' --no-pager

# Desde el observador independiente, con ENDPOINT igual a la URL real del ALB:
curl -sS --max-time 5 -w '\nHTTP %{http_code}\n' "${ENDPOINT%/}/api/check"
```

Guarde respuesta, error, código de salida y horas reales. No filtre fallos para mostrar solo respuestas exitosas. Las consultas del Portal y eventos S3 son fuentes auxiliares: conserve además actividad ASG, Target Health, métricas/política y HTTP desde un observador que no desaparezca con la instancia.

## Diagnóstico y cierre del laboratorio

| Situación | Qué revisar |
|---|---|
| Portal no inicia | cloud-init, acceso a apt/PyPI, versión Python, IMDSv2, token privado y perfil autorizado. |
| Panel sin datos | Permisos Describe/GetMetricStatistics en ambas regiones, asociación ASG–TG, disponibilidad real de muestras. |
| Acción rechazada por backend | La solicitud llegó a otra instancia: no se realizó. Volver a consultar y confirmar; revisar afinidad autorizada. |
| Ensayo ya abierto | Consultar ID y registros; no eliminar bloqueo para superponer pruebas. |
| `/api/check` devuelve 503 | Identificar el backend que respondió y contrastar el marcador local, logs y salud. Esta ruta no consulta S3. Una respuesta 503 originada por el ALB se distingue mediante cuerpo y registros. |
| Detener carga se pulsa otra vez | La solicitud repetida se reconoce; si la carga terminó, se informa `already_stopped`. Un error real de acceso o resultado sin confirmar exige consultar el ensayo antes de repetir. |
| Carga finalizada sin crecimiento | CPU individual, número de vCPU, promedio del grupo, intensidad, periodo y duración. No es prueba de una política exitosa. |
| Falla sin reemplazo | Ruta `/health`, matcher, gracia desde InService, salud ELB habilitada, permisos/actividad del ASG y capacidad. |
| Grupo creó instancias pero Portal no está listo | Bootstrap, red de salida, token/prefijo común, artefacto y salud funcional. |
| Fin de sesión próximo | Detener carga y no iniciar otro ensayo. Aplicar cierre/contingencia autorizado del grupo; una EC2 detenida por el laboratorio puede provocar reemplazo ASG. No confiar en End Lab como limpieza. |

Antes de retirar recursos: conservar evidencia depurada, detener generadores, comprobar estado final y cerrar ensayos cuando corresponda. Retirar infraestructura y recursos auxiliares propios mediante el flujo autorizado. Respetar backend, bucket o recursos compartidos. Eliminar token/control/eventos del paquete cuando corresponda después de conservar registros sin secretos. No publicar `operator.json`, state, planes binarios ni credenciales.

## Documentación de consulta

Referencias técnicas del paquete:

- AWS Academy. Guía Learner Lab actualizada el 24 de junio de 2025 y descargada del entorno del curso el 2 de noviembre de 2026, especialmente restricciones EC2, IAM, sesión y presupuesto. La guía local determina las restricciones aplicables.
- AWS. [IMDSv2](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/configuring-instance-metadata-service.html).
- AWS. [PutObject e IfNoneMatch](https://docs.aws.amazon.com/boto3/latest/reference/services/s3/client/put_object.html).
- AWS. [DeleteObject e IfMatch](https://docs.aws.amazon.com/boto3/latest/reference/services/s3/client/delete_object.html).
- AWS. [Target tracking](https://docs.aws.amazon.com/autoscaling/ec2/userguide/as-scaling-target-tracking.html).
- AWS. [Gracia de health checks](https://docs.aws.amazon.com/autoscaling/ec2/userguide/health-check-grace-period.html).
- AWS. [Políticas de mantenimiento](https://docs.aws.amazon.com/autoscaling/ec2/userguide/instance-maintenance-policy-overview-and-considerations.html).
- HashiCorp. [base64gzip](https://developer.hashicorp.com/terraform/language/functions/base64gzip) y [templatefile](https://developer.hashicorp.com/terraform/language/functions/templatefile).
- AWS. [Boto3 1.43.123](https://pypi.org/project/boto3/1.43.123/), publicado el 30 de octubre de 2026; requiere Python 3.10 o superior.
