package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"os"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	http "github.com/bogdanfinn/fhttp"
	tls_client "github.com/bogdanfinn/tls-client"
	"github.com/bogdanfinn/tls-client/profiles"
)

// Protocol (one line per command, LF-terminated; binary payloads are exactly <len> bytes and
// are followed immediately by the next frame, with no trailing newline):
//
//	client → server                          server → client
//	HELLO                                    OK <version> <profile>
//	REQ <id> {json}                          RES <id> {json}              (complete response)
//	                                         RESHEAD <id> {json}          (stream: headers only)
//	                                         CHUNK <id> <len>\n<bytes>    (stream body)
//	                                         END <id>                     (stream finished)
//	                                         ERR <id> {json}              (request failed)
//	CANCEL <id>
//	WSOPEN <id> {json}                       WSOPENED <id> {json} | WSERR <id> {json}
//	WSSEND <id> text|binary <len>\n<bytes>   WSMSG <id> text|binary <len>\n<bytes>
//	WSCLOSE <id> <code>                      WSCLOSED <id> <code> {json}
//	SHUTDOWN
//
// REQ JSON (one line): {"method","url","headers":[["name","value"],…],"bodyB64":"",
// "timeoutMs":0,"stream":false,"follow":true,"maxBytes":0,"idleMs":30000,"firstByteMs":0}
// RES JSON: {"status","statusText","headers":[[…]],"url","bodyB64","error"}

type httpRequestSpec struct {
	Method      string      `json:"method"`
	URL         string      `json:"url"`
	Headers     [][2]string `json:"headers"`
	BodyB64     string      `json:"bodyB64"`
	TimeoutMs   int         `json:"timeoutMs"`
	Stream      bool        `json:"stream"`
	Follow      bool        `json:"follow"`
	MaxBytes    int64       `json:"maxBytes"`
	IdleMs      int         `json:"idleMs"`
	FirstByteMs int         `json:"firstByteMs"`
}

type httpResponseSpec struct {
	Status     int         `json:"status"`
	StatusText string      `json:"statusText"`
	Headers    [][2]string `json:"headers"`
	URL        string      `json:"url"`
	BodyB64    string      `json:"bodyB64,omitempty"`
	Error      string      `json:"error,omitempty"`
}

// Two pooled clients: redirects followed (normal traffic) and not (Swift re-issues those so
// per-hop headers stay under its control, exactly like the URLSession path).
// Neither has an overall timeout: it would also cut long downloads. Requests carry their own.
var (
	httpFollow, httpNoFollow tls_client.HttpClient
	clientsOnce              sync.Once
	clientsErr               error
)

func httpClients() (follow, noFollow tls_client.HttpClient, err error) {
	clientsOnce.Do(func() {
		options := []tls_client.HttpClientOption{
			tls_client.WithTimeoutSeconds(0),
			tls_client.WithDialContext(dialBounded),
			tls_client.WithClientProfile(profiles.Chrome_108),
			tls_client.WithCookieJar(nil), // Olaz passes cookies explicitly and harvests Set-Cookie itself
		}
		httpFollow, clientsErr = tls_client.NewHttpClient(tls_client.NewNoopLogger(), options...)
		if clientsErr == nil {
			noFollowOptions := append(append([]tls_client.HttpClientOption{}, options...), tls_client.WithNotFollowRedirects())
			httpNoFollow, clientsErr = tls_client.NewHttpClient(tls_client.NewNoopLogger(), noFollowOptions...)
		}
	})
	return httpFollow, httpNoFollow, clientsErr
}

// Nanoseconds; changed by tests while connections from earlier ones still end.
var handshakeTimeout, streamStartTimeout atomic.Int64

func init() {
	handshakeTimeout.Store(int64(15 * time.Second))
	streamStartTimeout.Store(int64(60 * time.Second))
}

// dialBounded bounds connecting and the TLS handshake. The library holds a lock over the first dial to a host, so a
// server that accepts and stays silent would hold up every other request for as long as this one may take.
func dialBounded(ctx context.Context, network, address string) (net.Conn, error) {
	conn, err := (&net.Dialer{Timeout: time.Duration(handshakeTimeout.Load())}).DialContext(ctx, network, address)
	if err != nil {
		return nil, err
	}
	return &handshakeConn{Conn: conn}, nil
}

