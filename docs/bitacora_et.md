# Bitácora del Examen Transversal

Registro de intentos, errores y decisiones. Horas en UTC del 22-12-2026. Los criterios de aceptación son los de `docs/plan_et.md` y no se modificaron.

## Intento 1 del reemplazo (ejecución u3-infra #14, commit `1dac33a`): no aceptado

| Hora | Hecho | Fuente |
|---|---|---|
| 04:57:37 | Inicio del observador, ventana `reemplazo` | `observador_et.py` |
| 05:00:56 | Comienza el `apply` autorizado | Runner |
| 05:17:05 | El `apply` termina con error: el grupo `et` no alcanzó 2 destinos saludables | Runner |
| 05:35:45 | Diagnóstico por SSM en `i-08b5081390cd2617a` | `diagnostico.txt` |
| 05:36:06 | Contención: `na-u3-c50-a007-asg-et` pasa a 0/0/0; `v3` no se modifica | `contencion.txt` |
| 05:37:33 | El grupo `et` queda sin instancias | `contencion.txt` |
| 05:45:05 | Fin de la ventana: 1425 muestras HTTP, 0 fallos; `v3` atendió siempre con 2 destinos saludables | Observador |

**Causa comprobada.** `status=203/EXEC`, *Permission denied* sobre `/opt/nexoandes/venv/bin/python`. La plantilla ET 1.0.0 usa `umask 027` y crea el venv como `root:root 0750`, pero el servicio corre con el usuario `nexoandes`. No incluye las dos órdenes de permisos que el paquete U3 0.1.2 sí trae.

**Qué funcionó.** La condición de `min_elb_capacity` impidió retirar `v3` sin sustitutas saludables. No hubo interrupción.

**Qué no se cumplió.** No hubo reemplazo ni versión `et` funcional. Además, mientras el grupo `et` reciclaba instancias, los dos ASG llegaron a sumar **6 instancias**, incluidas las que estaban en retiro: el límite del curso se alcanzó, sin superarse, y se agotó la reserva. Por eso se contuvo el grupo antes de corregir.

**Decisión.** Conservar `v3` y corregir por código, sin editar el archivo docente: Terraform agrega al `user_data` las mismas dos órdenes de la 0.1.2. Una precondición y una prueba impiden desplegar sin ellas. El reintento usa un ASG con nombre nuevo (`asg_revision = 2`).

## Cambio del observador

Antes del intento 1, los observadores en Bash atrasaron el PC: hubo brechas de 3 a 8 s entre las 04:27 y las 04:31. Se reemplazaron por `scripts/observador_et.py`, con la misma cadencia y el mismo timeout declarados. El registro previo se conserva en `evidencias/et/actualizacion/` y no forma parte de la ventana evaluada.

## Intento 2 del reemplazo (ejecución u3-infra #15, commit `d187f39`): aceptado

| Hora | Hecho | Fuente |
|---|---|---|
| 06:01:50 | Inicio del observador, ventana `reemplazo-r2` | Observador |
| 06:08:19 | Inventario previo: 2 de 6 | `inventario_previo.txt` |
| 06:09:30 | Comienza el `apply` autorizado | Pipeline |
| 06:09:56 | Se lanzan `i-0a26f3e58522f682c` e `i-0ee368c3c4f2c0108`, plantilla versión 3 | Actividad del ASG |
| 06:11:04 | Primera respuesta de `et` por el ALB | Observador HTTP |
| 06:11:05 | 4 destinos saludables: conviven `v3` y `et` | Observador |
| 06:11:16 | Última respuesta de `v3` | Observador HTTP |
| 06:11:20 | El grupo `v3` pasa a 0, después de que `et` tiene 2 saludables | Observador |
| 06:12:48 | Termina el `apply`: 2 creados, 3 modificados, 1 eliminado | Pipeline |
| 06:21:52 | Fin de la ventana: **602 de 602** respuestas correctas, mínimo 2 destinos saludables, máximo 4 instancias | Observador |

**Diferencia observada.** El plan anunciaba 2 recursos por eliminar y el `apply` informó 1. Los dos grupos anteriores sí se retiraron: no figuran en el inventario de las 06:29:23 y el plan posterior dio `No changes`. La diferencia corresponde al contador de Terraform frente a los objetos pendientes (*deposed*) del intento 1; el mismo efecto apareció al simular el caso antes del reintento.

## Ensayo de demanda (`3d77708c-58e9-4478-a493-4387f5af7a3d`): aceptado

