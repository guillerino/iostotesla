package main

import (
	"encoding/json"
	"flag"
	"fmt"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"time"

	"github.com/gorilla/websocket"
)

var wsUpgrader = websocket.Upgrader{
	CheckOrigin: func(r *http.Request) bool { return true },
}

func main() {
	listenAddr := flag.String("listen", "127.0.0.1:8080", "HTTP/HTTPS listen address (bind 127.0.0.1 behind TLS proxy or use --tls-cert/--tls-key)")
	ingestAddr := flag.String("ingest", "127.0.0.1:47100", "Local TCST ingest TCP address")
	udpAudioAddr := flag.String("udp-audio", "127.0.0.1:47101", "Local fallback UDP PCM audio address")
	daemonAddr := flag.String("daemon", "127.0.0.1:47102", "Local iphonetd control daemon TCP address")
	webDir := flag.String("web-dir", "../web", "Path to static web UI files")
	tlsCert := flag.String("tls-cert", "", "Optional TLS certificate PEM path")
	tlsKey := flag.String("tls-key", "", "Optional TLS private key PEM path")
	flag.Parse()

	authToken := os.Getenv("TESLACAST_AUTH_TOKEN")
	if authToken == "" {
		log.Fatal("[server] FATAL: TESLACAST_AUTH_TOKEN environment variable is required (never hardcode tokens).")
	}
	ipcToken := os.Getenv("TESLACAST_IPC_TOKEN")

	auth := NewAuth(authToken)
	hub := NewHub()
	bridge := NewTouchBridge(*daemonAddr, ipcToken)
	rtc := NewWebRTCManager(hub, bridge)

	if err := StartTCSTIngest(*ingestAddr, hub); err != nil {
		log.Fatalf("[server] failed to start ingest listener: %v", err)
	}
	if err := StartUDPAudioTap(*udpAudioAddr, hub); err != nil {
		log.Printf("[server] warning: fallback UDP audio listener unavailable: %v", err)
	}

	mux := http.NewServeMux()
	mux.HandleFunc("/api/login", auth.HandleLogin)
	mux.HandleFunc("/api/logout", auth.HandleLogout)
	mux.HandleFunc("/api/webrtc/offer", auth.Require(rtc.HandleOffer))

	mux.HandleFunc("/api/status", auth.Require(func(w http.ResponseWriter, r *http.Request) {
		streamStats := hub.Snapshot()
		daemonStats, _ := bridge.Send(json.RawMessage(`{"cmd":"status"}`))
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{
			"stream": streamStats,
			"device": daemonStats,
			"timeMs": time.Now().UnixMilli(),
		})
	}))

	mux.HandleFunc("/api/stop", auth.Require(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		rtc.CloseAll()
		auth.RotateSession()
		_, _ = bridge.Send(json.RawMessage(`{"cmd":"keepawake","enabled":false}`))
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{"ok": true, "stopped": true})
	}))

	// Diagnostic MJPEG fallback stream
	mux.HandleFunc("/api/mjpeg", auth.Require(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "multipart/x-mixed-replace; boundary=frame")
		ticker := time.NewTicker(100 * time.Millisecond)
		defer ticker.Stop()
		for {
			select {
			case <-r.Context().Done():
				return
			case <-ticker.C:
				jpg := hub.LastJPEG()
				if len(jpg) == 0 {
					continue
				}
				_, _ = fmt.Fprintf(w, "--frame\r\nContent-Type: image/jpeg\r\nContent-Length: %d\r\n\r\n", len(jpg))
				_, _ = w.Write(jpg)
				_, _ = w.Write([]byte("\r\n"))
				if fl, ok := w.(http.Flusher); ok {
					fl.Flush()
				}
			}
		}
	}))

	// WebSocket fallback for control/touch/gestures + ping RTT
	mux.HandleFunc("/ws/control", auth.Require(func(w http.ResponseWriter, r *http.Request) {
		conn, err := wsUpgrader.Upgrade(w, r, nil)
		if err != nil {
			return
		}
		defer conn.Close()
		for {
			_, msg, err := conn.ReadMessage()
			if err != nil {
				return
			}
			var probe struct {
				Cmd string `json:"cmd"`
				Ts  int64  `json:"ts"`
			}
			if json.Unmarshal(msg, &probe) == nil && probe.Cmd == "ping" {
				_ = conn.WriteJSON(map[string]any{"cmd": "pong", "ts": probe.Ts})
				continue
			}
			resp, _ := bridge.Send(json.RawMessage(msg))
			if resp != nil {
				_ = conn.WriteJSON(resp)
			}
		}
	}))

	// Authenticated WebSocket streaming 48 kHz mono int16 LE PCM audio (Tesla Chromium Web Audio API)
	mux.HandleFunc("/ws/audio", auth.Require(func(w http.ResponseWriter, r *http.Request) {
		conn, err := wsUpgrader.Upgrade(w, r, nil)
		if err != nil {
			return
		}
		defer conn.Close()
		ch := hub.SubscribePCM()
		defer hub.UnsubscribePCM(ch)
		for {
			select {
			case <-r.Context().Done():
				return
			case pcm, ok := <-ch:
				if !ok {
					return
				}
				_ = conn.SetWriteDeadline(time.Now().Add(2 * time.Second))
				if err := conn.WriteMessage(websocket.BinaryMessage, pcm); err != nil {
					return
				}
			}
		}
	}))

	// Static web UI
	absWeb, _ := filepath.Abs(*webDir)
	fs := http.FileServer(http.Dir(absWeb))
	mux.Handle("/", http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("X-Frame-Options", "DENY")
		w.Header().Set("Referrer-Policy", "no-referrer")
		fs.ServeHTTP(w, r)
	}))

	srv := &http.Server{
		Addr:              *listenAddr,
		Handler:           mux,
		ReadHeaderTimeout: 5 * time.Second,
	}

	log.Printf("[server] TeslaCast server listening on %s (web=%s, ingest=%s, daemon=%s)",
		fmtAddrNote(*listenAddr), absWeb, *ingestAddr, *daemonAddr)

	if *tlsCert != "" && *tlsKey != "" {
		log.Fatal(srv.ListenAndServeTLS(*tlsCert, *tlsKey))
	} else {
		log.Fatal(srv.ListenAndServe())
	}
}