// handshakeConn has a deadline from the ClientHello to our second flight, which answers the server's. Writes are
// sequential until then: the handshake is the connection's only user.
type handshakeConn struct {
	net.Conn
	writes int
}

func (c *handshakeConn) Write(data []byte) (int, error) {
	if c.writes < 2 {
		c.writes++
		switch {
		case c.writes == 1 && len(data) > 0 && data[0] == 0x16: // a TLS handshake record
			_ = c.SetDeadline(time.Now().Add(time.Duration(handshakeTimeout.Load())))
		case c.writes == 1: // plain HTTP
			c.writes = 2
		default:
			_ = c.SetDeadline(time.Time{})
		}
	}
	return c.Conn.Write(data)
}

// do keeps the request's deadline even where the library does not (it waits for its locks without looking at the context).
func do(ctx context.Context, client tls_client.HttpClient, request *http.Request) (*http.Response, error) {
	type result struct {
		response *http.Response
		err      error
	}
	done := make(chan result, 1)
	go func() {
		response, err := client.Do(request)
		done <- result{response, err}
	}()
	select {
	case r := <-done:
		return r.response, r.err
	case <-ctx.Done():
		go func() {
			if r := <-done; r.response != nil {
				r.response.Body.Close()
			}
		}()
		return nil, ctx.Err()
	}
}

// defaultRequestTimeout bounds a non-streaming request that names neither a timeout nor a first-byte limit (a variable for tests).
var defaultRequestTimeout = 600 * time.Second

// conn is one Olaz↔helper connection: commands are read sequentially, replies are written
// from many goroutines under a lock.
// Requests and sockets belong to it and end with it.
type conn struct {
	net.Conn
	writeMu sync.Mutex

	ctx     context.Context
	mu      sync.Mutex
	cancels map[string]context.CancelFunc
	sockets map[string]*wsSession
}

// register makes id cancellable. Called by the command loop, so a CANCEL that follows finds it.
func (c *conn) register(id string) (context.Context, func()) {
	ctx, cancel := context.WithCancel(c.ctx)
	c.mu.Lock()
	c.cancels[id] = cancel
	c.mu.Unlock()
	return ctx, func() {
		c.mu.Lock()
		delete(c.cancels, id)
		c.mu.Unlock()
		cancel()
	}
}

func (c *conn) cancel(id string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if cancel, ok := c.cancels[id]; ok {
		cancel()
	}
}

func (c *conn) writeLine(line string) error {
	c.writeMu.Lock()
	defer c.writeMu.Unlock()
	_, err := c.Conn.Write([]byte(line))
	return err
}

func (c *conn) writeLineAndBytes(line string, payload []byte) error {
	c.writeMu.Lock()
	defer c.writeMu.Unlock()
	if _, err := c.Conn.Write([]byte(line)); err != nil {
		return err
	}
	_, err := c.Conn.Write(payload)
	return err
}

func (c *conn) writeJSONLine(prefix string, value any) error {
	encoded, err := json.Marshal(value)
	if err != nil {
		return err
	}
	return c.writeLine(prefix + string(encoded) + "\n")
}

