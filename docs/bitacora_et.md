# Bitácora del Examen Transversal

Registro de intentos, errores y decisiones. Horas en UTC del 22-12-2026. Los criterios de aceptación son los de `docs/plan_et.md` y no se modificaron.

## Intento 1 del reemplazo (ejecución u3-infra #14, commit `1dac33a`): no aceptado

| Hora | Hecho | Fuente |
|---|---|---|
| 04:57:37 | Inicio del observador, ventana `reemplazo` | `observador_et.py` |
| 05:00:56 | Comienza el `apply` autorizado | Runner |
| 05:17:05 | El `apply` termina con error: el grupo `et` no alcanzó 2 destinos saludables | Runner |
| 05:30:52 | 998 muestras HTTP, 0 fallos; `v3` sigue atendiendo con 2 destinos saludables | Observador |
| 05:35:45 | Diagnóstico por SSM en `i-08b5081390cd2617a` | `diagnostico.txt` |
| 05:36:06 | Contención: `na-u3-c50-a007-asg-et` pasa a 0/0/0; `v3` no se modifica | `contencion.txt` |

**Causa comprobada.** `status=203/EXEC`, *Permission denied* sobre `/opt/nexoandes/venv/bin/python`. La plantilla ET 1.0.0 usa `umask 027` y crea el venv como `root:root 0750`, pero el servicio corre con el usuario `nexoandes`. No incluye las dos órdenes de permisos que el paquete U3 0.1.2 sí trae.

**Qué funcionó.** La condición de `min_elb_capacity` impidió retirar `v3` sin sustitutas saludables. No hubo interrupción.

**Qué no se cumplió.** No hubo reemplazo ni versión `et` funcional. Mientras el grupo `et` reciclaba instancias, el target group llegó a registrar 6 destinos, incluidos los que estaban en retiro. Por eso se contuvo el grupo antes de corregir.

**Decisión.** Conservar `v3` y corregir por código, sin editar el archivo docente: Terraform agrega al `user_data` las mismas dos órdenes de la 0.1.2. Una precondición y una prueba impiden desplegar sin ellas. El reintento usa un ASG con nombre nuevo (`asg_revision = 2`).

## Cambio del observador

Antes del intento 1, los observadores en Bash atrasaron el PC: hubo brechas de 3 a 8 s entre las 04:27 y las 04:31. Se reemplazaron por `scripts/observador_et.py`, con la misma cadencia y el mismo timeout declarados. El registro previo se conserva en `evidencias/et/actualizacion/` y no forma parte de la ventana evaluada.
