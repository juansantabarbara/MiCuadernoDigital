# MiCuadernoDigital 0.4.11 — integración docente de Academia Kanto

Consolidación de los parches de la copia docente 6.5.9–6.8.0 sobre la revisión estable 0.4.10. El juego es independiente; las versiones 6.8.1, 6.9.0 y 6.9.1 no requieren otro parche del cuaderno. No se incluyen recursos, música, partidas ni datos del juego. Tampoco se despliega el servidor web con esta actualización.

- Alumnado: tres niveles independientes (lectura, comprensión, matemáticas), seguimiento de actividad, revisión de bloques y vista de grupo.
- Evaluación: propuestas curriculares de 5.º/6.º, incorporación sin duplicados, observaciones y valoración manual, respuestas abiertas por capítulo. No se convierte actividad en nota automáticamente.
- El enlace usa la autorización docente de Aula Pro ya conservada en el llavero y la API HTTPS existente. Si la API falta o está desactualizada, se comunica el error: no se crean partidas, vínculos ni calificaciones ficticias. Para usar esta fase se necesita la API docente del piloto 6.8.0 y las tablas previas del servidor.
- No se cambia el identificador de la app, el esquema SQLite, la configuración de Google Calendar, la clave ni el endpoint del actualizador. La copia de prueba anterior conserva sus datos separados; no se migran automáticamente.
- El historial de asistencia y Sidecar se publicarán de forma independiente.

## Comprobación

Prueba primero con una cuenta ficticia ya vinculada a Aula Pro. Actualiza la ficha, comprueba los tres niveles, consulta la vista de grupo, busca evidencias curriculares y verifica que una propuesta incorporada no se vuelve a ofrecer. Las respuestas abiertas se valoran manualmente. Exporta una copia del cuaderno antes de instalar cualquier actualización.
