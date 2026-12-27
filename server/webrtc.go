package main

import (
	"encoding/json"
	"log"
	"net/http"
	"os"
	"sync"
	"time"

	"github.com/pion/webrtc/v4"
	"github.com/pion/webrtc/v4/pkg/media"
)

type WebRTCManager struct {
	hub    *Hub
	bridge *TouchBridge
	config webrtc.Configuration
	mu     sync.Mutex
	peers  map[*webrtc.PeerConnection]struct{}
}

func NewWebRTCManager(hub *Hub, bridge *TouchBridge) *WebRTCManager {
	iceServers := []webrtc.ICEServer{}
	stun := os.Getenv("TESLACAST_STUN_URL")
	if stun == "" {
		stun = "stun:stun.l.google.com:19302"
	}
	iceServers = append(iceServers, webrtc.ICEServer{URLs: []string{stun}})

	if turnURL := os.Getenv("TESLACAST_TURN_URL"); turnURL != "" {
		iceServers = append(iceServers, webrtc.ICEServer{
			URLs:           []string{turnURL},
			Username:       os.Getenv("TESLACAST_TURN_USER"),
			Credential:     os.Getenv("TESLACAST_TURN_PASS"),
			CredentialType: webrtc.ICECredentialTypePassword,
		})
	}

	return &WebRTCManager{
		hub:    hub,
		bridge: bridge,
		config: webrtc.Configuration{ICEServers: iceServers},
		peers:  make(map[*webrtc.PeerConnection]struct{}),
	}
}

func (m *WebRTCManager) CloseAll() {
	m.mu.Lock()
	defer m.mu.Unlock()
	for pc := range m.peers {
		_ = pc.Close()
		delete(m.peers, pc)
	}
}

func (m *WebRTCManager) HandleOffer(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}

	var offer webrtc.SessionDescription
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 256*1024)).Decode(&offer); err != nil {
		http.Error(w, "invalid offer", http.StatusBadRequest)
		return
	}

	me := &webrtc.MediaEngine{}
	if err := me.RegisterCodec(webrtc.RTPCodecParameters{
		RTPCodecCapability: webrtc.RTPCodecCapability{
			MimeType:    webrtc.MimeTypeH264,
			ClockRate:   90000,
			SDPFmtpLine: "level-asymmetry-allowed=1;packetization-mode=1;profile-level-id=42e01f",
		},
		PayloadType: 102,
	}, webrtc.RTPCodecTypeVideo); err != nil {
		http.Error(w, "codec error", http.StatusInternalServerError)
		return
	}
	if err := me.RegisterCodec(webrtc.RTPCodecParameters{
		RTPCodecCapability: webrtc.RTPCodecCapability{
			MimeType:  webrtc.MimeTypeOpus,
			ClockRate: 48000,
			Channels:  2,
		},
		PayloadType: 111,
	}, webrtc.RTPCodecTypeAudio); err != nil {
		http.Error(w, "audio codec error", http.StatusInternalServerError)
		return
	}

	api := webrtc.NewAPI(webrtc.WithMediaEngine(me))
	pc, err := api.NewPeerConnection(m.config)
	if err != nil {
		http.Error(w, "peer init failed", http.StatusInternalServerError)
		return
	}

	videoTrack, err := webrtc.NewTrackLocalStaticSample(
		webrtc.RTPCodecCapability{MimeType: webrtc.MimeTypeH264}, "video", "teslacast",
	)
	if err != nil {
		_ = pc.Close()
		http.Error(w, "video track error", http.StatusInternalServerError)
		return
	}
	if _, err := pc.AddTrack(videoTrack); err != nil {
		_ = pc.Close()
		http.Error(w, "add video track error", http.StatusInternalServerError)
		return
	}

	audioTrack, err := webrtc.NewTrackLocalStaticSample(
		webrtc.RTPCodecCapability{MimeType: webrtc.MimeTypeOpus}, "audio", "teslacast",
	)
	if err == nil {
		_, _ = pc.AddTrack(audioTrack)
	}

	// DataChannel for ultra-low-latency touch/gesture commands
	pc.OnDataChannel(func(dc *webrtc.DataChannel) {
		if dc.Label() != "control" {
			return
		}
		dc.OnMessage(func(msg webrtc.DataChannelMessage) {
			if msg.IsString && len(msg.Data) > 0 {
				var probe struct {
					Cmd string `json:"cmd"`
					Ts  int64  `json:"ts"`
				}
				if json.Unmarshal(msg.Data, &probe) == nil && probe.Cmd == "ping" {
					resp, _ := json.Marshal(map[string]any{"cmd": "pong", "ts": probe.Ts})
					_ = dc.SendText(string(resp))
					return
				}
				_, _ = m.bridge.Send(json.RawMessage(msg.Data))
			}
		})
	})

	done := make(chan struct{})
	var closeOnce sync.Once
	cleanup := func() {
		closeOnce.Do(func() {
			close(done)
			m.mu.Lock()
			delete(m.peers, pc)
			m.mu.Unlock()
			_ = pc.Close()
		})
	}

	pc.OnConnectionStateChange(func(state webrtc.PeerConnectionState) {
		log.Printf("[webrtc] state=%s", state.String())
		if state == webrtc.PeerConnectionStateFailed ||
			state == webrtc.PeerConnectionStateClosed ||
			state == webrtc.PeerConnectionStateDisconnected {
			cleanup()
		}
	})

	m.mu.Lock()
	m.peers[pc] = struct{}{}
	m.mu.Unlock()

	if err := pc.SetRemoteDescription(offer); err != nil {
		cleanup()
		http.Error(w, "set remote failed", http.StatusBadRequest)
		return
	}
	answer, err := pc.CreateAnswer(nil)
	if err != nil {
		cleanup()
		http.Error(w, "create answer failed", http.StatusInternalServerError)
		return
	}

	gatherComplete := webrtc.GatheringCompletePromise(pc)
	if err := pc.SetLocalDescription(answer); err != nil {
		cleanup()
		http.Error(w, "set local failed", http.StatusInternalServerError)
		return
	}
	select {
	case <-gatherComplete:
	case <-time.After(4 * time.Second):
	}

	// Forward H.264 Annex-B frames from Hub -> WebRTC video track
	go func() {
		vCh := m.hub.SubscribeVideo()
		defer m.hub.UnsubscribeVideo(vCh)
		var lastPTS uint64
		for {
			select {
			case <-done:
				return
			case f, ok := <-vCh:
				if !ok {
					return
				}
				dur := 41667 * time.Microsecond // default ~24 fps
				if lastPTS > 0 && f.PTSUs > lastPTS && (f.PTSUs-lastPTS) < 500000 {
					dur = time.Duration(f.PTSUs-lastPTS) * time.Microsecond
				}
				lastPTS = f.PTSUs
				_ = videoTrack.WriteSample(media.Sample{
					Data:     f.Payload,
					Duration: dur,
				})
			}
		}
	}()

	// Forward Opus frames (when provided as type 0x03) -> WebRTC audio track
	if audioTrack != nil {
		go func() {
			aCh := m.hub.SubscribeOpus()
			defer m.hub.UnsubscribeOpus(aCh)
			for {
				select {
				case <-done:
					return
				case f, ok := <-aCh:
					if !ok {
						return
					}
					_ = audioTrack.WriteSample(media.Sample{
						Data:     f.Payload,
						Duration: 20 * time.Millisecond,
					})
				}
			}
		}()
	}

	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(pc.LocalDescription())
}
