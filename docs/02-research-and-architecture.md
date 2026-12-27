# 02 — Investigación Técnica, Evaluación de Proyectos y Arquitectura

## 1. Investigación de Proyectos de Código Abierto

Se evaluaron proyectos activos y de referencia relevantes para captura de pantalla, control táctil HID, audio interno, streaming WebRTC/VNC y acceso remoto desde navegador en iOS 16 con Dopamine RootHide.

| Proyecto | Licencia | Funcionalidad principal | Reutilizable | Limitaciones | Compatibilidad iOS 16 + RootHide | Modificaciones necesarias |
|---|---|---|---|---|---|---|
| [`owngoal-dev/TrollVNC`](https://github.com/owngoal-dev/TrollVNC) | GPLv2 | Servidor VNC + WebSockets/noVNC (HTTP/HTTPS/WSS), control táctil/scroll, escalado, límite FPS, rotación, compilación en GitHub Actions | Referencia de captura de pantalla, inyección de eventos, mapeo de rotación y workflow CI `roothide` | **Sin audio.** Protocolo VNC/RFB consume más ancho de banda y tiene mayor latencia que H.264/WebRTC en redes celulares | **Sí.** Incluye builds explícitos `packages-roothide` y `rootless` | No cubre audio interno; útil como fallback visual/diagnóstico o referencia |
| [`ryannair05/AudioSnapshotServer2`](https://github.com/ryannair05/AudioSnapshotServer2) | MIT | Tweak inyectado en `mediaserverd` que captura el audio mix del sistema y envía métricas FFT por UDP (`127.0.0.1:44333`) | Patrón exacto de hook en `mediaserverd` para iOS 15–16/17 y parada automática sin clientes | Envía FFT/waveform (no PCM crudo) para visualizadores | **Sí** (diseñado para iOS 15–17.5 rootless; adaptable a `roothide`) | Adaptar para enviar frames PCM (o usar ReplayKit `.audioApp` como vía principal) si falla ReplayKit |
| [`HaishinKit/HaishinKit.swift`](https://github.com/HaishinKit/HaishinKit.swift) | BSD-3-Clause | Librería Swift de streaming en vivo desde ReplayKit (H.264/AAC vía VideoToolbox/AudioToolbox) con RTMP, SRT y WHIP (alpha) | Arquitectura de pipeline `CMSampleBuffer` → H.264/AAC | Enfoque RTMP/SRT; WHIP está en alpha; peso de dependencias en extensión de 50 MB | **Sí** (iOS 16 estándar con ReplayKit) | Para máxima ligereza en la `.appex` se implementa codificador directo VideoToolbox + socket IPC local |
| [`AlexxIT/go2rtc`](https://github.com/AlexxIT/go2rtc) | MIT | Gateway de streaming en Go (WebRTC/WHEP, MSE/fMP4, H.264, Opus, MJPEG, RTSP) | Referencia/opción alternativa de gateway WebRTC/MSE | No incluye autenticación de control táctil ni mapeo de gestos | **Sí** (compila como binario Go `darwin/arm64`) | Se implementa un servidor Go compacto con `pion/webrtc` para integrar vídeo, audio, auth y canal táctil en un solo binario |
| [`bluenviron/mediamtx`](https://github.com/bluenviron/mediamtx) | MIT | Servidor media Go (WebRTC/WHEP, LL-HLS, RTSP/RTMP) | Alternativa madura si se desea desacoplar el transporte media | No gestiona eventos táctiles ni sesión unificada de control | **Sí** (`darwin/arm64`) | Exigiría proceso adicional; nuestro servidor `teslacast-server` unifica streaming + control + UI |
| [`iolate/SimulateTouch`](https://github.com/iolate/SimulateTouch) / forks modernos | MIT/varios | Inyección de eventos multitáctiles vía `IOHIDEventCreateDigitizerEvent` + `BackBoardServices` | Patrón clásico de síntesis `IOHIDEvent` | Repositorio original antiguo; algunos helpers cambian firmas entre versiones de iOS | Requiere compilación `arm64` y entitlements de `platform-application` | Implementar helper limpio `hid_injector.m` usando APIs de `IOKit.framework` vigentes en iOS 16 |
| [`pion/webrtc`](https://github.com/pion/webrtc) | MIT | Implementación WebRTC 100 % en Go (sin CGo) | Stack WebRTC completo (H.264 RTP, Opus, DataChannel, ICE/STUN/TURN) | Sin codificación H.264 integrada (perfecto: codificamos en hardware A11 vía VideoToolbox) | **Excelente** (cross-compila desde Windows/Linux/macOS a `darwin/arm64`) | Ninguna; se integra directamente en `server/` |
| `cloudflared` (Cloudflare Tunnel) | Apache 2.0 | Túnel HTTPS/WSS saliente sin abrir puertos ni depender de IP pública | Acceso remoto seguro a UI, autenticación y signaling WebSocket | **No proxea WebRTC UDP estándar**; además, streaming de vídeo continuo infringe ToS gratuitos de proxy HTTP | N/A (puede correr en un mini-PC/NAS/VPS o Raspberry Pi en casa) | Usar **solo para signaling/UI**, y WebRTC directo/TURN (p. ej. `coturn` / Cloudflare Realtime TURN) o Tailscale/WireGuard para media |

---

## 2. Prioridad de Investigación: ReplayKit en iOS 16.6.1

### 2.1 Capacidades verificadas en ReplayKit
1. **`RPScreenRecorder`**: Solo captura la propia app en procesos estándar. Para capturar otras aplicaciones hace falta una *Broadcast Upload Extension* o entitlements privados de `replayd`.
2. **`RPBroadcastSampleHandler` (`ReplayKit` Broadcast Upload Extension `.appex`)**:
   - Recibe muestras reales de todo el sistema a través del daemon `replayd` (confirmado presente en `/rootfs/usr/libexec/replayd` con entitlements `com.apple.backboardd.replayClone`, `com.apple.coreaudio.private.SystemWideTap`, `com.apple.private.audio.interprocess-tap`).
   - Tipos de `CMSampleBuffer` (`RPSampleBufferType`):
     - **`.video`**: Fotogramas NV12 (`CVPixelBuffer`) sincronizados con el compositor del sistema. **Persiste al cambiar de aplicación.**
     - **`.audioApp`**: Audio interno del sistema (aplicaciones, música, reproductores no protegidos por DRM).
     - **`.audioMic`**: Audio del micrófono (opcional, configurable).
   - **Sincronización A/V:** Tanto `.video` como `.audioApp` comparten marcas de tiempo (`PTS` en `CMTime`) del mismo reloj de `replayd`.
3. **Límite estricto de memoria (~50 MB Jetsam)**:
   - En iOS 16, las extensiones `RPBroadcastSampleHandler` son terminadas inmediatamente por Jetsam si superan ~50 MB de *memory footprint*.
   - **Regla arquitectónica crítica:** **NO ejecutar WebRTC ni servidores pesados dentro de la `.appex`.** La extensión debe ser ultrafina: recibir `CVPixelBuffer` → escalar/codificar H.264 hardware con `VTCompressionSession` (VideoToolbox A11) → enviar NAL units Annex-B + PCM `.audioApp` por socket local `127.0.0.1:47100` al daemon Go/RootHide.
4. **¿Se puede iniciar sin intervención manual?**
   - En **iOS 16 stock**: **NO.** `replayd` y `SpringBoard` exigen confirmación explícita del usuario mediante `RPSystemBroadcastPickerView` o el módulo de Centro de Control (`ReplayKitModule.bundle`).
   - Con **Dopamine RootHide (jailbreak)**:
     - **Modo seguro / fiable (primario):** Mostrar `RPSystemBroadcastPickerView` al iniciar una vez; dado que el iPhone permanece **siempre encendido y conectado a corriente**, una sola confirmación mantiene el broadcast activo durante horas o días.
     - **Modo semiautónomo (experimental en Fase 3):** Se puede disparar el botón interno del `RPSystemBroadcastPickerView` programáticamente y, con el tweak opcional `TeslaCastHelper` en `SpringBoard`, asistir/confirmar el diálogo del sistema. **Debe probarse en el iPhone 8 real antes de depender de ello.**
5. **Restricciones de DRM y contenido protegido**:
   - Contenidos protegidos con **FairPlay / HDCP** (Netflix, Apple TV+, Disney+, ciertos vídeos de `AVPlayer` protegidos) son bloqueados por hardware/OS en `replayd` (pantalla negra y/o audio silenciado). Ninguna API de ReplayKit ni captura de framebuffer estándar debe intentar evadir DRM.
   - La mayoría de apps no-DRM (navegador, mapas, apps domésticas, menús, notificaciones, música local/streaming no-DRM) sí funcionan.
6. **Duración prolongada y pantalla siempre encendida**:
   - Con el iPhone conectado a corriente y `auto-lock` desactivado (mediante ajuste del sistema + aserción `IOPMAssertion` en el daemon), la captura puede mantenerse activa continuamente.
   - Se recomienda **720×1280 @ 24–30 FPS, 1,5–2,5 Mbps** (o `540×960` en redes celulares débiles) para evitar sobrecalentamiento del A11 Bionic y mantener estable el bitrate en el Tesla.

### 2.2 Alternativa / Plan B si ReplayKit falla o corta
- **Vídeo:** Daemon con entitlement `com.apple.QuartzCore.get-client-port` llamando a `CARenderServerRenderDisplay` hacia un `IOSurface` reutilizable (ver `feasibility-tests/03-screen-capture-fallback`).
- **Audio interno:** Tweak en **`mediaserverd`** (verificado activo en este iPhone 8 en vez de `audiomxd`), siguiendo el patrón MIT de `AudioSnapshotServer2` pero reenviando frames PCM por UDP local hacia `teslacast-server` (ver `feasibility-tests/04-mediaserverd-audio-tap`).
- **Micrófono (secundario):** Capturable como pista `.audioMic` en ReplayKit o mediante `AVAudioEngine` / `AudioQueue` en la app host, con permiso explícito y botón mute en la interfaz.

---

## 3. Arquitectura Elegida

```mermaid
flowchart LR
  subgraph iPhone8["iPhone 8 (iOS 16.6.1 · Dopamine RootHide)"]
    EXT["TeslaCastBroadcast.appex\n(ReplayKit + VideoToolbox H.264\n+ Audio Interno .audioApp)"]
    AUD["(Fallback) Tweak mediaserverd\nPCM via UDP 127.0.0.1:47101"]
    SRV["teslacast-server (Go arm64)\nHTTP/WS Auth + pion/webrtc\n+ MSE/MJPEG fallback"]
    HID["iphonetd (Obj-C arm64, root)\nIOHIDEvent Touch + Keep-Awake\n+ Telemetría CPU/RAM/Temp"]
  end

  subgraph Net["Acceso Remoto (NAT / CGNAT)"]
    STUN["STUN / TURN (coturn / VPS)\no Tailscale / WireGuard"]
    HTTPS["HTTPS Reverse Proxy / TLS\n(Certificado válido para Tesla)"]
  end

  subgraph Tesla["Navegador Integrado Tesla (Chromium)"]
    UI["Interfaz Web Ligera\nVideo + Audio (Opus/AAC) + Gestos\n+ Token Auth + Reconexión"]
  end

  EXT -- "TCP 127.0.0.1:47100\n(H.264 Annex-B + PCM)" --> SRV
  AUD -. "Plan B Audio" .-> SRV
  SRV -- "Unix Socket / TCP 127.0.0.1:47102\n(JSON touch/cmd)" --> HID
  SRV <--> HTTPS
  SRV <--> STUN
  HTTPS <--> UI
  STUN <--> UI
```

### Justificación de cada capa
1. **Códec de vídeo:** **H.264 Constrained Baseline (`level 3.1/4.0`, SIN B-frames)** codificado por hardware en VideoToolbox del A11 Bionic. El navegador Chromium de Tesla (tanto MCU2 Intel como MCU3 Ryzen) decodifica H.264 Baseline por hardware con mínima latencia y sin rechazar el stream WebRTC.
2. **Códec de audio:** **Opus** (48 kHz mono/estéreo) en WebRTC, obligatorio y soportado nativamente por el navegador Tesla. En el fallback MSE/fMP4 se utiliza AAC/MP4.
3. **Control táctil:** **WebRTC DataChannel** (con fallback automático a WebSocket autenticado) enviando coordenadas normalizadas `[0.0, 1.0]` relativas a la orientación actual de pantalla. `iphonetd` traduce y despacha eventos `IOHIDEventDigitizer` reales hacia `backboardd`.
4. **Alternativa de diagnóstico/compatibilidad:** Endpoint **MJPEG** autenticado (`/api/mjpeg`) y **WebSocket binario** para diagnosticar problemas de decodificación o conectividad sin depender de UDP.
5. **Requerimiento de `autoplay` de Tesla:** La UI muestra un botón explícito **"Activar audio / Conectar"** que genera el gesto de usuario requerido por Chromium para desmutear y reproducir el audio del `RTCPeerConnection`.

---

## 4. Conectividad por Internet (NAT / CGNAT / Tesla Premium)

El Tesla usa conectividad celular (**CGNAT**), y habitualmente el router doméstico también tiene NAT o CGNAT. Por ello **el Tesla NO puede conectarse directamente a `192.168.1.64`.**

Opciones analizadas (en orden recomendado):

| Estrategia | Funciona tras CGNAT | Latencia | Seguridad | Coste / Requisitos |
|---|---|---|---|---|
| **A. VPS pequeño con `coturn` + Caddy/Nginx TLS** (recomendada) | **Sí (100 %)** | Muy baja (UDP directo si STUN funciona; relay TURN cuando no) | Excelente (HTTPS/WSS + DTLS/SRTP + token) | ~3–5 €/mes en VPS básico con dominio |
| **B. Cloudflare Realtime TURN + Túnel/Proxy HTTPS para signaling** | **Sí (100 %)** | Muy baja | Excelente | Cuota gratuita generosa para uso personal; **no** enviar vídeo por el proxy HTTP gratuito |
| **C. Port-forward UDP + HTTPS en router doméstico (si NO hay CGNAT en casa)** | Solo si el ISP da IP pública | Mínima | Buena con TLS + token + fail2ban | 0 € + DDNS gratuito |
| **D. Tailscale / WireGuard** | N/A para Tesla (no permite instalar app VPN) | — | — | Sirve **para administrar/SSH** el iPhone desde Windows fuera de casa, **NO** directamente desde el navegador nativo del Tesla |

> [!IMPORTANT]
> **Política de seguridad:** Nunca expongas `teslacast-server` directamente a Internet sin HTTPS y sin token de autenticación. La configuración por defecto escucha únicamente en `127.0.0.1` o en la LAN con autenticación obligatoria (`TESLACAST_AUTH_TOKEN`).

---

## 5. Compilación Sin Mac (Windows 11 → GitHub Actions)

- **`ios/daemon`, `ios/tweak`, `feasibility-tests/02..04`:** Runner `macos-latest` con [`roothide/theos`](https://github.com/roothide/theos), `ARCHS=arm64`, `THEOS_PACKAGE_SCHEME=roothide` → paquetes `.deb` instalables con `dpkg -i`.
- **`ios/app` (`TeslaCast.app` + `TeslaCastBroadcast.appex`):** Runner `macos-latest` con `xcodebuild` (sin firma Apple de pago), re-firmado ad-hoc mediante `ldid` con entitlements de App Group / ReplayKit → `.ipa` / `.tipa` instalable con TrollStore o `uicache`.
- **`server/` (`teslacast-server`):** Compilación `GOOS=ios GOARCH=arm64 CGO_ENABLED=1` en `macos-latest`, con el SDK `iphoneos` y mínimo iOS 16.0. La interfaz web se instala por separado. La ejecución en el dispositivo requiere validación real y una firma y permisos adecuados para el entorno.
