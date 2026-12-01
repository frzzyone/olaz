package main

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net"
	"strconv"
	"sync"
	"sync/atomic"
	"time"

	http0 "github.com/bogdanfinn/fhttp"
	"github.com/bogdanfinn/tls-client/profiles"
	utls "github.com/bogdanfinn/utls"
	"github.com/bogdanfinn/websocket"
)

// WebSockets dial with the same ClientHello as the HTTP path (Chrome 108's utls spec), so the
// realtime channel's handshake is indistinguishable too. The websocket fork is fhttp-based, so
// the handshake request's headers keep the order Olaz set them in.

type wsOpenSpec struct {
	URL       string      `json:"url"`
	Headers   [][2]string `json:"headers"`
	Protocols []string    `json:"protocols"`
}

const (
	wsWriteTimeout = 60 * time.Second
	// Unsent bytes one socket may hold (a single larger message still goes out on its own).
	maxQueuedBytes = 16 << 20
)

type wsMessage struct {
	kind    int
	payload []byte
}

// wsSession writes from its own goroutine: a peer that stops reading must not hold up the
// command loop, which every other request goes through.
type wsSession struct {
	conn   *websocket.Conn
	queue  chan wsMessage
	queued atomic.Int64
	failed atomic.Bool // a write failed: WSCLOSED reports 1006
	done   chan struct{}
	closed sync.Once
}

// dialTLSChrome performs the TCP connection and the TLS handshake with Chrome 108's ClientHello.
func dialTLSChrome(ctx context.Context, network, addr string) (net.Conn, error) {
	host, _, err := net.SplitHostPort(addr)
	if err != nil {
		host = addr
	}
	raw, err := (&net.Dialer{Timeout: 15 * time.Second}).DialContext(ctx, network, addr)
	if err != nil {
		return nil, err
	}
	// Chrome_108 has no ClientHelloSpec factory in this utls build (ToSpec → "please implement this method"),
	// so dial with the predefined ClientHelloID itself. Chrome offers only http/1.1 in ALPN on a WebSocket's
	// connection (the upgrade is HTTP/1.1); do the same, or the server may pick h2 and refuse the upgrade.
	uconn := utls.UClient(raw, &utls.Config{ServerName: host, NextProtos: []string{"http/1.1"}},
		profiles.Chrome_108.GetClientHelloId(), false, false, true)
	if err := uconn.BuildHandshakeState(); err != nil {
		raw.Close()
		return nil, err
	}
	for _, ext := range uconn.Extensions {
		if alpn, ok := ext.(*utls.ALPNExtension); ok {
			alpn.AlpnProtocols = []string{"http/1.1"}
		}
	}
	if err := uconn.MarshalClientHello(); err != nil {
		raw.Close()
		return nil, err
	}
	if err := uconn.HandshakeContext(ctx); err != nil {
		raw.Close()
		return nil, err
	}
	return uconn, nil
}

