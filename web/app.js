// TeslaCast Web Client — Zero-dependency, Tesla Chromium optimized
// Features: WebRTC H.264 + DataChannel control, WS control & PCM audio fallback,
// exact aspect-ratio coordinate mapping, touch/swipe/scroll/multitouch, auto-reconnect.

(function () {
  "use strict";

  const $ = (id) => document.getElementById(id);

  const authOverlay = $("auth-overlay");
  const loginForm = $("login-form");
  const tokenInput = $("token-input");
  const loginError = $("login-error");

  const connDot = $("conn-dot");
  const connLabel = $("conn-label");
  const statRTT = $("stat-rtt");
  const statRes = $("stat-res");
  const statFPS = $("stat-fps");
  const statHealth = $("stat-health");

  const volSlider = $("vol-slider");
  const btnAudio = $("btn-audio");
  const btnConnect = $("btn-connect");
  const btnDisconnect = $("btn-disconnect");
  const btnLogout = $("btn-logout");
  const btnMJPEG = $("btn-mjpeg");

  const videoEl = $("remote-video");
  const mjpegEl = $("mjpeg-view");
  const touchLayer = $("touch-layer");
  const emptyHint = $("empty-hint");

  let pc = null;
  let dataChannel = null;
  let wsControl = null;
  let wsAudio = null;
  let audioCtx = null;
  let gainNode = null;
  let audioNextTime = 0;
  let audioEnabled = false;
  let mjpegMode = false;

  let manualDisconnect = false;
  let reconnectAttempt = 0;
  let reconnectTimer = null;
  let pingTimer = null;
  let statsTimer = null;
  let lastVideoFrames = 0;
  let lastStatsTs = 0;

  // Map active pointerId -> compact finger index (0..9)
  const pointerSlots = new Map();

  function allocSlot(pointerId) {
    if (pointerSlots.has(pointerId)) return pointerSlots.get(pointerId);
    const used = new Set(pointerSlots.values());
    for (let i = 0; i < 10; i++) {
      if (!used.has(i)) {
        pointerSlots.set(pointerId, i);
        return i;
      }
    }
    return 0;
  }

  function freeSlot(pointerId) {
    const slot = pointerSlots.get(pointerId);
    pointerSlots.delete(pointerId);
    return slot;
  }

  // Exact mapping accounting for object-fit: contain letterboxing/pillarboxing
  function clientToNormalized(clientX, clientY) {
    const rect = touchLayer.getBoundingClientRect();
    const mediaW = mjpegMode
      ? (mjpegEl.naturalWidth || 750)
      : (videoEl.videoWidth || 750);
    const mediaH = mjpegMode
      ? (mjpegEl.naturalHeight || 1334)
      : (videoEl.videoHeight || 1334);

    if (rect.width <= 0 || rect.height <= 0 || mediaW <= 0 || mediaH <= 0) {
      return null;
    }

    const boxRatio = rect.width / rect.height;
    const mediaRatio = mediaW / mediaH;
    let drawW, drawH, offX, offY;

    if (boxRatio > mediaRatio) {
      drawH = rect.height;
      drawW = drawH * mediaRatio;
      offX = (rect.width - drawW) / 2;
      offY = 0;
    } else {
      drawW = rect.width;
      drawH = drawW / mediaRatio;
      offX = 0;
      offY = (rect.height - drawH) / 2;
    }

    const localX = clientX - rect.left - offX;
    const localY = clientY - rect.top - offY;
    if (localX < 0 || localY < 0 || localX > drawW || localY > drawH) {
      return null;
    }

    return {
      x: Math.max(0, Math.min(1, localX / drawW)),
      y: Math.max(0, Math.min(1, localY / drawH)),
      px: clientX - rect.left,
      py: clientY - rect.top,
    };
  }

  function spawnRipple(x, y) {
    const el = document.createElement("div");
    el.className = "ripple";
    el.style.left = `${x}px`;
    el.style.top = `${y}px`;
    touchLayer.appendChild(el);
    requestAnimationFrame(() => el.classList.add("fade"));
    setTimeout(() => el.remove(), 280);
  }

  function setStatus(state, text) {
    connDot.className = `dot ${state}`;
    connLabel.textContent = text;
    btnConnect.hidden = state === "online" || state === "connecting";
    btnDisconnect.hidden = state === "offline";
  }

  function sendControl(payload) {
    const msg = JSON.stringify(payload);
    if (dataChannel && dataChannel.readyState === "open") {
      dataChannel.send(msg);
      return;
    }
    if (wsControl && wsControl.readyState === WebSocket.OPEN) {
      wsControl.send(msg);
    }
  }

  function wsBaseURL() {
    const proto = location.protocol === "https:" ? "wss:" : "ws:";
    return `${proto}//${location.host}`;
  }

  // MARK: - Auth

  async function checkSession() {
    const r = await fetch("/api/status", { credentials: "same-origin" });
    if (r.ok) {
      authOverlay.hidden = true;
      return true;
    }
    authOverlay.hidden = false;
    return false;
  }

  loginForm.addEventListener("submit", async (e) => {
    e.preventDefault();
    loginError.hidden = true;
    const token = tokenInput.value.trim();
    if (!token) return;
    try {
      const r = await fetch("/api/login", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        credentials: "same-origin",
        body: JSON.stringify({ token }),
      });
      if (!r.ok) {
        loginError.textContent = "Token inválido.";
        loginError.hidden = false;
        return;
      }
      tokenInput.value = "";
      authOverlay.hidden = true;
      connectAll();
    } catch {
      loginError.textContent = "Error de red al autenticar.";
      loginError.hidden = false;
    }
  });

  btnLogout.addEventListener("click", async () => {
    manualDisconnect = true;
    disconnectAll();
    try {
      await fetch("/api/logout", { method: "POST", credentials: "same-origin" });
    } catch {}
    authOverlay.hidden = false;
  });

  // MARK: - Audio (Chromium/Tesla autoplay-safe activation)

  function enableAudio() {
    audioEnabled = true;
    btnAudio.textContent = "Audio activo";
    btnAudio.classList.add("btn-primary");
    videoEl.muted = false;
    videoEl.volume = parseFloat(volSlider.value);
    videoEl.play().catch(() => {});

    if (!audioCtx) {
      const AC = window.AudioContext || window.webkitAudioContext;
      if (AC) {
        audioCtx = new AC({ sampleRate: 48000 });
        gainNode = audioCtx.createGain();
        gainNode.gain.value = parseFloat(volSlider.value);
        gainNode.connect(audioCtx.destination);
      }
    }
    if (audioCtx && audioCtx.state === "suspended") {
      audioCtx.resume().catch(() => {});
    }
    connectAudioWS();
  }

  function disableAudio() {
    audioEnabled = false;
    btnAudio.textContent = "Activar audio";
    btnAudio.classList.remove("btn-primary");
    videoEl.muted = true;
    if (wsAudio) {
      wsAudio.close();
      wsAudio = null;
    }
  }

  btnAudio.addEventListener("click", () => {
    if (audioEnabled) disableAudio();
    else enableAudio();
  });

  volSlider.addEventListener("input", () => {
    const v = parseFloat(volSlider.value);
    videoEl.volume = v;
    if (gainNode) gainNode.gain.value = v;
  });

  function connectAudioWS() {
    if (!audioEnabled || wsAudio) return;
    const ws = new WebSocket(`${wsBaseURL()}/ws/audio`);
    ws.binaryType = "arraybuffer";
    wsAudio = ws;
    audioNextTime = 0;

    ws.onmessage = (ev) => {
      if (!audioCtx || !gainNode || !(ev.data instanceof ArrayBuffer)) return;
      const int16 = new Int16Array(ev.data);
      if (int16.length === 0) return;
      const buf = audioCtx.createBuffer(1, int16.length, 48000);
      const ch = buf.getChannelData(0);
      for (let i = 0; i < int16.length; i++) ch[i] = int16[i] / 32768.0;

      const src = audioCtx.createBufferSource();
      src.buffer = buf;
      src.connect(gainNode);

      const now = audioCtx.currentTime;
      if (audioNextTime < now || audioNextTime - now > 0.35) {
        audioNextTime = now + 0.06;
      }
      src.start(audioNextTime);
      audioNextTime += buf.duration;
    };

    ws.onclose = () => {
      if (wsAudio === ws) wsAudio = null;
    };
  }

  // MARK: - Control WS Fallback

  function connectControlWS() {
    if (wsControl) return;
    const ws = new WebSocket(`${wsBaseURL()}/ws/control`);
    wsControl = ws;
    ws.onmessage = (ev) => {
      try {
        const msg = JSON.parse(ev.data);
        if (msg.cmd === "pong" && typeof msg.ts === "number") {
          statRTT.textContent = `RTT ${Math.max(0, Date.now() - msg.ts)} ms`;
        }
      } catch {}
    };
    ws.onclose = () => {
      if (wsControl === ws) wsControl = null;
    };
  }

  // MARK: - WebRTC Connection

  async function connectWebRTC() {
    setStatus("connecting", "Conectando…");
    connectControlWS();
    if (audioEnabled) connectAudioWS();

    const localPC = new RTCPeerConnection({
      iceServers: [{ urls: "stun:stun.l.google.com:19302" }],
    });
    pc = localPC;

    localPC.addTransceiver("video", { direction: "recvonly" });
    localPC.addTransceiver("audio", { direction: "recvonly" });

    dataChannel = localPC.createDataChannel("control", { ordered: false, maxRetransmits: 0 });
    dataChannel.onmessage = (ev) => {
      try {
        const msg = JSON.parse(ev.data);
        if (msg.cmd === "pong" && typeof msg.ts === "number") {
          statRTT.textContent = `RTT ${Math.max(0, Date.now() - msg.ts)} ms`;
        }
      } catch {}
    };

    localPC.ontrack = (ev) => {
      if (ev.streams && ev.streams[0]) {
        videoEl.srcObject = ev.streams[0];
        videoEl.play().catch(() => {});
        emptyHint.hidden = true;
      }
    };

    localPC.onconnectionstatechange = () => {
      if (localPC !== pc) return;
      const st = localPC.connectionState;
      if (st === "connected") {
        reconnectAttempt = 0;
        setStatus("online", "Conectado (WebRTC)");
      } else if (st === "failed" || st === "disconnected" || st === "closed") {
        setStatus("offline", "Desconectado");
        scheduleReconnect();
      }
    };

    const offer = await localPC.createOffer();
    await localPC.setLocalDescription(offer);

    const r = await fetch("/api/webrtc/offer", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      credentials: "same-origin",
      body: JSON.stringify(localPC.localDescription),
    });
    if (r.status === 401) {
      authOverlay.hidden = false;
      throw new Error("unauthorized");
    }
    if (!r.ok) throw new Error("offer_failed");

    const answer = await r.json();
    await localPC.setRemoteDescription(answer);
  }

  function startTimers() {
    stopTimers();
    pingTimer = setInterval(() => {
      sendControl({ cmd: "ping", ts: Date.now() });
    }, 2000);

    statsTimer = setInterval(async () => {
      if (videoEl.videoWidth > 0) {
        statRes.textContent = `${videoEl.videoWidth}×${videoEl.videoHeight}`;
      }
      if (pc && pc.getStats) {
        try {
          const stats = await pc.getStats();
          stats.forEach((s) => {
            if (s.type === "inbound-rtp" && s.kind === "video") {
              const now = performance.now();
              if (lastStatsTs > 0 && typeof s.framesDecoded === "number") {
                const fps = ((s.framesDecoded - lastVideoFrames) * 1000) / (now - lastStatsTs);
                statFPS.textContent = `${Math.max(0, Math.round(fps))} FPS`;
              }
              lastVideoFrames = s.framesDecoded || 0;
              lastStatsTs = now;
            }
          });
        } catch {}
      }
      try {
        const r = await fetch("/api/status", { credentials: "same-origin" });
        if (r.ok) {
          const j = await r.json();
          const thermal = (j.device && j.device.thermal) || "—";
          const mem = (j.stream && j.stream.extMemMB) ? `${j.stream.extMemMB}MB` : "";
          statHealth.textContent = `Temp ${thermal}${mem ? ` · ${mem}` : ""}`;
        }
      } catch {}
    }, 2000);
  }

  function stopTimers() {
    if (pingTimer) { clearInterval(pingTimer); pingTimer = null; }
    if (statsTimer) { clearInterval(statsTimer); statsTimer = null; }
  }

  function scheduleReconnect() {
    if (manualDisconnect || reconnectTimer) return;
    const delay = Math.min(8000, 1000 * Math.pow(2, reconnectAttempt++));
    setStatus("connecting", `Reconectando en ${Math.round(delay / 1000)}s…`);
    reconnectTimer = setTimeout(() => {
      reconnectTimer = null;
      connectAll();
    }, delay);
  }

  async function connectAll() {
    manualDisconnect = false;
    disconnectAll(false);
    startTimers();
    if (mjpegMode) {
      connectControlWS();
      if (audioEnabled) connectAudioWS();
      mjpegEl.hidden = false;
      videoEl.hidden = true;
      emptyHint.hidden = true;
      mjpegEl.src = `/api/mjpeg?t=${Date.now()}`;
      setStatus("online", "Diagnóstico MJPEG");
      return;
    }
    try {
      await connectWebRTC();
    } catch {
      setStatus("offline", "Sin conexión");
      scheduleReconnect();
    }
  }

  function disconnectAll(clearManual = true) {
    if (clearManual) manualDisconnect = true;
    if (reconnectTimer) { clearTimeout(reconnectTimer); reconnectTimer = null; }
    stopTimers();
    if (dataChannel) { try { dataChannel.close(); } catch {} dataChannel = null; }
    if (pc) { try { pc.close(); } catch {} pc = null; }
    if (wsControl) { try { wsControl.close(); } catch {} wsControl = null; }
    if (wsAudio) { try { wsAudio.close(); } catch {} wsAudio = null; }
    videoEl.srcObject = null;
    mjpegEl.src = "";
    emptyHint.hidden = false;
    setStatus("offline", "Desconectado");
  }

  btnConnect.addEventListener("click", () => connectAll());
  btnDisconnect.addEventListener("click", () => disconnectAll(true));

  btnMJPEG.addEventListener("click", () => {
    mjpegMode = !mjpegMode;
    btnMJPEG.classList.toggle("btn-primary", mjpegMode);
    videoEl.hidden = mjpegMode;
    mjpegEl.hidden = !mjpegMode;
    connectAll();
  });

  // MARK: - Touch / Pointer / Scroll Events

  touchLayer.addEventListener("pointerdown", (e) => {
    const pt = clientToNormalized(e.clientX, e.clientY);
    if (!pt) return;
    e.preventDefault();
    touchLayer.setPointerCapture(e.pointerId);
    const id = allocSlot(e.pointerId);
    spawnRipple(pt.px, pt.py);
    sendControl({ cmd: "touch", phase: "down", id, x: pt.x, y: pt.y });
  });

  touchLayer.addEventListener("pointermove", (e) => {
    if (!pointerSlots.has(e.pointerId)) return;
    const pt = clientToNormalized(e.clientX, e.clientY);
    if (!pt) return;
    e.preventDefault();
    sendControl({ cmd: "touch", phase: "move", id: pointerSlots.get(e.pointerId), x: pt.x, y: pt.y });
  });

  function finishPointer(e, phase) {
    if (!pointerSlots.has(e.pointerId)) return;
    const pt = clientToNormalized(e.clientX, e.clientY);
    const id = freeSlot(e.pointerId);
    sendControl({
      cmd: "touch",
      phase,
      id,
      x: pt ? pt.x : 0,
      y: pt ? pt.y : 0,
    });
  }

  touchLayer.addEventListener("pointerup", (e) => finishPointer(e, "up"));
  touchLayer.addEventListener("pointercancel", (e) => finishPointer(e, "cancel"));

  touchLayer.addEventListener("wheel", (e) => {
    const pt = clientToNormalized(e.clientX, e.clientY);
    if (!pt) return;
    e.preventDefault();
    sendControl({ cmd: "scroll", x: pt.x, y: pt.y, dx: -e.deltaX, dy: -e.deltaY });
  }, { passive: false });

  document.querySelectorAll("[data-btn]").forEach((btn) => {
    btn.addEventListener("click", () => {
      sendControl({ cmd: "button", name: btn.dataset.btn });
    });
  });

  // Expose helper for automated coordinate mapping checks
  window.__TeslaCastDebug = { clientToNormalized };

  // Boot
  checkSession().then((ok) => {
    if (ok) connectAll();
  });
})();
