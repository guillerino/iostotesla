package main

import (
	"bufio"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net"
	"sync"
	"time"
)

const (
	FrameTypeH264      byte = 0x01
	FrameTypeAudioPCM  byte = 0x02
	FrameTypeAudioOpus byte = 0x03
	FrameTypeAudioMic  byte = 0x04
	FrameTypeJPEG      byte = 0x05
	FrameTypeTelemetry byte = 0x10
	FrameTypePing      byte = 0xFF
	MaxFramePayload         = 4 * 1024 * 1024
)

type MediaFrame struct {
	Type    byte
	Flags   byte
	PTSUs   uint64
	Payload []byte
}

type Telemetry struct {
	Width           int     `json:"width"`
	Height          int     `json:"height"`
	FPS             int     `json:"fps"`
	ExtMemMB        float64 `json:"extMemMB"`
	AudioSampleRate int     `json:"audioSampleRate"`
	AudioChannels   int     `json:"audioChannels"`
	AudioSource     string  `json:"audioSource"`
	LastFrameUnixMs int64   `json:"lastFrameUnixMs"`
	SourceConnected bool    `json:"sourceConnected"`
}

type Hub struct {
	mu           sync.RWMutex
	videoSubs    map[chan MediaFrame]struct{}
	audioPCMSubs map[chan []byte]struct{}
	opusSubs     map[chan MediaFrame]struct{}
	lastJPEG     []byte
	lastSPS      []byte
	telemetry    Telemetry
}

func NewHub() *Hub {
	return &Hub{
		videoSubs:    make(map[chan MediaFrame]struct{}),
		audioPCMSubs: make(map[chan []byte]struct{}),
		opusSubs:     make(map[chan MediaFrame]struct{}),
	}
}

func (h *Hub) SubscribeVideo() chan MediaFrame {
	ch := make(chan MediaFrame, 16)
	h.mu.Lock()
	h.videoSubs[ch] = struct{}{}
	h.mu.Unlock()
	return ch
}

func (h *Hub) UnsubscribeVideo(ch chan MediaFrame) {
	h.mu.Lock()
	delete(h.videoSubs, ch)
	close(ch)
	h.mu.Unlock()
}

func (h *Hub) SubscribePCM() chan []byte {
	ch := make(chan []byte, 32)
	h.mu.Lock()
	h.audioPCMSubs[ch] = struct{}{}
	h.mu.Unlock()
	return ch
}

func (h *Hub) UnsubscribePCM(ch chan []byte) {
	h.mu.Lock()
	delete(h.audioPCMSubs, ch)
	close(ch)
	h.mu.Unlock()
}

func (h *Hub) SubscribeOpus() chan MediaFrame {
	ch := make(chan MediaFrame, 32)
	h.mu.Lock()
	h.opusSubs[ch] = struct{}{}
	h.mu.Unlock()
	return ch
}

func (h *Hub) UnsubscribeOpus(ch chan MediaFrame) {
	h.mu.Lock()
	delete(h.opusSubs, ch)
	close(ch)
	h.mu.Unlock()
}

func (h *Hub) Snapshot() Telemetry {
	h.mu.RLock()
	defer h.mu.RUnlock()
	t := h.telemetry
	if t.LastFrameUnixMs > 0 && time.Now().UnixMilli()-t.LastFrameUnixMs > 3000 {
		t.SourceConnected = false
	}
	return t
}

func (h *Hub) LastJPEG() []byte {
	h.mu.RLock()
	defer h.mu.RUnlock()
	if len(h.lastJPEG) == 0 {
		return nil
	}
	cp := make([]byte, len(h.lastJPEG))
	copy(cp, h.lastJPEG)
	return cp
}

