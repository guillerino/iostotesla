# 01 — Auditoría Real del Dispositivo (iPhone 8 · iOS 16.6.1 · Dopamine RootHide)

Fecha de auditoría: 2026-12-27  
Método: Inspección SSH de solo lectura mediante clave Ed25519 (credenciales omitidas intencionadamente).

---

## 1. Hardware y Sistema Operativo

| Parámetro | Valor verificado |
|---|---|
| Modelo | `iPhone10,4` (`D201AP`) — iPhone 8 |
| SoC / Arquitectura | Apple A11 Bionic · **ARM64** (`T8015`, sin PAC/`arm64e`) |
| Núcleos CPU | `6` |
| RAM física (`hw.memsize`) | `2 071 003 136` bytes (~1,93 GiB) |
| Pantalla física | `750 × 1334` px · escala `@2x` · `326` ppi · Force Touch |
| Sistema operativo | **iOS 16.6.1** (Build `20G81`) |
| Kernel | Darwin `22.6.0` · `xnu-8796.142.1~1/RELEASE_ARM64_T8015` |
| Almacenamiento total | `60 GiB` |
| Almacenamiento usado (`/private/var`) | `49 GiB` (**94 % ocupado**) |
| **Almacenamiento libre** | **`3,5 GiB`** ⚠️ Restricción importante |
| Capacidad grabación pantalla (`gsc.screen-recorder-capability`) | `1` (habilitado) |
| Capacidad reproducción audio (`gsc.audio-playback-capability`) | `1` (habilitado) |

### Implicación clave de arquitectura (`arm64` vs `iphoneos-arm64e`)
- `dpkg --print-architecture` devuelve `iphoneos-arm64e` (etiqueta de empaquetado de RootHide).
- Sin embargo, los binarios reales en este iPhone 8 son **`arm64`** (el chip A11 no soporta PAC/`arm64e`):
  - `/usr/bin/jbroot`: `Mach-O 64-bit arm64 executable`
  - `/usr/lib/TweakInject/YouTubePatcher.dylib`: `Mach-O 64-bit arm64 dylib`
  - `/usr/lib/TweakInject/Speedster.dylib`: universal (`arm64` + `arm64e`)
- **Decisión de compilación:** Todos los binarios y tweaks compilados en Theos/Xcode deben incluir obligatoriamente el slice **`arm64`** (`ARCHS = arm64`, o universal `arm64 arm64e` si se desea portabilidad), usando `THEOS_PACKAGE_SCHEME=roothide`.

---

## 2. Entorno Jailbreak Dopamine + RootHide

| Elemento | Valor verificado |
|---|---|
| `jbrand` | `79F391A180D4C02E` |
| `jbroot /` | `/var/containers/Bundle/Application/.jbroot-79F391A180D4C02E/` |
| Symlink `/var/jb` | `-> /` (dentro de la sesión SSH chroot de RootHide) |
| Sistema iOS real | Montado en **`/rootfs`** desde la shell SSH |
| Motor de inyección | `ellekit 1.2-3` |
| Directorio de tweaks | `/usr/lib/TweakInject` (symlink desde `/Library/MobileSubstrate/DynamicLibraries`) |
| Directorio de daemons | `/Library/LaunchDaemons` |
| Directorio de apps jailbreak | `/Applications` (`Filza.app`, `NewTerm.app`, `Patcher.app`, `RootHide.app`, `Sileo.app`) |
| Utilidades RootHide | `/usr/bin/jbroot`, `/usr/bin/jbctl`, `/usr/bin/jbrand`, `/usr/bin/sbreload`, `/usr/bin/ldrestart` |
| Parcheo RootHide | `roothide 0.1.0`, `com.roothide.manager 1.4.1`, `com.roothide.patcher 2.1.4-1+debug`, `com.roothide.patchloader 0.0.8` |

### Formato verificado de `LaunchDaemon` en Dopamine RootHide
Observado en `com.openssh.sshd.plist` y `com.tigisoftware.filza.helper.plist`:
- Incluyen `ExecuteAllowed = true` y `__Patched = true`.
- La ruta del ejecutable en `Program` / `ProgramArguments` apunta explícitamente a `/var/containers/Bundle/Application/.jbroot-<JBRAND>/...` (o se parchea dinámicamente al instalar mediante `roothide` / script `postinst` llamando a `jbroot`).

### Paquetes relevantes instalados
- `openssh 1:0` / `openssh-server 9.2p1` (escuchando en puerto 22; acceso con usuario **`mobile`**, `root` rechazado por defecto)
- `sudo 1.9.12p2` (requiere contraseña interactiva; no configurado `NOPASSWD`)
- `ldid 2.1.5-procursus7` (disponible en el dispositivo para firmar/inspeccionar entitlements)
- `libssl3 3.0.8`, `libplist3`, `libnettle8`, `libkrw0-dopamine 2.0.4`
- `dpkg`, `apt`, `apt-get`, `launchctl`, `plutil`, `uicache`, `killall`, `file`, `tar`, `gzip`, `unzip`

