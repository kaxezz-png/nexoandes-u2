# Plan del Examen Transversal: versión `et` del Portal (E01)

> Plan declarado y commiteado **antes** de ejecutar el cambio. La hora del commit lo acredita. Los tiempos y criterios de aceptación no se modifican después para convertir un fallo en éxito.
>
> Alumno a007 · curso c50 · X = 7 · región us-east-1 · AWS Academy Learner Lab.

## 1. Requerimiento y punto de partida

NexoAndes necesita publicar la versión `et` del Portal en AWS sin interrumpir el servicio, responder a una demanda variable con un máximo de tres instancias y recuperarse de una falla sin intervención manual.

| Dato | Valor |
|---|---|
| Código de origen (cierre de U3) | `483bc7c` en `main` |
| Commit de partida del examen | El merge de este plan. Se despliega como base y su SHA aparece como `build` en `/api/check` |
| Versión de partida | `v3` (paquete docente U3 0.1.2) |
| Versión nueva | `et` (paquete docente ET 1.0.0) |
| Estado de la base | La infraestructura de U3 fue retirada. Se restablece desde el código y esa ejecución se registra **aparte** del cambio evaluado |

## 2. Impacto por contexto

| Componente | Efecto del cambio |
|---|---|
| Parámetros del Portal | `app_version` pasa de `v3` a `et`; techos del generador de 300 s / 70 % a 600 s / 90 % |
| Plantilla / artefacto | Se agrega `user_data_et.sh.tpl` sin modificarla. `user_data_u3.sh.tpl` se conserva para el retorno |
| Launch Template | Se conserva el recurso; recibe una **versión nueva** |
| ASG | **Se reemplaza:** `na-u3-c50-a007-asg` → `na-u3-c50-a007-asg-et`. El nombre cambia porque es la clave del reemplazo, no por cambiar de fase |
| Política | Las dos políticas por pasos y sus alarmas de CPU se retiran; entra una política **target tracking** con CPU media de 40 % |
| Panel | Mismo panel, apuntando al ASG nuevo y al objetivo de 40 % |
| Pipeline | Se agrega el control «0 recursos Azure en el plan» y la verificación del `build` |
| Red, ALB, target group, bucket de coordinación | Sin cambios. El endpoint se mantiene |
| Azure | **Sin cambios.** `modules/portal_azure` y su versión `v1` se conservan en código, con `azure_enabled = false` |

**Dependencias compartidas con Azure:** solo la identidad (`x`, `course`), `build_ref` y `allowed_http_cidrs`. Ninguna cambia de significado. Azure usa su propia plantilla (`user_data_u2.sh.tpl`) y su versión fija `v1`.

## 3. Alternativas comparadas

| Criterio | **Blue-green por ASG (elegida)** | Instance Refresh |
|---|---|---|
| Continuidad | El grupo nuevo debe tener 2 destinos saludables antes de retirar el anterior | Reemplaza dentro del mismo grupo, según el porcentaje mínimo |
| Permisos | Usa crear y eliminar ASG, autorizados | `StartInstanceRefresh` fue **denegado** por la SCP del Learner Lab en U2 |
| Reproducibilidad | Una sola línea del código decide la versión; Terraform hace el resto | Requiere una operación adicional al `apply` |
| Capacidad temporal | 4 instancias durante la transición | 3 instancias |
| Costo | Dos t3.micro adicionales durante algunos minutos | Una adicional |
| Retorno | Mismo mecanismo en sentido inverso | Otro refresh |

Se elige blue-green porque es la estrategia heredada de U2 que sí está permitida. Su costo es usar más capacidad temporal, y cabe en el límite de seis.

**Compatibilidad del bootstrap:** ambos paquetes usan Ubuntu 24.04, `LabInstanceProfile`, `/health` y el puerto 80, y comparten **el mismo bucket, prefijo y token**. Por eso pueden coexistir durante la transición.

## 4. Capacidad y límite de seis EC2

| Momento | Cálculo | Total |
|---|---|---|
| Operación, con el ASG en su máximo | 0 externas + 3 máximo + 2 reserva | **5 de 6** |
| Transición blue-green | 2 anteriores + 2 nuevas + 2 reserva | **6 de 6** |
| Extremo teórico de la transición, ambos grupos en su máximo | 3 + 3 | **6 de 6**, sin margen para otro reemplazo |

