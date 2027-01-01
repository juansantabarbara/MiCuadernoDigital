# Sidecar · laboratorio de integración en el almacenamiento real

Base: MiCuadernoDigital 0.4.12 estable. La rama de integración no se publica
como actualización y no toca los datos de ningún docente. El módulo
`src-tauri/src/sidecar/state_sync.rs` aún no está conectado a ningún comando
Tauri ni a un listener. El banco de pruebas importa literalmente la definición
SQL y `sync_normalized` de la aplicación de escritorio y utiliza solo fixtures
ficticios.

## Problema que se valida

En la 0.4.12, `save_state` normaliza y reemplaza la fotografía completa de
`app_state` (incluyendo `attendance_entries`). Una marca del iPad podría
desaparecer si el escritorio guardase después una fotografía anterior.
El coordinador propuesto:

- conserva el documento de base leído por el escritorio;
- compara las marcas de base, propuesta y autoridad actual, con revisiones
  persistentes por fecha y alumno;
- conserva las celdas que el escritorio no ha editado;
- ante conflicto de la misma celda o datos ajenos a asistencia, no guarda el
  borrador ni se inventa una resolución;
- aplica las operaciones remotas con recibo idempotente y transacción SQLite
  inmediata, actualiza el JSON y las tablas normalizadas conjuntamente;
- almacena una nueva revisión al quitar una marca para evitar reutilizar
  versiones antiguas; no fabrica presentes de días sin marca;
- calcula la asistencia de alumnos afectados a partir de registros explícitos;
  `null` representa ausencia de registros. La UI real deberá presentar este
  valor como “Sin datos” antes de desplegar.

## Siguientes etapas

1. Compilar y pasar pruebas Rust contra la estructura exacta 0.4.12.
2. Integrar IPC y gestión de borradores del escritorio (no usar el antiguo
   `save_state` y el transporte nuevo simultáneamente). Las modificaciones
   del iPad también deberán actualizar la vista sin descartar formularios
   ni ediciones del Mac.
3. Probar una compilación aislada con identificador y directorio de datos
   distintos, un dataset ficticio, sin importación del cuaderno real, sin
   actualizador de producción ni credenciales de servicios reales.
4. Integrar la autoridad TLS del Mac y autorización explícita, con
   credenciales independientes de las de laboratorio, limitación del acceso
   exclusivamente a asistencia y revisión de seguridad. Optimizar las
   escrituras remotas para no reconstruir tablas innecesarias cada vez.
5. Validar físicamente en ambos equipos, con copia de seguridad, antes de
   cualquier integración real y publicación posterior.

Esta fase se prueba en GitHub con `cargo test` en la carpeta
`tests/sidecar-storage-harness`. Los datos ficticios incluyen agenda,
observaciones, unidades y evidencia para detectar daños colaterales.