### Herramientas **no** instaladas actualmente en el dispositivo
- `clang` / `gcc` / `make` (no es necesario; se compilará en GitHub Actions macOS)
- `python3`, `node`, `ffmpeg`, `curl`, `socat`, `nc`, `git`, `ps`, `ioreg`
- **Disponible en repositorios `apt` configurados** (`procursus` / `roothide`): `curl`, `ffmpeg`, `python3`, `golang-1.22`, `libssl-dev`, `libcurl4`.

### Tweaks activos actualmente
- `3DAppVersionSpoofer.dylib`
- `OTADisabler.dylib` (con `.roothidepatch`)
- `PreferenceLoader.dylib`
- `Speedster.dylib` (con `.roothidepatch`)
- `YouTubePatcher.dylib`

---

## 3. Frameworks y Daemons Multimedia Verificados (`/rootfs`)

### Frameworks públicos relevantes
Presentes en `/rootfs/System/Library/Frameworks/`:
- `ReplayKit.framework` (incluye plugins `RPBroadcastActivityViewControllerExtension.appex` y `RPVideoEditorExtension.appex`)
- `VideoToolbox.framework` (codificación hardware H.264/HEVC)
- `AudioToolbox.framework`, `AVFoundation.framework`, `CoreAudio.framework`, `CoreAudioTypes.framework`, `CoreMedia.framework`, `CoreVideo.framework`
- `IOKit.framework`, `Metal.framework`, `QuartzCore.framework`

### Frameworks privados relevantes
Presentes en `/rootfs/System/Library/PrivateFrameworks/`:
- `BackBoardServices.framework`, `BackBoardHIDEventFoundation.framework`, `BackBoardHIDEventProcessors.framework`
- `IOMobileFramebuffer.framework`, `GraphicsServices.framework`, `SpringBoardServices.framework`
- `MediaExperience.framework`, `AudioSession.framework`, `AudioSessionServer.framework`, `AudioServerApplication.framework`, `MediaRemote.framework`
- `Celestial.framework`, `iOSScreenSharing.framework`, `ScreenshotServices.framework`

### Daemons del sistema relevantes
- **`/rootfs/usr/libexec/replayd`** (635 152 bytes) — gestiona ReplayKit y grabación de pantalla del sistema.
- **`/rootfs/usr/sbin/mediaserverd`** (188 416 bytes) — **daemon activo de audio en este iOS 16.6.1** (no existe `/rootfs/usr/libexec/audiomxd`). Expone `AURemoteIOServer`, `AudioQueueServer`, `AudioUnitServer`, `audioprocessingtap`, etc.
- `/rootfs/usr/libexec/backboardd` (1 184 544 bytes) — compositor y despachador HID táctil.
- `/rootfs/System/Library/ControlCenter/Bundles/ReplayKitModule.bundle` — módulo de Centro de Control.
- `/rootfs/System/Library/CoreServices/ScreenSharingServer.app` y `SpringBoard.app`.

### Entitlements verificados de `/rootfs/usr/libexec/replayd`
Extraídos mediante `ldid -e /rootfs/usr/libexec/replayd`. Derechos clave que explican cómo funciona la grabación nativa de iOS 16:
- `com.apple.backboardd.replayClone = true`
- `com.apple.backboardd.virtualDisplay = true`
- `com.apple.QuartzCore.get-client-port = true`
- `com.apple.private.SkyLight.contentstream = true`
- `com.apple.coremedia.virtualdisplaysession = true`
- `com.apple.coreaudio.app-tap = true`
- `com.apple.coreaudio.private.SystemWideTap = true`
- `com.apple.private.audio.interprocess-tap = true`
- `com.apple.runningboard.process-state = true`
- `com.apple.private.tcc.allow`: `kTCCServicePostEvent`, `kTCCServicePhotos`, `kTCCServiceMicrophone`, `kTCCServiceScreenCapture`
- `com.apple.springboard.CFUserNotification = true`
- `seatbelt-profiles`: `replayd`

---

## 4. Acceso SSH y Seguridad Operativa

- Autenticación de clave pública Ed25519 configurada para `mobile@192.168.1.64`.
- Ninguna contraseña se almacena en el repositorio, scripts ni logs.
- Nota: el usuario `root` rechaza login directo por SSH; la administración privilegiada se realiza con `sudo` desde `mobile`.
- **Pendiente de verificar en pruebas Fase 3/6:** Estado térmico en sesiones largas, versión exacta de Dopamine instalada y estado de TrollStore (no visible en `/Applications` de `jbroot`; comprobar manualmente si está instalado fuera de RootHide).
