# 05 — Matriz de Pruebas de Viabilidad (Fase 3) y Pruebas Reales (Fase 6)

> **Estado actual honesto:**  
> - **Fase 1 (Auditoría SSH):** Completada en el iPhone 8 real (`192.168.1.64`).  
> - **Fase 2 (Investigación y arquitectura):** Completada.  
> - **Fases 3–6 (Ejecución de binarios iOS + navegador Tesla real):** **Pendientes de ejecutar tras compilar los artifacts en GitHub Actions macOS**, ya que este equipo Windows 11 no dispone de Xcode/Theos ni `git`/`gh` instalado. No se marca ninguna funcionalidad como validada hasta medirla en el dispositivo real.

---

## A. Fase 3 — Pruebas independientes de viabilidad

| ID | Prueba | Artefacto / Comando | Criterio de éxito | Estado | Notas / Resultado |
|---|---|---|---|---|---|
| F3-01 | ReplayKit vídeo (`.video`) | `TeslaCastBroadcast.appex` (`01-replaykit-ext`) | Frames H.264 estables al cambiar de app, memoria < 40 MB | Pendiente CI + iPhone | — |
| F3-02 | ReplayKit audio interno (`.audioApp`) | `TeslaCastBroadcast.appex` | RMS > 0 en app no-DRM (p. ej. Safari / música local) | Pendiente CI + iPhone | — |
| F3-03 | Sincronización A/V | Logs `[FeasTest01] STATS avDelta=...ms` | Delta A/V sostenido < 150 ms | Pendiente CI + iPhone | — |
| F3-04 | Inyección táctil HID | `sudo hid_test tap 0.5 0.5` / `swipe 0.5 0.8 0.5 0.2 300` | El toque y scroll actúan realmente en SpringBoard y apps | Pendiente CI + iPhone | — |
| F3-05 | Captura fallback `CARenderServer` | `sudo capture_test` | `nonZeroSampleBytes > 0`, avg < 40 ms/frame | Pendiente CI + iPhone | Solo si ReplayKit falla |
| F3-06 | Audio fallback `mediaserverd` | `TeslaCastAudioTap` + `/var/tmp/teslacast_audio_tap.on` | Llegan paquetes `TPCM` a `127.0.0.1:47101` sin reiniciar audio | Pendiente CI + iPhone | Solo si `.audioApp` falla |
| F3-07 | Persistencia LaunchDaemon | `check_persistence.sh` | `iphonetd` sigue activo tras 30+ min y tras `sbreload` | Pendiente CI + iPhone | — |

---

## B. Fase 6 — Pruebas reales extremo a extremo (iPhone 8 ↔ Tesla)

| Métrica | Red local (LAN) | Internet (Tesla Premium + TURN) | Objetivo |
|---|---|---|---|
| Latencia RTT (control) | ___ ms | ___ ms | < 120 ms (LAN) / < 250 ms (4G/5G) |
| Latencia vidrio a vidrio (vídeo) | ___ ms | ___ ms | < 350 ms |
| Resolución efectiva | ___ × ___ | ___ × ___ | 720×1280 (o 540×960 si celda débil) |
| FPS estables | ___ FPS | ___ FPS | 20–30 FPS |
| Estabilidad (sesión 60 min) | ___ | ___ | Sin cortes ni OOM Jetsam |
| CPU iPhone 8 | ___ % | ___ % | < 45 % |
| RAM extensión ReplayKit | ___ MB | ___ MB | < 40 MB (límite ~50 MB) |
| Estado térmico (`thermal`) | ___ | ___ | `nominal` o `fair` |
| Batería (conectado a cargador) | ___ % | ___ % | Estable 80–100 % |
| Recuperación tras corte de red | ___ s | ___ s | Reconexión automática < 10 s |
| Comportamiento con pantalla bloqueada | No prioritario | No prioritario | Mantener siempre encendida |
| Audio en navegador Tesla (`autoplay`) | ___ | ___ | Audible tras pulsar **Activar audio** |