func handleConn(nc net.Conn) {
	defer nc.Close()
	ctx, cancelAll := context.WithCancel(context.Background())
	defer cancelAll()
	c := &conn{Conn: nc, ctx: ctx, cancels: map[string]context.CancelFunc{}, sockets: map[string]*wsSession{}}

	reader := bufio.NewReaderSize(nc, 64<<10)
	for {
		line, err := reader.ReadString('\n')
		if err != nil {
			if !errors.Is(err, io.EOF) {
				log.Printf("read: %v", err)
			}
			return
		}
		line = strings.TrimRight(line, "\n")
		command, id, rest := splitCommand(line)
		switch command {
		case "HELLO":
			_ = c.writeLine("OK " + strconv.Itoa(helperVersion) + " " + profileName + "\n")
		case "REQ":
			if id == "" {
				continue
			}
			if debugPath := os.Getenv("FP_DEBUG"); debugPath != "" {
				if file, err := os.OpenFile(debugPath, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600); err == nil {
					fmt.Fprintf(file, "REQ-LINE: %q\n", line)
					file.Close()
				}
			}
			ctx, release := c.register(id)
			go func(id, jsonSpec string) {
				defer release()
				spec := httpRequestSpec{}
				if err := json.Unmarshal([]byte(jsonSpec), &spec); err != nil {
					_ = c.writeJSONLine("ERR "+id+" ", httpResponseSpec{Error: "bad request json: " + err.Error()})
					return
				}
				if spec.Stream {
					performStream(ctx, c, id, spec)
				} else {
					performRequest(ctx, c, id, spec)
				}
			}(id, rest)
		case "CANCEL":
			if id != "" {
				c.cancel(id)
			}
		case "WSOPEN":
			if id != "" {
				ctx, release := c.register(id)
				go openWebSocket(ctx, release, c, id, rest)
			}
		case "WSSEND":
			// rest = "text|binary <len>"
			parts := strings.SplitN(rest, " ", 2)
			if id == "" || len(parts) != 2 {
				continue
			}
			length, err := strconv.Atoi(parts[1])
			if err != nil || length < 0 {
				continue
			}
			payload := make([]byte, length)
			if _, err := io.ReadFull(reader, payload); err != nil {
				log.Printf("wssend read: %v", err)
				return
			}
			sendWebSocket(c, id, parts[0], payload)
		case "WSCLOSE":
			code := 1000
			if value, err := strconv.Atoi(rest); err == nil {
				code = value
			}
			if id != "" {
				closeWebSocket(c, id, code)
			}
		case "SHUTDOWN":
			_ = c.writeLine("BYE\n")
			return
		}
	}
}

// "REQ <id> <json…>" → ("REQ", "<id>", "<json…>")
func splitCommand(line string) (command, id, rest string) {
	first := strings.IndexByte(line, ' ')
	if first < 0 {
		return line, "", ""
	}
	command = line[:first]
	remainder := line[first+1:]
	second := strings.IndexByte(remainder, ' ')
	if second < 0 {
		return command, remainder, ""
	}
	return command, remainder[:second], remainder[second+1:]
}

// ---- HTTP ----

func newUpstreamRequest(ctx context.Context, spec httpRequestSpec) (*http.Request, error) {
	var body io.Reader
	if spec.BodyB64 != "" {
		decoded, err := base64.StdEncoding.DecodeString(spec.BodyB64)
		if err != nil {
			return nil, errors.New("bad bodyB64: " + err.Error())
		}
		body = bytes.NewReader(decoded)
	}
	request, err := http.NewRequestWithContext(ctx, spec.Method, spec.URL, body)
	if err != nil {
		return nil, err
	}
	// fhttp only sends headers listed in HeaderOrderKey (in that order); headers not
	// registered there are dropped. Registering every header also pins the wire order.
	var order []string
	for _, header := range spec.Headers {
		if header[0] == "" {
			continue
		}
		request.Header.Set(header[0], header[1])
		order = append(order, header[0])
	}
	request.Header[http.HeaderOrderKey] = order
	return request, nil
}

