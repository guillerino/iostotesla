# 04 — Uso, Acceso Remoto desde Tesla y Seguridad

## 1. Uso en el vehículo (solo estacionado / Park)

> [!WARNING]
> **Seguridad vial:** Utiliza TeslaCast **exclusivamente con el vehículo estacionado (Park)**. La interfaz no intenta eludir las restricciones de conducción ni políticas de seguridad del navegador de Tesla.

1. Deja el iPhone 8 conectado a corriente y a la red Wi-Fi de 5 GHz (con brillo bajo para reducir temperatura).
2. En el iPhone, abre **TeslaCast**, elige calidad (recomendado: **24 FPS**, **1,8 Mbps**), pulsa el botón de **Broadcast** de ReplayKit y confirma el inicio.
3. En el navegador del Tesla, abre la URL HTTPS de tu proxy seguro (por ejemplo `https://teslacast.tu-dominio.com`).
4. Introduce tu `TESLACAST_AUTH_TOKEN` y pulsa **Entrar y conectar**.
5. Pulsa **Activar audio** para cumplir la política de `autoplay` de Chromium y habilitar el audio interno del iPhone en el sistema de sonido del Tesla.
6. Interacción táctil:
   - Toque corto / toque prolongado
   - Deslizamiento en cualquier dirección / scroll
   - Botones rápidos en el dock inferior: **Inicio**, **Apps**, **Vol −/+**, **Bloq/Desp**, **Modo MJPEG** (diagnóstico).

---

## 2. Acceso remoto por Internet (NAT / CGNAT)

El Tesla usa conectividad celular (**CGNAT**), por lo que no puede alcanzar `192.168.1.64`.

### Arquitectura recomendada (fiable al 100 % tras CGNAT)
1. Un VPS pequeño con dominio y TLS válido (Caddy/Nginx haciendo reverse proxy hacia el iPhone mediante un túnel VPN WireGuard/Tailscale entre el iPhone o tu router y el VPS).
2. En ese mismo VPS, ejecuta **`coturn`** con credenciales temporales/fuertes y configúralo en `/etc/teslacast/server.env`:
   ```sh
   TESLACAST_STUN_URL=stun:tu-vps.ejemplo.com:3478
   TESLACAST_TURN_URL=turn:tu-vps.ejemplo.com:3478?transport=udp
   TESLACAST_TURN_USER=<usuario>
   TESLACAST_TURN_PASS=<clave_fuerte>
   ```
3. Así:
   - La página, el login y el signaling WebSocket viajan cifrados por **HTTPS/WSS**.
   - El vídeo/audio y los toques viajan cifrados por **WebRTC (DTLS/SRTP)**.
   - No se abre ningún puerto directo en tu router doméstico.

---

## 3. Controles de seguridad implementados

- **Autenticación obligatoria:** `teslacast-server` se niega a arrancar si `TESLACAST_AUTH_TOKEN` está vacío. Comparación en tiempo constante (`crypto/subtle`).
- **Cookies endurecidas:** `HttpOnly`, `SameSite=Strict`, `Secure` bajo HTTPS.
- **Sin credenciales en código:** Ningún token ni contraseña SSH aparece en el repositorio.
- **Aislamiento de red local:** Tanto `TCST` ingest (`47100`), UDP audio fallback (`47101`), como `iphonetd` (`47102`) escuchan **exclusivamente en `127.0.0.1`**.
- **Cabeceras HTTP de seguridad:** `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer`.
- **Parada y revocación inmediata:**
  ```sh
  sh ~/teslacast-staging/stop-and-revoke.sh
  ```
  Esto detiene los procesos, desactiva `keepawake`, y elimina `/etc/teslacast/server.env` invalidando el token.
