# Plan U3: monitoreo, autoescalamiento y remediación automática (E01 y E02)

> Plan declarado y commiteado **antes** de ejecutar los ensayos. La hora del commit lo acredita. Los límites y criterios de aceptación de este documento no se ajustan después de ejecutar.
>
> Alumno a007 · curso c50 (por confirmar) · X = 7 · región us-east-1 · cuenta AWS Academy Learner Lab.

## 1. Arquitectura y relación entre componentes (E01)

| Componente | Función en U3 | Fuente o controlador |
|---|---|---|
| ALB `na-u2-c50-a007-alb` (heredado) | Entrada HTTP 80, limitada a los orígenes autorizados | Terraform |
| Target group `na-u2-c50-a007-tg` (heredado) | Comprueba `/health` cada 10 s; 2 fallos = destino no saludable | ELB |
| ASG `na-u3-c50-a007-asg` (nuevo) | Mínimo 2, inicial 2, máximo 3; salud **ELB**; gracia 300 s | **Controlador de capacidad y de reemplazo** |
| Launch Template `na-u3-c50-a007-lt` (nuevo) | Ubuntu 24.04, t3.micro, IMDSv2, `LabInstanceProfile`, monitoreo detallado, Portal U3 **0.1.2** (actualizado el 10-12-2026 por la corrección docente; antes de los ensayos) | Terraform |
| Políticas `pol-aumentar` / `pol-reducir` (nuevas) | Escalamiento por pasos: +1 / −1 | Alarmas CloudWatch |
| Alarmas `alarma-cpu-alta` / `alarma-cpu-baja` | **Acción automática** sobre las políticas | CloudWatch |
| Alarma `alarma-destino-no-saludable` | **Informativa** (sin acciones) | CloudWatch |
| Panel `na-u3-c50-a007-panel` | CPU, capacidad, salud, solicitudes, alarmas y eventos del ASG | CloudWatch |
| Regla EventBridge + log group | Registra lanzamientos y terminaciones del ASG fuera de las instancias | EventBridge |
| Bucket `na-u3-c50-a007-coord-7391` (nuevo) | Coordinación del Portal: token, bloqueo de ensayo y eventos | S3 privado |
| Observador independiente | `/api/check` cada 2 s y consultas AWS cada 15 s desde el PC del alumno | Scripts `scripts/*_u3.sh` |

**Relación condición → acción:**

- **Demanda.** Carga CPU → sube `CPUUtilization` promedio del ASG → `alarma-cpu-alta` → `pol-aumentar` → el ASG lanza una instancia desde el Launch Template → se registra en el target group.
- **Retirada de la carga.** Baja la CPU → `alarma-cpu-baja` → `pol-reducir` → el ASG termina una instancia, sin bajar del mínimo.
- **Falla.** `/health` responde 503 → el target group marca el destino como no saludable → el ASG, que usa salud ELB, marca la instancia como *Unhealthy* y la **reemplaza**.

La alarma informativa solo avisa; no es la que repara.

## 2. Matriz de señales (E01)

