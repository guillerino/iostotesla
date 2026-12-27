# TeslaCast — Control Remoto y Streaming de iPhone 8 desde Navegador Tesla

Solución completa, reversible y compilable **sin Mac** (mediante GitHub Actions) para visualizar la pantalla, controlar mediante gestos táctiles y escuchar el audio interno de un **iPhone 8 (iOS 16.6.1, Dopamine RootHide)** desde el navegador Chromium integrado de un Tesla (únicamente con el vehículo estacionado en **Park**).

---

## Estado del proyecto

- ✅ **Fase 1 — Auditoría SSH real del iPhone 8:** Completada ([`docs/01-device-audit.md`](docs/01-device-audit.md)).
- ✅ **Fase 2 — Investigación y arquitectura (priorizando ReplayKit):** Completada ([`docs/02-research-and-architecture.md`](docs/02-research-and-architecture.md)).
- ✅ **Fases 3–5 — Código fuente, pruebas de viabilidad, scripts y CI sin Mac:** Implementados en el repositorio.
- ⏳ **Compilación en GitHub Actions y pruebas reales en iPhone 8 + Tesla:** Pendientes de ejecutar tras subir el repo a GitHub ([`docs/05-testing-checklist.md`](docs/05-testing-checklist.md)).

## Estructura del repositorio

```text
├── .github/workflows/build.yml          # CI sin Mac (Go arm64 + roothide/theos + xcodebuild/ldid)
├── docs/
│   ├── 01-device-audit.md               # Auditoría real por SSH (sin credenciales)
│   ├── 02-research-and-architecture.md  # Evaluación de proyectos, ReplayKit y NAT/CGNAT
│   ├── 03-installation-and-build.md     # Compilación CI e instalación en Dopamine RootHide
│   ├── 04-usage-and-security.md         # Uso en Tesla, acceso por Internet y seguridad
│   ├── 05-testing-checklist.md          # Matriz de pruebas F3 y F6
│   └── 06-limitations-and-uninstall.md  # Limitaciones y desinstalación 100 % reversible
├── feasibility-tests/                   # Pruebas independientes (Fase 3)
│   ├── 01-replaykit-ext/                # Prueba vídeo + .audioApp + sync A/V + RAM
│   ├── 02-touch-hid/                    # Prueba inyección táctil IOHIDEvent
│   ├── 03-screen-capture-fallback/      # Fallback CARenderServer + IOSurface
│   ├── 04-mediaserverd-audio-tap/       # Fallback audio interno en mediaserverd
│   └── 05-daemon-persistence/           # LaunchDaemon RootHide + script verificación
├── ios/
│   ├── app/                             # TeslaCast.app + TeslaCastBroadcast.appex (XcodeGen)
│   ├── daemon/                          # iphonetd (HID multitouch + keep-awake + telemetría)
│   └── tweak/                           # TeslaCastHelper (keep-awake reversible en SpringBoard)
├── server/                              # teslacast-server (Go puro: WebRTC, WS, Audio, MJPEG, Auth)
├── web/                                 # Interfaz web ligera optimizada para Tesla Chromium
└── scripts/                             # setup-ssh-key, deploy, token, healthcheck, stop, uninstall
```

## Inicio rápido

1. Sube este repositorio a un repo **privado** en GitHub y lanza el workflow **Build TeslaCast (No-Mac CI)**.
2. Descarga los artifacts compilados (`teslacast-server-ios-arm64`, `teslacast-roothide-arm64`, `teslacast-ios-app-arm64`). No uses el antiguo servidor `darwin-arm64`, que se compiló para macOS.
3. Sigue [`docs/03-installation-and-build.md`](docs/03-installation-and-build.md) para desplegar por SSH (usando tu clave Ed25519 y un token generado localmente).
4. Configura acceso remoto seguro con HTTPS + TURN/coturn según [`docs/04-usage-and-security.md`](docs/04-usage-and-security.md).

## Seguridad

- Ninguna contraseña ni token está guardado en el código.
- Autenticación obligatoria por token (`TESLACAST_AUTH_TOKEN`).
- Daemons e ingesta interna ligados exclusivamente a `127.0.0.1`.
- Parada y revocación inmediata con `scripts/stop-and-revoke.sh`.
