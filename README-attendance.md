# Historial de asistencia · candidato 0.4.11

Esta rama es una prueba independiente de la versión estable. No se ha publicado una actualización firmada ni un tag de lanzamiento.

## Cambios
- Pestañas Pasar lista / Historial de asistencia.
- Todo el curso y fechas libres, filtros por alumno y estado.
- Contadores sobre registros explícitos, no sobre presencia supuesta.
- Exportación CSV de los registros filtrados y acceso al día histórico.
- Confirmar presentes pendientes (en bloque, con confirmación) sin alterar faltas ni retrasos.
- No se fabrican datos de asistencia de días anteriores.

## Prueba sin tocar los datos reales del Mac
Clona esta rama en otra carpeta y abre `dist/index.html` con Safari. Utiliza únicamente datos de prueba. No hace falta importar la base del cuaderno.
```bash
git clone --branch feature/attendance-history --single-branch https://github.com/juansantabarbara/MiCuadernoDigital.git ~/Downloads/MiCuadernoDigital_Historial_Pruebas
cd ~/Downloads/MiCuadernoDigital_Historial_Pruebas
open -a Safari dist/index.html
```
Las siguientes actualizaciones en esa copia se reciben con `git pull --ff-only`.

La versión candidata está alineada en package.json, package-lock.json, Cargo.toml, Cargo.lock tauri.conf.json y las etiquetas internas de la interfaz. Una vez comprobadas las pruebas y la interfaz, se puede fusionar a main y publicar mediante el flujo firmado habitual de MiCuadernoDigital (no se modifica el identificador de producción ni el esquema SQLite en esta rama).