- La cantidad externa se comprueba con `scripts/inventario_u3.sh` en ambas regiones. Si hay **alguna** EC2 externa, no se inicia la actualización.
- Durante la transición no se ejecuta ningún ensayo ni se genera carga.
- `max_size` limita al grupo; no reserva cuota ni cuenta las instancias en término.
- Costo estimado de la sesión: menos de US$ 1 (t3.micro, ALB, IP públicas y monitoreo detallado). Es una estimación, no un consumo facturado.

## 5. Actualización: aceptación y contingencia

| Parámetro | Valor declarado |
|---|---|
| Controlador único | `terraform apply` del pipeline (`create_before_destroy`). No se opera desde la consola |
| Observador HTTP | `/api/check` cada 2 s, timeout de 5 s, sin reintentos, desde el PC del alumno |
| Observador de proveedor | ASG, instancias, destinos, alarmas y actividades cada 15 s |
| Ventana | Desde 2 min antes del `apply` hasta 5 min después de que el ASG anterior desaparezca |
| Versión y build esperados | `et` y los 12 primeros caracteres del SHA del merge evaluado |
| Aceptación | (1) 0 fallos funcionales en la ventana; (2) nunca menos de 2 destinos saludables; (3) IDs nuevos y versión nueva de la plantilla; (4) al final, todas las respuestas son `et` con el build esperado; (5) el ASG anterior ya no existe |
| Durante la transición | Es válido recibir respuestas de `v3` y de `et` |
| Detener si | Los destinos nuevos no están saludables en 15 min, quedan menos de 2 saludables, hay fallos funcionales o el inventario supera 6 |

**Contingencia:**

- Si el grupo nuevo no llega a 2 saludables, el `apply` falla **antes** de retirar el anterior, y `v3` sigue atendiendo.
- Si falla después, se cambia `app_version = "v3"` por PR y el mismo pipeline crea un grupo con el paquete U3, espera 2 saludables y retira el fallido.
- El retorno se comprueba con `/api/check`: `v3`, 200 y 2 destinos saludables.

## 6. Ensayo de demanda

| Parámetro | Valor declarado |
|---|---|
| Carga | 1 activación, 600 s, 90 %, 2 procesos, en una instancia |
| Señal esperada | ≈ (90 % + 1 %) / 2 ≈ **45 %** de promedio con 2 instancias. En U3, 70 % produjo 35 % reales, bajo el objetivo actual |
| Política | Target tracking, `ASGAverageCPUUtilization`, objetivo **40 %** |
| Periodo efectivo | 60 s, con monitoreo detallado. AWS crea las alarmas; su definición real se exporta con las evidencias |
| Calentamiento | 180 s |
| Tiempos esperados | Aumento entre t0 + 3 y t0 + 7 min · tercera instancia saludable antes de t0 + 13 min · reducción entre t0 + 20 y t0 + 35 min |
| Observación | De t0 − 2 min hasta 3 min estables con 2 instancias; máximo t0 + 45 min |
| Aceptación | Aumento 2 → 3 causado por la política, tercera instancia respondiendo `et`, retorno automático a 2 y función correcta al final |
| Si no escala | Se conserva el intento, se revisa la señal y no se cambia la capacidad a mano |

La reducción tarda más que en U3 porque target tracking reduce de forma conservadora. Con 3 instancias, el promedio con carga baja a ≈ 30 %, de modo que la evaluación de la reducción puede empezar antes de que termine la carga.

## 7. Ensayo de falla

| Parámetro | Valor declarado |
|---|---|
| Condición previa | Ensayo de demanda cerrado, 2 saludables, inventario revisado y más de 300 s desde que A pasó a `InService` |
| Falla | Una sola, desde el Portal, en la instancia receptora A: 503 en `/health` y `/api/check` |
| Detección | Target group: `/health` cada 10 s, 2 fallos |
| Controlador | ASG con salud ELB |
| Límites | Detección ≤ 1 min · actividad de reemplazo ≤ 3 min · B funcional ≤ 12 min |
| Degradación | Posible durante segundos. Las muestras con error se conservan y no se mezclan con la ventana de la actualización |
| Aceptación | A retirada por el ASG, B con otro ID, `InService`, destino saludable y `/api/check` por el ALB **con el ID de B**, `et` y el build esperado; estable por 5 min |
| Contingencia | Si B no funciona en 12 min, se registra qué falta y se consulta al docente. No se repara a mano |

## 8. No iniciar una prueba si

- Quedan menos de 60 min de sesión.
- Existen EC2 externas o el inventario más la reserva supera 6.
- La base no está saludable.
- Hay otro ensayo o despliegue abierto.