| Señal | Clase | Fuente y unidad | Dimensión o recurso | Agregación y periodo | Umbral o condición | Decisión asociada | Criticidad | Impacto operativo | Pertinencia |
|---|---|---|---|---|---|---|---|---|---|
| CPU promedio del grupo | Demanda | `AWS/EC2 CPUUtilization`, % | `AutoScalingGroupName` | Promedio, 60 s (monitoreo detallado) | ≥ 25 % en 2 de 3 periodos | **Acción automática:** +1 instancia | Media | Saturación y lentitud si falta capacidad | Es la demanda que produce el generador del paquete (CPU) |
| CPU promedio del grupo | Demanda | Ídem | Ídem | Promedio, 60 s | < 12 % durante 5 periodos | **Acción automática:** −1 instancia (mínimo 2) | Baja | Costo de capacidad ociosa | Devuelve la capacidad base tras la carga |
| Salud ELB del destino | Salud | Health check del TG, código HTTP | Cada instancia en el TG | 2 fallos consecutivos cada 10 s | `/health` ≠ 200 | **Acción automática:** el ASG reemplaza la instancia | Alta | Instancia que no atiende; menos capacidad | Detecta la falla del paquete (503 persistente) |
| Destinos no saludables | Salud | `AWS/ApplicationELB UnHealthyHostCount`, cantidad | TargetGroup + LoadBalancer | Máximo, 60 s | ≥ 1 en 1 periodo | **Alarma informativa** (sin acción) | Alta | Aviso al operador | Trazabilidad de la detección en el panel |
| Capacidad deseada / en servicio | Capacidad | `AWS/AutoScaling`, cantidad | `AutoScalingGroupName` | Máximo, 1 min | Deseada ≠ en servicio | Panel (sin acción) | Media | Muestra transiciones | Comprueba el efecto de la política |
| Comprobación funcional | Función | `GET /api/check` por el ALB, HTTP | Endpoint del ALB | Cada 2 s, timeout 5 s | 200, `functional: true`, versión `v3` | Criterio de aceptación (sin acción) | Alta | El servicio responde | Es la comprobación funcional del paquete |
| Errores 5XX | Función | `AWS/ApplicationELB HTTPCode_Target_5XX_Count` | TG + ALB | Suma, 60 s | > 0 | Panel (sin acción) | Media | Degradación visible | Cuantifica el impacto de la falla |

**Ausencia de datos:** las alarmas de CPU usan `treat_missing_data = missing`, de modo que la falta de datos no se interpreta como CPU baja. Un hueco en el panel no equivale a 0 ni a estado saludable.

**Por qué escalamiento por pasos y no seguimiento de objetivo (target tracking):** con target tracking, AWS crea sus propias alarmas: 3 periodos para aumentar y 15 para reducir. La reducción tardaría al menos 15 minutos y no se pueden declarar los periodos. Con alarmas propias se fijan periodo, datapoints y umbral, compatibles con la carga máxima de 300 s y con la sesión del laboratorio.

## 3. Capacidad y límite de seis EC2 (E02)

| Concepto | Valor | Justificación |
|---|---|---|
| Inicial / mínima / máxima | 2 / 2 / 3 | Una instancia por zona; margen de +1 para demostrar el crecimiento |
| EC2 ajenas al ASG | 0 (se verifica con `scripts/inventario_u3.sh` antes de cada ensayo) | — |
| Reserva de reemplazo | 2 | Política de mantenimiento con 100 % mínimo y 150 % máximo: un reemplazo lanza antes de terminar (+1). Se reserva +1 adicional por rebalanceo entre zonas |
| Peor caso | 0 + 3 (máximo) + 2 (reserva) = **5 ≤ 6** | El Portal exige `EC2 ajenas + máximo + reserva ≤ 6` |
| Tipo y vCPU | t3.micro, 2 vCPU por instancia; máximo 3 × 2 = 6 vCPU (5 × 2 = 10 en el peor caso) | Dentro de los límites del Learner Lab |
| Costo estimado | Menos de US$ 0,50 por sesión de 2 h: 2–3 t3.micro, ALB, monitoreo detallado y 3 alarmas | Se revisa el saldo antes de cada ensayo; puede venir con retraso |

**Atributos:** Terraform administra el mínimo, el máximo, la plantilla, la salud, la gracia, las métricas y la política de mantenimiento. El controlador de escalamiento administra la **capacidad deseada**. Por eso `desired_capacity` está en `ignore_changes`: un `apply` posterior no deshace un ajuste legítimo.

## 4. Ensayo de demanda (E02 → E05)