// non-streaming: the whole body in one RES frame (base64, capped).
func performRequest(ctx context.Context, c *conn, id string, spec httpRequestSpec) {
	var cancel context.CancelFunc
	var watchdog *stallWatchdog
	switch {
	case spec.TimeoutMs > 0:
		ctx, cancel = context.WithTimeout(ctx, time.Duration(spec.TimeoutMs)*time.Millisecond)
	case spec.FirstByteMs > 0: // no limit on the whole exchange, only on silence
		ctx, cancel = context.WithCancel(ctx)
		idle := time.Duration(spec.IdleMs) * time.Millisecond
		if idle <= 0 {
			idle = 30 * time.Second
		}
		watchdog = newStallWatchdog(cancel, idle, time.Duration(spec.FirstByteMs)*time.Millisecond)
		defer watchdog.stop()
	default:
		ctx, cancel = context.WithTimeout(ctx, defaultRequestTimeout)
	}
	defer cancel()
	failure := func(err error) string {
		if watchdog != nil && watchdog.fired() {
			return "timeout: no data from the server"
		}
		return cleanError(err)
	}

	follow, noFollow, err := httpClients()
	if err != nil {
		_ = c.writeJSONLine("ERR "+id+" ", httpResponseSpec{Error: "client: " + err.Error()})
		return
	}
	client := follow
	if !spec.Follow {
		client = noFollow
	}
	request, err := newUpstreamRequest(ctx, spec)
	if err != nil {
		_ = c.writeJSONLine("ERR "+id+" ", httpResponseSpec{Error: err.Error()})
		return
	}
	if debugPath := os.Getenv("FP_DEBUG"); debugPath != "" {
		if file, err := os.OpenFile(debugPath, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600); err == nil {
			fmt.Fprintf(file, "REQ-HEADERS: %v\n", request.Header)
			file.Close()
		}
	}
	response, err := do(ctx, client, request)
	if err != nil {
		_ = c.writeJSONLine("ERR "+id+" ", httpResponseSpec{Error: "request: " + failure(err)})
		return
	}
	defer response.Body.Close()

	const maxBufferedBody = 64 << 20
	limit := int64(maxBufferedBody)
	if spec.MaxBytes > 0 && spec.MaxBytes < limit {
		limit = spec.MaxBytes
	}
	var source io.Reader = response.Body
	if watchdog != nil {
		source = activityReader{source, watchdog}
	}
	body, err := io.ReadAll(io.LimitReader(source, limit+1))
	if err != nil {
		_ = c.writeJSONLine("ERR "+id+" ", httpResponseSpec{Error: "body: " + failure(err)})
		return
	}
	if int64(len(body)) > limit {
		_ = c.writeJSONLine("ERR "+id+" ", httpResponseSpec{Error: "body too large; use stream"})
		return
	}
	_ = c.writeJSONLine("RES "+id+" ", httpResponseSpec{
		Status:     response.StatusCode,
		StatusText: response.Status,
		Headers:    responseHeaders(response),
		URL:        response.Request.URL.String(),
		BodyB64:    base64.StdEncoding.EncodeToString(body),
	})
}

// streaming: RESHEAD, then CHUNK frames until END (or ERR). Redirects are answered as a
// complete RES so Swift can re-issue them with its own per-hop headers. END means the body
// was read to its end: a stalled or cancelled stream is an ERR.
func performStream(ctx context.Context, c *conn, id string, spec httpRequestSpec) {
	ctx, requestCancel := context.WithCancel(ctx)
	defer requestCancel()
	idle := time.Duration(spec.IdleMs) * time.Millisecond
	if idle <= 0 {
		idle = 30 * time.Second
	}
	// Started before the request: the wait for the response headers counts as well.
	firstByte := time.Duration(spec.FirstByteMs) * time.Millisecond
	if firstByte <= 0 {
		firstByte = time.Duration(streamStartTimeout.Load())
	}
	watchdog := newStallWatchdog(requestCancel, idle, firstByte)
	defer watchdog.stop()
	failure := func(err error) string {
		if watchdog.fired() {
			return "timeout: no data from the server"
		}
		return cleanError(err)
	}

	follow, noFollow, err := httpClients()
	if err != nil {
		_ = c.writeJSONLine("ERR "+id+" ", httpResponseSpec{Error: "client: " + err.Error()})
		return
	}
	client := follow
	if !spec.Follow {
		client = noFollow
	}
	request, err := newUpstreamRequest(ctx, spec)
	if err != nil {
		_ = c.writeJSONLine("ERR "+id+" ", httpResponseSpec{Error: err.Error()})
		return
	}
	if debugPath := os.Getenv("FP_DEBUG"); debugPath != "" {
		if file, err := os.OpenFile(debugPath, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600); err == nil {
			fmt.Fprintf(file, "REQ-HEADERS: %v\n", request.Header)
			file.Close()
		}
	}
	response, err := do(ctx, client, request)
	if err != nil {
		_ = c.writeJSONLine("ERR "+id+" ", httpResponseSpec{Error: "request: " + failure(err)})
		return
	}
	defer response.Body.Close()

	if response.StatusCode >= 300 && response.StatusCode < 400 {
		body, _ := io.ReadAll(io.LimitReader(response.Body, 1<<20))
		_ = c.writeJSONLine("RES "+id+" ", httpResponseSpec{
			Status:     response.StatusCode,
			StatusText: response.Status,
			Headers:    responseHeaders(response),
			URL:        response.Request.URL.String(),
			BodyB64:    base64.StdEncoding.EncodeToString(body),
		})
		return
	}

	_ = c.writeJSONLine("RESHEAD "+id+" ", httpResponseSpec{
		Status:     response.StatusCode,
		StatusText: response.Status,
		Headers:    responseHeaders(response),
		URL:        response.Request.URL.String(),
	})

	if spec.FirstByteMs <= 0 { // the limit was for the headers; from here on only silence counts
		watchdog.activity()
	}
	var total int64
	buffer := make([]byte, 64<<10)
	for {
		if total > 0 {
			watchdog.activity()
		}
		n, readErr := response.Body.Read(buffer)
		if n > 0 {
			total += int64(n)
			if spec.MaxBytes > 0 && total > spec.MaxBytes {
				_ = c.writeJSONLine("ERR "+id+" ", httpResponseSpec{Error: "body too large"})
				return
			}
			if err := c.writeLineAndBytes("CHUNK "+id+" "+strconv.Itoa(n)+"\n", buffer[:n]); err != nil {
				return // Olaz went away
			}
		}
		if readErr != nil {
			if errors.Is(readErr, io.EOF) {
				_ = c.writeLine("END " + id + "\n")
			} else {
				_ = c.writeJSONLine("ERR "+id+" ", httpResponseSpec{Error: "body: " + failure(readErr)})
			}
			return
		}
	}
}

