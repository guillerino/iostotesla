package main

import (
	"bufio"
	"encoding/json"
	"net"
	"sync"
	"time"
)

type TouchBridge struct {
	addr  string
	token string
	mu    sync.Mutex
	conn  net.Conn
}

func NewTouchBridge(addr, token string) *TouchBridge {
	return &TouchBridge{addr: addr, token: token}
}

func (b *TouchBridge) Send(raw json.RawMessage) (map[string]any, error) {
	b.mu.Lock()
	defer b.mu.Unlock()

	var payload map[string]any
	if err := json.Unmarshal(raw, &payload); err != nil {
		return nil, err
	}
	if b.token != "" {
		payload["token"] = b.token
	}
	line, err := json.Marshal(payload)
	if err != nil {
		return nil, err
	}
	line = append(line, '\n')

	if b.conn == nil {
		c, err := net.DialTimeout("tcp", b.addr, 500*time.Millisecond)
		if err != nil {
			return map[string]any{"ok": false, "error": "iphonetd_offline"}, err
		}
		b.conn = c
	}

	_ = b.conn.SetDeadline(time.Now().Add(800 * time.Millisecond))
	if _, err := b.conn.Write(line); err != nil {
		_ = b.conn.Close()
		b.conn = nil
		return map[string]any{"ok": false, "error": "iphonetd_write_failed"}, err
	}

	reader := bufio.NewReader(b.conn)
	respLine, err := reader.ReadBytes('\n')
	if err != nil {
		_ = b.conn.Close()
		b.conn = nil
		return map[string]any{"ok": false, "error": "iphonetd_read_failed"}, err
	}

	var resp map[string]any
	if err := json.Unmarshal(respLine, &resp); err != nil {
		return map[string]any{"ok": false, "error": "iphonetd_bad_json"}, err
	}
	return resp, nil
}