| Parámetro | Valor declarado |
|---|---|
| Generador | Botón **Generar carga** del Portal (CPU en la instancia receptora) |
| Intensidad | 2 procesos × 70 % ≈ 70 % de la CPU de una t3.micro (2 vCPU) |
| Duración | 300 s (una activación, máximo del paquete) |
| Promedio esperado del grupo | ≈ (70 % + ~2 %) / 2 ≈ **36 %** con 2 instancias, sobre el umbral de 25 % |
| Métrica y política | CPU promedio del ASG, 60 s; ≥ 25 % en 2 de 3 min → +1; < 12 % durante 5 min → −1 |
| Calentamiento | 180 s (políticas y `default_instance_warmup`) |
| Tiempos esperados (t0 = inicio de la carga) | Alarma alta entre t0 + 3 y t0 + 5 min · nueva instancia sana entre t0 + 6 y t0 + 10 min · fin de la carga en t0 + 5 min · reducción entre t0 + 11 y t0 + 20 min |
| Observación | Registro desde t0 − 2 min hasta que vuelva a 2 instancias + 3 min estables (máximo t0 + 30 min) |
| Aceptación | (1) actividad del ASG de aumento con causa `alarma-cpu-alta`; (2) deseada 2 → 3 sin ajuste manual; (3) la nueva instancia queda InService, con destino sano, y responde `/api/check` 200 con su ID; (4) tras la carga, actividad de reducción con causa `alarma-cpu-baja` y deseada 3 → 2, nunca menos de 2; (5) estado final: 2 destinos sanos y `/api/check` 200 `v3` |
| Si no escala | Se conserva el intento, se registra la CPU observada y se revisa el plan con el docente antes de repetir. No se cambia la capacidad a mano |

## 5. Ensayo de falla (E02 → E06)

| Parámetro | Valor declarado |
|---|---|
| Condición previa | Ensayo de demanda cerrado y base restablecida: 2 instancias sanas, sin ensayo abierto, inventario ≤ 6 con reserva |
| Recurso y condición | Una instancia InService y sana (la que recibe la confirmación), **después de 300 s de gracia desde InService** (se verifica en la actividad del ASG). Botón **Iniciar falla controlada** → 503 persistente en `/health` y `/api/check` |
| Señal que la detecta | Health check del TG (`/health`, 10 s × 2) |
| Controlador y acción | ASG con salud ELB → instancia *Unhealthy* → reemplazo (lanza la sustituta y termina la afectada) |
| Límites | Detección (t1 − t0) ≤ 1 min · inicio de la corrección (t2 − t0) ≤ 3 min · sustituta funcional (t5 − t0) ≤ 12 min |
| Degradación tolerada | Hasta ~30 s de respuestas 503 de la instancia afectada mientras el ALB la retira. Se conservan todas en el registro. La otra instancia sigue atendiendo |
| Aceptación | Instancia afectada terminada por el ASG (actividad con causa de salud); sustituta con **ID distinto**, InService y con destino sano; `/api/check` 200 `v3` con el ID de la sustituta; 2 destinos sanos al final |
| Contingencia | Si no hay reemplazo en 12 min: se registra la hora, se consulta al docente y no se repara a mano. Si el fin de la sesión obliga a intervenir, se registra qué se hizo y cuándo, y ese resultado no se atribuye al mecanismo automático |

## 6. Registro y condiciones de detención (ambos ensayos)

| Aspecto | Declaración |
|---|---|
| ID de ensayo | El que asigna el Portal al iniciar; se anota con la hora UTC |
| Observador HTTP | `scripts/observar_http_u3.sh`: `/api/check` cada 2 s, timeout 5 s, sin reintentos. Tolerancia de cobertura: brecha máxima de 5 s |
| Observador de proveedor | `scripts/observar_asg_u3.sh`: ASG, destinos y alarmas cada 15 s, más la última actividad de escalamiento |
| Panel | CloudWatch `na-u3-c50-a007-panel` (periodo de 60 s; la consulta más frecuente no crea muestras nuevas) |
| Exportación | `scripts/exportar_ensayo_u3.sh`: métricas por minuto, historial de alarmas, actividades del ASG, eventos de EventBridge y eventos del Portal |
| Archivo | `evidencias/<id_ensayo>/` en el PC del alumno, independiente de las instancias afectadas |
| Detener o no iniciar | Menos de 60 min de sesión restante · inventario + reserva > 6 · otro ASG con capacidad · base no sana · saldo insuficiente |

## 7. Autorización docente

- [ ] Plan enviado al docente: fecha y hora UTC ______
- [ ] Autorizado sin cambios / con adaptación: ______
