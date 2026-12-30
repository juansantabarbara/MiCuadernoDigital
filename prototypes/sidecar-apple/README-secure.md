# Sidecar · laboratorio 2: emparejamiento

El laboratorio Bonjour/TCP v1 ya fue validado en un iMac Intel con Sequoia y un iPad Pro con iPadOS 26.5: descubrimiento, comunicación inalámbrica sin USB y reconexión automática durante la sesión. Se conserva `mac_listener.swift` para diagnosticar v1.

Esta fase nueva no utiliza la base de datos de MiCuadernoDigital. Prueba TLS estándar con huella de certificado entregada por invitación física, autorización de un solo uso, credenciales persistentes y revocación. El almacenamiento del iPad utiliza Keychain; en el Mac, la identidad y el registro de hashes se guardan en un directorio privado (permisos 700/600). No es una implementación de producción ni un permiso para exponer registros de alumnado.

## Actualización

Desde la copia del laboratorio (no la copia habitual de MiCuadernoDigital):

```bash
cd ~/Downloads/MiCuadernoDigital_Sidecar
git status --short
git pull --ff-only origin sidecar/ventura-lab
```

La firma personal de Xcode en el archivo de proyecto no se modifica en este cambio. Si Git informa de un conflicto, no fuerces el pull.

## Prueba

Detén el laboratorio v1 (Ctrl+C). En la copia de Sidecar:

```bash
cd prototypes/sidecar-apple
python3 test_tls.py
python3 secure_listener.py --pair
```

El Mac publica `MiCuadernoDigital Seguro` y muestra un código QR de un solo uso válido durante cinco minutos. No compartas la invitación mientras esté vigente. Para el QR, maximiza Terminal; también puedes copiar y pegar el código MCD2 completo en la nueva app.

Abre el proyecto Xcode habitual, selecciona el iPad y pulsa Run, conservando el Team configurado. Abre el nuevo laboratorio en el iPad, concede cámara y red local, y escanea la invitación. El Mac debe mostrar `[EMPAREJADO]` y después `[PING TLS OK]`.

Para probar la persistencia, detén el servidor y arráncalo **sin** la opción de emparejamiento:

```bash
python3 secure_listener.py
```

El iPad debe reconectar sin repetir la autorización. Cierra completamente la app y vuelve a abrirla para verificar que el llavero conserva la credencial.

Para revocar todos los dispositivos, detén antes el servidor y ejecuta:

```bash
python3 secure_listener.py --revoke-all
```

En el iPad, «Olvidar Mac» elimina la credencial local. Para emparejar de nuevo, arranca el Mac con `--pair`.

## Alcance

Se prueba el enlace en la misma red local, no todavía entre redes independientes. La implementación temporal del servidor utiliza Python y OpenSSL del sistema para probar TLS antes de integrar la autoridad del Mac en Tauri. TLS y el almacén de autorización deben revisarse antes de abrir acceso a SQLite. El simulador/compilación de CI no sustituye la prueba del iPad físico.
