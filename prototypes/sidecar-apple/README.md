# Sidecar · Laboratorio 1 (Ventura)

Prototipo aislado de MiCuadernoDigital. **No es una versión de producción:** no autentica dispositivos, no abre SQLite y no intercambia datos personales. Solo envía MCD1 y comprueba la respuesta OK01. No expongas el puerto fuera de la red local.

## 1. Comprobar el iMac

```bash
sw_vers -productVersion
sysctl -n hw.model
xcodebuild -version
```

En Ventura 13.5+ Apple admite Xcode 15.2; el proyecto se ha adaptado al formato anterior a Xcode 16 y a iPadOS 16 como despliegue mínimo. La instalación y depuración en un iPad con un sistema más reciente dependen de la versión concreta del dispositivo y Xcode. No se presupone que cualquier iPad actualizado se pueda depurar.

## 2. Mac: iniciar el laboratorio

Desde la raíz del repositorio:

```bash
cd prototypes/sidecar-apple
xcrun swift mac_listener.swift
```

Debe verse `[LISTO] Bonjour: MiCuadernoDigital Laboratorio._micuaderno._tcp` con un puerto dinámico. No es necesario iniciar Tauri, Node ni MiCuadernoDigital. Mantén abierta la terminal. Si macOS pregunta por conexiones entrantes, permite las del laboratorio para el ensayo. No desactives el firewall.

Opcionalmente, desde otra terminal, comprueba el anuncio:

```bash
dns-sd -B _micuaderno._tcp local.
```

Pulsa Ctrl+C para terminar la búsqueda, sin detener la primera terminal.

## 3. iPad: instalar y verificar

Abre en Xcode el proyecto `MiCuaderno Sidecar/MiCuaderno Sidecar.xcodeproj`. Selecciona el target de la aplicación, tu equipo en Signing & Capabilities y como destino el iPad conectado por USB (si lo pide, acepta confiar en el Mac y habilita modo desarrollador en el iPad). Xcode requiere una cuenta de desarrollador para firmar el despliegue en un dispositivo real. No cambies la versión de producción del cuaderno.

Ejecuta con el botón Run. Acepta el permiso de red local. En la primera prueba usa ambos dispositivos en la misma red Wi-Fi doméstica.

- Aparece **MiCuadernoDigital Laboratorio** en Macs cercanos.
- Toca el Mac: debe aparecer **Conexión de prueba verificada**, latencia y contador creciente; la terminal muestra PING OK.
- Toca Desconectar: deja de enviar pings.
- Toca el Mac de nuevo y detén el listener (Ctrl+C). Debe mostrar pérdida de enlace.
- Vuelve a lanzar el script: al reaparecer el mismo servicio, debe reconectar si sigue seleccionado.
- Pon la app en segundo plano y vuelve: debe retomar la búsqueda.
- Después ensaya con redes distintas, Wi-Fi y Bluetooth activos, sin suponer que el transporte peer-to-peer está garantizado por el hardware o los parches de OpenCore.

Si algo falla, copia el mensaje literal del Mac/iPad. La prueba sólo verifica descubrimiento y transporte de prueba; no hay emparejamiento persistente.

## Prueba automatizada del listener

En macOS con Xcode/Swift y Python 3:

```bash
xcrun swiftc mac_listener.swift -o /tmp/mcd-sidecar-lab
python3 smoke_test.py /tmp/mcd-sidecar-lab
```

## Siguientes etapas

1. Confirmar descubrimiento y transporte entre los dispositivos reales.
2. Emparejamiento con aprobación explícita en el Mac, identidad duradera, canal cifrado/autenticado, revocación y reconexión segura.
3. Integrar el servicio en Tauri, mantener SQLite exclusivamente en el Mac y aplicar cambios transaccionalmente sin que un snapshot obsoleto del escritorio deshaga cambios del iPad.
4. Aula/asistencia y observaciones; más adelante evidencias y planes.
