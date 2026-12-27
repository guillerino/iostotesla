# 03 — Compilación Sin Mac e Instalación en iPhone 8 (Dopamine RootHide)

## 1. Compilación automática desde Windows 11 (GitHub Actions)

No necesitas Mac ni Xcode local. El workflow [`.github/workflows/build.yml`](../.github/workflows/build.yml) genera todos los binarios automáticamente:

1. Crea un repositorio **privado** en GitHub y sube el contenido de este proyecto (desde GitHub Desktop, `git` o la web).
2. Ve a **Actions → Build TeslaCast (No-Mac CI) → Run workflow**.
3. Descarga los tres artifacts resultantes:
   - `teslacast-server-ios-arm64`: ejecutable `teslacast-server-ios-arm64` para iOS arm64, con mínimo iOS 16.0.
   - `teslacast-roothide-arm64`: paquetes `.deb` (`com.teslacast.daemon`, `com.teslacast.helper`, `com.teslacast.audiotap`) y binarios de pruebas (`hid_test`, `capture_test`).
   - `teslacast-ios-app-arm64`: `TeslaCast-unsigned-arm64.ipa`, `TeslaCast-arm64.tipa` y checksums SHA-256.

> **Importante (A11 / iPhone 8):** El servidor Go apunta a `ios/arm64`; los componentes Theos usan `ARCHS=arm64` y `THEOS_PACKAGE_SCHEME=roothide`. La etiqueta `Architecture: iphoneos-arm64e` en los `.deb` es la requerida por `dpkg` en Dopamine RootHide.

> **Servidor anterior:** `teslacast-server-darwin-arm64` es para macOS, no iOS: no lo uses en el iPhone. La nueva compilación valida la plataforma y versión mínima del ejecutable antes de publicarlo. Esto no comprueba su ejecución ni garantiza una firma o permisos válidos para el dispositivo; hay que verificarlo en el iPhone por separado.

---

## 2. Comprobación previa de espacio libre

La auditoría detectó **3,5 GiB libres** en `/private/var`. TeslaCast ocupa menos de **40 MB**, pero mantén al menos 1 GB libre en el dispositivo para estabilidad de iOS y logs.

---

## 3. Subida por SSH desde Windows (sin contraseñas en código)

1. Si aún no tienes la clave Ed25519 configurada:
   ```powershell
   .\scripts\setup-ssh-key.ps1 -iPhoneHost 192.168.1.64 -User mobile
   ```
2. Genera un token aleatorio de acceso:
   ```powershell
   .\scripts\generate-auth-token.ps1
   ```
3. Extrae los contenidos de los tres artifacts directamente en `.\artifacts` (no dentro de subcarpetas), de modo que el ejecutable iOS y los archivos `.deb` queden en la raíz de esa carpeta. Sube los artifacts al iPhone:
   ```powershell
   .\scripts\deploy-to-iphone.ps1 -iPhoneHost 192.168.1.64 -User mobile -ArtifactsDir .\artifacts
   ```

---

## 4. Instalación en el iPhone (SSH con `sudo`)

Conéctate por SSH (`ssh -i $env:USERPROFILE\.ssh\id_ed25519_iphone8 mobile@192.168.1.64`) y ejecuta:

```sh
# 1. Instalar daemon iphonetd y helper opcional de keep-awake
sudo dpkg -i ~/teslacast-staging/com.teslacast.daemon_*.deb
sudo dpkg -i ~/teslacast-staging/com.teslacast.helper_*.deb

# 2. Instalar servidor Go + interfaz web en /opt/teslacast
sudo mkdir -p /opt/teslacast /etc/teslacast
sudo cp ~/teslacast-staging/teslacast-server-ios-arm64 /opt/teslacast/
sudo chmod +x /opt/teslacast/teslacast-server-ios-arm64
sudo cp -r ~/teslacast-staging/web /opt/teslacast/

# 3. Configurar token seguro (sustituye <TU_TOKEN> sin compartirlo)
sudo sh -c 'cat > /etc/teslacast/server.env <<EOF
TESLACAST_AUTH_TOKEN=<TU_TOKEN>
TESLACAST_STUN_URL=stun:stun.l.google.com:19302
# Para acceso desde Internet tras CGNAT, añade tu servidor TURN:
# TESLACAST_TURN_URL=turn:tu-vps.ejemplo.com:3478
# TESLACAST_TURN_USER=usuario
# TESLACAST_TURN_PASS=clave
EOF'
sudo chmod 600 /etc/teslacast/server.env

# 4. Configurar LaunchDaemon de iphonetd usando el jbroot real
JBROOT=$(jbroot / | sed 's:/*$::')
sed "s|__JBROOT__|$JBROOT|g" ~/teslacast-staging/com.teslacast.daemon.plist.template | \
  sudo tee /Library/LaunchDaemons/com.teslacast.daemon.plist >/dev/null
sudo launchctl bootstrap system /Library/LaunchDaemons/com.teslacast.daemon.plist

# 5. Arrancar el servidor escuchando en loopback (127.0.0.1:8080) detrás de proxy TLS
#    (o en LAN temporalmente para pruebas: --listen 192.168.1.64:8080)
set -a && . /etc/teslacast/server.env && set +a
nohup /opt/teslacast/teslacast-server-ios-arm64 \
  --listen 127.0.0.1:8080 \
  --web-dir /opt/teslacast/web \
  >/var/log/teslacast-server.log 2>&1 &
```

### Instalación de `TeslaCast.app` + extensión `TeslaCastBroadcast.appex`
- **Si tienes TrollStore:** Abre `TeslaCast-arm64.tipa` desde Filza/Compartir → **TrollStore → Install**.
- **Nota sobre `App Group`:** Verifica que `TeslaCast.app` y `PlugIns/TeslaCastBroadcast.appex` conserven el mismo entitlement `group.com.teslacast.shared` al firmar.
- **Reiniciar SpringBoard (para cargar `TeslaCastHelper`):** `sudo sbreload`.