func (h *Hub) Publish(f MediaFrame) {
	nowMs := time.Now().UnixMilli()
	h.mu.Lock()
	switch f.Type {
	case FrameTypeH264:
		h.telemetry.LastFrameUnixMs = nowMs
		h.telemetry.SourceConnected = true
		if f.Flags&0x01 != 0 {
			h.lastSPS = append([]byte(nil), f.Payload...)
		}
		for ch := range h.videoSubs {
			select {
			case ch <- f:
			default: // drop oldest-pressure safely rather than stalling capture
			}
		}
	case FrameTypeAudioPCM, FrameTypeAudioMic:
		cp := make([]byte, len(f.Payload))
		copy(cp, f.Payload)
		for ch := range h.audioPCMSubs {
			select {
			case ch <- cp:
			default:
			}
		}
	case FrameTypeAudioOpus:
		for ch := range h.opusSubs {
			select {
			case ch <- f:
			default:
			}
		}
	case FrameTypeJPEG:
		h.telemetry.LastFrameUnixMs = nowMs
		h.telemetry.SourceConnected = true
		h.lastJPEG = append([]byte(nil), f.Payload...)
	case FrameTypeTelemetry:
		var t Telemetry
		if err := json.Unmarshal(f.Payload, &t); err == nil {
			t.LastFrameUnixMs = h.telemetry.LastFrameUnixMs
			t.SourceConnected = h.telemetry.SourceConnected
			h.telemetry = t
		}
	}
	h.mu.Unlock()
}

func (h *Hub) SetSourceConnected(v bool) {
	h.mu.Lock()
	h.telemetry.SourceConnected = v
	h.mu.Unlock()
}

func StartTCSTIngest(addr string, hub *Hub) error {
	ln, err := net.Listen("tcp", addr)
	if err != nil {
		return err
	}
	log.Printf("[ingest] Listening for TCST stream on %s (loopback)", addr)
	go func() {
		for {
			conn, err := ln.Accept()
			if err != nil {
				log.Printf("[ingest] accept error: %v", err)
				return
			}
			go handleIngestConn(conn, hub)
		}
	}()
	return nil
}

func handleIngestConn(conn net.Conn, hub *Hub) {
	defer conn.Close()
	log.Printf("[ingest] Capture source connected: %s", conn.RemoteAddr())
	hub.SetSourceConnected(true)
	defer hub.SetSourceConnected(false)

	r := bufio.NewReaderSize(conn, 256*1024)
	hdr := make([]byte, 18)

	for {
		if _, err := io.ReadFull(r, hdr); err != nil {
			if err != io.EOF {
				log.Printf("[ingest] read header error: %v", err)
			}
			return
		}
		if string(hdr[0:4]) != "TCST" {
			log.Printf("[ingest] invalid magic, dropping connection")
			return
		}
		fType := hdr[4]
		fFlags := hdr[5]
		ptsUs := binary.BigEndian.Uint64(hdr[6:14])
		length := binary.BigEndian.Uint32(hdr[14:18])
		if length > MaxFramePayload {
			log.Printf("[ingest] payload too large (%d), dropping", length)
			return
		}
		payload := make([]byte, length)
		if length > 0 {
			if _, err := io.ReadFull(r, payload); err != nil {
				return
			}
		}
		hub.Publish(MediaFrame{
			Type:    fType,
			Flags:   fFlags,
			PTSUs:   ptsUs,
			Payload: payload,
		})
	}
}

// StartUDPAudioTap receives optional fallback PCM packets ("TPCM" + raw int16 LE) from mediaserverd tweak.
func StartUDPAudioTap(addr string, hub *Hub) error {
	udpAddr, err := net.ResolveUDPAddr("udp", addr)
	if err != nil {
		return err
	}
	conn, err := net.ListenUDP("udp", udpAddr)
	if err != nil {
		return err
	}
	log.Printf("[audio-tap] Listening for fallback UDP PCM on %s", addr)
	go func() {
		defer conn.Close()
		buf := make([]byte, 2048)
		for {
			n, _, err := conn.ReadFromUDP(buf)
			if err != nil {
				return
			}
			if n > 4 && string(buf[0:4]) == "TPCM" {
				pcm := make([]byte, n-4)
				copy(pcm, buf[4:n])
				hub.Publish(MediaFrame{
					Type:    FrameTypeAudioPCM,
					Payload: pcm,
				})
			}
		}
	}()
	return nil
}

func fmtAddrNote(addr string) string {
	host, _, err := net.SplitHostPort(addr)
	if err != nil {
		return addr
	}
	if host == "127.0.0.1" || host == "localhost" {
		return fmt.Sprintf("%s (loopback only)", addr)
	}
	return addr
}