func responseHeaders(response *http.Response) [][2]string {
	var headers [][2]string
	for name, values := range response.Header {
		for _, value := range values {
			headers = append(headers, [2]string{name, value})
		}
	}
	return headers
}

// cleanError makes transport failures read like transport failures (short, no Go internals).
func cleanError(err error) string {
	if errors.Is(err, context.Canceled) {
		return "canceled"
	}
	message := err.Error()
	// Olaz tells timeouts by this word; Go's "context deadline exceeded" lacks it.
	var timeout net.Error
	if errors.As(err, &timeout) && timeout.Timeout() {
		message = "timeout: " + message
	}
	if len(message) > 300 {
		message = message[:300]
	}
	return message
}

// activityReader tells the watchdog about every byte read.
type activityReader struct {
	io.Reader
	watchdog *stallWatchdog
}

func (r activityReader) Read(buffer []byte) (int, error) {
	n, err := r.Reader.Read(buffer)
	if n > 0 {
		r.watchdog.activity()
	}
	return n, err
}

// stallWatchdog cancels the request when nothing arrives within the idle window (a shorter
// window applies until the first byte, when FirstByteMs is set).
type stallWatchdog struct {
	cancel    context.CancelFunc
	stopCh    chan struct{}
	mu        sync.Mutex
	last      time.Time
	firstSeen bool
	expired   bool
	idle      time.Duration
	firstByte time.Duration
}

func newStallWatchdog(cancel context.CancelFunc, idle, firstByte time.Duration) *stallWatchdog {
	w := &stallWatchdog{
		cancel: cancel, stopCh: make(chan struct{}),
		idle: idle, firstByte: firstByte, last: time.Now(),
	}
	go w.loop()
	return w
}

func (w *stallWatchdog) loop() {
	ticker := time.NewTicker(250 * time.Millisecond)
	defer ticker.Stop()
	for {
		select {
		case <-w.stopCh:
			return
		case <-ticker.C:
			w.mu.Lock()
			window := w.idle
			if !w.firstSeen && w.firstByte > 0 {
				window = w.firstByte
			}
			expired := time.Since(w.last) > window
			w.expired = expired
			w.mu.Unlock()
			if expired {
				w.cancel()
				return
			}
		}
	}
}

func (w *stallWatchdog) activity() {
	w.mu.Lock()
	w.last = time.Now()
	w.firstSeen = true
	w.mu.Unlock()
}

func (w *stallWatchdog) fired() bool {
	w.mu.Lock()
	defer w.mu.Unlock()
	return w.expired
}

func (w *stallWatchdog) stop() {
	select {
	case <-w.stopCh:
	default:
		close(w.stopCh)
	}
}
