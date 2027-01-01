# Sidecar LAB 1 — solo datos ficticios

Aplicación de pruebas independiente basada en la interfaz real de MiCuadernoDigital 0.4.12. **No es una actualización del cuaderno del colegio.** No reemplaza la app instalada ni utiliza sus datos. Intel: iMac 2015; Apple Silicon: MacBook con procesador M. Para MacBook Intel, elegir Intel.

- Identificador, almacenamiento SQLite y preferencias separados.
- Seis alumnos de prueba. No importar datos reales.
- Asistencia e historial del Cuaderno, con cambios en ambas direcciones y detección de conflictos. El guardado exige confirmación SQLite. El borrador local permite recuperar un cambio pendiente.
- En el Mac, abrir el LAB. Con el prototipo Sidecar actualizado, lanzar `python3 secure_listener.py --cuaderno-lab` desde `prototypes/sidecar-apple`. Se mantienen los emparejamientos del laboratorio si existen.
- El puente Mac es transitorio: Python conserva el transporte TLS y el Cuaderno LAB gestiona sus propias transacciones mediante un socket exclusivamente local.
- Sin autoactualizador, sin integración Google ni publicación de datos. No usar con alumnado real todavía.