| Hora | Desde t0 | Hecho | Fuente |
|---|---|---|---|
| 06:48:11 | t0 | Carga en `i-0a26f3e58522f682c`: 600 s, 90 %, 2 procesos | Portal |
| 06:49 a 06:55 | — | CPU media del grupo ≈ 45 % | CloudWatch |
| 06:52:37 | 4 min 26 s | `AlarmHigh` ejecuta la política: 2 → 3 | Historial de la alarma |
| 06:52:49 | 4 min 38 s | Se lanza `i-0d0344f4c2750fbbb` | Actividad del ASG |
| 06:53:59 | 5 min 48 s | La tercera instancia responde por el ALB | Observador HTTP |
| 06:54:06 | 5 min 55 s | 3 destinos saludables | Observador |
| 06:56 | — | La CPU media baja a 30,3 % con la receptora aún en 89 % | CloudWatch |
| 06:58:11 | 10 min | La carga termina por el temporizador | Portal |
| 07:13:43 | 25 min 32 s | `AlarmLow` ejecuta la política: 3 → 2 | Historial de la alarma |
| 07:15:00 | 26 min 49 s | Termina el retiro de `i-0d0344f4c2750fbbb` | Actividad del ASG |
| 07:23:39 | — | Fin de la ventana: **1614 de 1614** respuestas correctas | Observador |

**Definición real de las alarmas** (creadas por AWS): aumento con CPU media > 40 % durante 3 periodos de 60 s; reducción con CPU media < 28 % durante 15 periodos de 60 s.

**Diferencia con lo previsto.** El plan suponía que la evaluación de la reducción podía empezar antes de terminar la carga. No ocurrió: con 3 instancias el promedio fue de 30,3 %, sobre el umbral real de 28 %. El retorno igualmente quedó dentro del rango declarado.

**Solicitudes rechazadas antes de t0.** Una por token incorrecto y varias porque la confirmación llegó a otra instancia. El Portal no ejecutó ninguna acción en esos casos.

## Ensayo de falla (`a7c94b9d-dd95-4d37-8a54-90b64a6cfe2e`): aceptado

| Hora | Desde t0 | Hecho | Fuente |
|---|---|---|---|
| 07:40:35 | t0 | Falla en A, `i-0ee368c3c4f2c0108`: 503 en `/health` y `/api/check` | Portal |
| 07:40:40 a 07:40:48 | 5 a 13 s | 3 respuestas 503, todas de A | Observador HTTP |
| 07:40:59 | 24 s | El target group marca A como no saludable | Observador |
| 07:42:15 | 1 min 40 s | El ASG decide lanzar B por una instancia no saludable | Actividad del ASG |
| 07:43:28 | 2 min 53 s | B, `i-031b2bccbf35e42f1`, responde por el ALB: `et`, build `d187f3997d5f` | Observador HTTP |
| 07:43:29 | 2 min 54 s | 2 destinos saludables | Observador |
| 07:45:29 | 4 min 54 s | El ASG retira A por la salud ELB | Actividad del ASG |
| 07:46:41 | 6 min 6 s | Termina el retiro de A | Actividad del ASG |
| 07:53:12 | — | Fin de la ventana: 645 muestras, 642 correctas y **3 fallos conservados** | Observador |

La capacidad saludable bajó a 1 entre las 07:40:59 y las 07:43:29; es la degradación prevista del ensayo. Las alarmas de CPU no registraron cambios: el reemplazo se debió a la salud, no a la demanda.

**Observación.** Una segunda confirmación, a las 07:40:45, fue rechazada por el Portal y ocultó en pantalla el aviso de inicio. La falla se inyectó una sola vez, según los registros del Portal.

## Coherencia y cierre

| Hora | Hecho | Fuente |
|---|---|---|
| 08:02:10 | Plan posterior: `No changes`; 0 recursos Azure | Ejecución #16 |
| 08:09:48 | Estado final: 2 de 6, `et` | `cierre/inventario_antes.txt` |
| 08:16:03 | Plan de destrucción: 23 por eliminar; 0 recursos Azure | Ejecución #17 |
| 08:18:09 a 08:20:23 | `apply` autorizado: 23 eliminados | Ejecución #17 |
| 08:26:30 | 0 de 6 en ambas regiones; 0 balanceadores, 0 VPC del alumno y 0 alarmas de la política | `cierre/inventario_final.txt` y AWS CLI |

**Residuos justificados.** Se conserva el bucket del state `na-u2-c50-a007-tfstate-7391`, que respalda el backend. Los buckets `nexoandes-tfstate-7-kx42` (U1) y `nubecomercial-datalake-camilo` (otra asignatura) no pertenecen a este examen.

## Comunicación con el docente

El plan de los ensayos se informó al docente por Teams a las 06:34 UTC (03:34 en Chile), antes de iniciarlos. Al cierre de esta bitácora no hay respuesta registrada; no se presenta como autorización.