func openWebSocket(ctx context.Context, release func(), c *conn, id, jsonSpec string) {
	defer release()
	spec := wsOpenSpec{}
	if err := json.Unmarshal([]byte(jsonSpec), &spec); err != nil {
		_ = c.writeJSONLine("WSERR "+id+" ", map[string]string{"error": "bad json: " + err.Error()})
		return
	}

	header := make(http0.Header)
	var order []string
	for _, entry := range spec.Headers {
		if entry[0] == "" {
			continue
		}
		header.Set(entry[0], entry[1])
		order = append(order, entry[0])
	}
	// fhttp only sends headers registered in HeaderOrderKey (in that order).
	header[http0.HeaderOrderKey] = order

	dialer := &websocket.Dialer{
		NetDialContext:    (&net.Dialer{Timeout: 15 * time.Second}).DialContext, // plain ws://
		NetDialTLSContext: dialTLSChrome,                                        // wss://, Chrome's ClientHello
		HandshakeTimeout:  15 * time.Second,
		Subprotocols:      spec.Protocols,
		// Chromium offers permessage-deflate on websocket upgrades.
		EnableCompression: true,
	}
	ws, response, err := dialer.DialContext(ctx, spec.URL, header)
	if err == nil && ctx.Err() != nil { // closed while opening
		ws.Close()
		err = ctx.Err()
	}
	if err != nil {
		status := 0
		if response != nil {
			status = response.StatusCode
		}
		reason := err.Error()
		if len(reason) > 300 {
			reason = reason[:300]
		}
		_ = c.writeJSONLine("WSERR "+id+" ", struct {
			Error  string `json:"error"`
			Status int    `json:"status"`
		}{Error: reason, Status: status})
		return
	}

	session := &wsSession{conn: ws, queue: make(chan wsMessage, 1024), done: make(chan struct{})}
	c.mu.Lock()
	c.sockets[id] = session
	c.mu.Unlock()
	go session.writeLoop()
	// Covers a CANCEL or WSCLOSE that found no session yet, and the end of the Olaz connection.
	defer context.AfterFunc(ctx, session.finish)()
	defer func() {
		session.finish()
		c.mu.Lock()
		delete(c.sockets, id)
		c.mu.Unlock()
	}()

	negotiated := ""
	if response != nil && len(response.Header) > 0 {
		if values := response.Header["Sec-WebSocket-Protocol"]; len(values) > 0 {
			negotiated = values[0]
		}
	}
	_ = c.writeJSONLine("WSOPENED "+id+" ", map[string]string{"protocol": negotiated})

	// Read pump: every message goes back to Olaz; a close frame or error ends the session.
	for {
		messageType, payload, readErr := ws.ReadMessage()
		if readErr != nil {
			code, reason := closeDetails(readErr)
			if session.failed.Load() {
				code = 1006
			}
			_ = c.writeJSONLine("WSCLOSED "+id+" "+strconv.Itoa(code)+" ", map[string]string{"reason": reason})
			return
		}
		kind := "binary"
		if messageType == websocket.TextMessage {
			kind = "text"
		}
		if err := c.writeLineAndBytes("WSMSG "+id+" "+kind+" "+strconv.Itoa(len(payload))+"\n", payload); err != nil {
			return
		}
	}
}

func (s *wsSession) finish() {
	s.closed.Do(func() {
		close(s.done)
		s.conn.Close()
	})
}

func (s *wsSession) fail() {
	s.failed.Store(true)
	s.finish()
}

func (s *wsSession) writeLoop() {
	for {
		select {
		case <-s.done:
			return
		case message := <-s.queue:
			if message.kind == websocket.CloseMessage {
				_ = s.conn.WriteControl(message.kind, message.payload, time.Now().Add(5*time.Second))
				s.finish() // the read pump's error reports WSCLOSED
				return
			}
			_ = s.conn.SetWriteDeadline(time.Now().Add(wsWriteTimeout))
			if err := s.conn.WriteMessage(message.kind, message.payload); err != nil {
				s.fail()
				return
			}
			s.queued.Add(-int64(len(message.payload)))
		}
	}
}

// enqueue never blocks: a peer too far behind loses its socket.
func (s *wsSession) enqueue(kind int, payload []byte) {
	size := int64(len(payload))
	if total := s.queued.Add(size); total > maxQueuedBytes && total != size {
		s.fail()
		return
	}
	select {
	case s.queue <- wsMessage{kind, payload}:
	default:
		s.fail()
	}
}

func (c *conn) socket(id string) *wsSession {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.sockets[id]
}

func sendWebSocket(c *conn, id, kind string, payload []byte) {
	session := c.socket(id)
	if session == nil {
		return
	}
	messageType := websocket.BinaryMessage
	if kind == "text" {
		messageType = websocket.TextMessage
	}
	session.enqueue(messageType, payload)
}

func closeWebSocket(c *conn, id string, code int) {
	if session := c.socket(id); session != nil {
		session.enqueue(websocket.CloseMessage, websocket.FormatCloseMessage(code, ""))
	} else {
		c.cancel(id) // still opening
	}
}

// closeDetails maps a read error to the websocket close code (1006 for anything abnormal).
func closeDetails(err error) (int, string) {
	var closeErr *websocket.CloseError
	if errors.As(err, &closeErr) {
		return closeErr.Code, closeErr.Text
	}
	if errors.Is(err, io.EOF) || errors.Is(err, io.ErrUnexpectedEOF) || errors.Is(err, net.ErrClosed) {
		return 1005, ""
	}
	if errors.Is(err, context.Canceled) {
		return 1000, ""
	}
	return 1006, ""
}
