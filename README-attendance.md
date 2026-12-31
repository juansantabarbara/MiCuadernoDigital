# MiCuadernoDigital 0.4.12 · Historial de asistencia

Esta versión consolida el historial sobre la 0.4.11 estable, sin cambiar el esquema SQLite, la aplicación instalada, las credenciales ni el actualizador. La integración docente de Kanto y el trabajo autónomo se conservan; Sidecar sigue en su rama de laboratorio.

## Uso
- Asistencia > Pasar lista: seleccionar hoy u otra fecha. Los alumnos sin marca se muestran como Sin registrar.
- Confirmar presentes pendientes: requiere confirmación y no altera ninguna falta, retraso ni presencia anterior.
- Asistencia > Historial de asistencia: todo el historial, mes actual o fechas libres. Filtrar por alumno y por estado, consultar los contadores, avanzar por páginas y abrir un día para editarlo.
- Exportar CSV: incluye todos los registros que coinciden con los filtros, no solo los visibles en la página. Los datos se mantienen localmente.
- Solo se cuentan los estados P, F y R guardados. No se inventan asistencias de días pasados ni se convierte un día sin registro en falta. El porcentaje de asistencia considera los retrasos como presencia, como en la versión anterior.

Para probar, usar primero una copia o alumnado ficticio. Comprobar faltas y retrasos anteriores, exportar un intervalo y confirmar que editar un día no modifica otros registros. La actualización conserva la base de datos habitual; se recomienda la copia de seguridad interna antes de instalar.
