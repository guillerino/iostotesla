# 06 — Limitaciones Conocidas y Desinstalación Completa

## 1. Limitaciones conocidas

1. **DRM / Contenido protegido (FairPlay / HDCP):** Apps de streaming protegidas (Apple TV+, Netflix, Disney+, etc.) bloquean la captura de vídeo y audio en `replayd`. La pantalla se verá negra o sin audio. TeslaCast no elude DRM.
2. **Confirmación inicial de ReplayKit:** En iOS 16, el daemon `replayd` exige que el usuario confirme el inicio del *Broadcast* una vez mediante `RPSystemBroadcastPickerView` o Centro de Control. Con el iPhone siempre encendido y conectado a corriente, la sesión permanece activa tras confirmarla.
3. **Límite de memoria de la extensión (~50 MB):** El `SampleHandler` incluye un limitador de FPS dinámico (>32 MB → 15 FPS; >38 MB → 8 FPS) para evitar cierres por Jetsam.
4. **Audio WebRTC vs WebSocket PCM:** El `SampleHandler` actual envía audio interno PCM de 48 kHz (`0x02`) para máxima ligereza sin depender de `libopus` en Xcode. El cliente web lo reproduce vía Web Audio API en `/ws/audio`. Si en una fase posterior se desea Opus dentro de la propia pista WebRTC (`0x03`), el servidor `teslacast-server` ya tiene el soporte RTP Opus preparado.
5. **Restricción de conducción en Tesla:** Cuando el Tesla sale de **Park**, su navegador puede pausar/restringir vídeo y animaciones. Esto es intencional y no debe intentar evadirse.
6. **Almacenamiento limitado en el iPhone 8:** Actualmente hay **3,5 GiB libres** en `/private/var`. Evita almacenar grabaciones locales o logs sin rotación.
7. **Entorno de compilación local:** Este PC Windows 11 no tiene `git`, `gh`, macOS ni Xcode; la compilación se ejecuta en GitHub Actions (`ubuntu-latest` + `macos-latest`).

---

## 2. Procedimiento de desinstalación completa (100 % reversible)

En el iPhone por SSH:

```sh
sh ~/teslacast-staging/uninstall.sh
```

Este script:
1. Elimina los flags temporales (`/var/tmp/teslacast_keepawake.on`, `/var/tmp/teslacast_audio_tap.on`).
2. Descarga y borra `/Library/LaunchDaemons/com.teslacast*.plist`.
3. Detiene `teslacast-server-ios-arm64`, el servidor anterior `teslacast-server-darwin-arm64` e `iphonetd`.
4. Desinstala `com.teslacast.daemon`, `com.teslacast.helper` y `com.teslacast.audiotap` mediante `dpkg -P`.
5. Elimina `/opt/teslacast`, `/etc/teslacast`, `/var/log/teslacast*` y `~/teslacast-staging`.
6. Recarga SpringBoard (`sbreload`).

Finalmente, elimina la app **TeslaCast** desde la pantalla de inicio (o desde TrollStore si la instalaste allí).
