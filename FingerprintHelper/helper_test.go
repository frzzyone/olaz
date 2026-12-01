package main

import (
	"bufio"
	"bytes"
	"crypto/sha1"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"
)

// Everything runs against local servers: raw TCP, so a peer can stall at any byte.

type frame struct {
	command, id, rest string
	payload           []byte
}

type client struct {
	t      *testing.T
	conn   net.Conn
	frames chan frame
}

// newClient is Olaz's end of a connection to an in-process helper.
func newClient(t *testing.T) *client {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	conn, err := net.Dial("tcp", listener.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	served, err := listener.Accept()
	if err != nil {
		t.Fatal(err)
	}
	go handleConn(served)
	t.Cleanup(func() { conn.Close() })
	c := &client{t: t, conn: conn, frames: make(chan frame, 1024)}
	go func() {
		defer close(c.frames)
		reader := bufio.NewReader(conn)
		for {
			line, err := reader.ReadString('\n')
			if err != nil {
				return
			}
			command, id, rest := splitCommand(strings.TrimRight(line, "\n"))
			length := 0
			switch command {
			case "CHUNK":
				length, _ = strconv.Atoi(rest)
			case "WSMSG":
				length, _ = strconv.Atoi(strings.Fields(rest)[1])
			}
			payload := make([]byte, length)
			if _, err := io.ReadFull(reader, payload); err != nil {
				return
			}
			c.frames <- frame{command, id, rest, payload}
		}
	}()
	return c
}

func (c *client) send(line string) {
	c.t.Helper()
	if _, err := io.WriteString(c.conn, line); err != nil {
		c.t.Fatal(err)
	}
}

func (c *client) request(id string, spec httpRequestSpec) {
	c.t.Helper()
	if spec.Method == "" {
		spec.Method = "GET"
	}
	encoded, _ := json.Marshal(spec)
	c.send("REQ " + id + " " + string(encoded) + "\n")
}

// expect returns the first frame for id with one of the commands, or fails after the deadline.
func (c *client) expect(within time.Duration, id string, commands ...string) frame {
	c.t.Helper()
	deadline := time.After(within)
	for {
		select {
		case f, ok := <-c.frames:
			if !ok {
				c.t.Fatalf("connection ended while waiting for %v %s", commands, id)
			}
			for _, command := range commands {
				if f.id == id && f.command == command {
					return f
				}
			}
		case <-deadline:
			c.t.Fatalf("no %v for %s within %v", commands, id, within)
		}
	}
}

// serve answers every accepted connection with handle and returns the port.
func serve(t *testing.T, handle func(conn net.Conn, request string)) string {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	go func() {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			go func() {
				defer conn.Close()
				reader := bufio.NewReader(conn)
				var request strings.Builder
				for {
					line, err := reader.ReadString('\n')
					if err != nil {
						return
					}
					request.WriteString(line)
					if line == "\r\n" {
						break
					}
				}
				handle(conn, request.String())
			}()
		}
	}()
	return listener.Addr().String()
}

func upgrade(conn net.Conn, request string) {
	key := ""
	for _, line := range strings.Split(request, "\r\n") {
		if strings.HasPrefix(line, "Sec-WebSocket-Key: ") {
			key = strings.TrimPrefix(line, "Sec-WebSocket-Key: ")
		}
	}
	sum := sha1.Sum([]byte(key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"))
	fmt.Fprintf(conn, "HTTP/1.1 101 X\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: %s\r\n\r\n",
		base64.StdEncoding.EncodeToString(sum[:]))
}

func openSocket(c *client, id, address string) {
	c.t.Helper()
	c.send("WSOPEN " + id + ` {"url":"ws://` + address + `/","headers":[],"protocols":[]}` + "\n")
	c.expect(5*time.Second, id, "WSOPENED")
}

// waitClosed waits until the peer of conn has gone.
func waitClosed(conn net.Conn) { _, _ = io.Copy(io.Discard, conn) }

const okResponse = "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: 2\r\n\r\nhi"

// ---- Transfers ----

func TestStalledStreamIsAnError(t *testing.T) {
	address := serve(t, func(conn net.Conn, _ string) {
		io.WriteString(conn, "HTTP/1.1 200 OK\r\nContent-Length: 1000\r\n\r\nabc")
		waitClosed(conn)
	})
	c := newClient(t)
	c.request("a", httpRequestSpec{URL: "http://" + address + "/", Stream: true, IdleMs: 500})
	if f := c.expect(5*time.Second, "a", "END", "ERR"); f.command != "ERR" || !strings.Contains(f.rest, "timeout") {
		t.Fatalf("stalled stream ended with %s %s", f.command, f.rest)
	}
}

func TestCancelledStreamIsAnError(t *testing.T) {
	closed := make(chan struct{})
	address := serve(t, func(conn net.Conn, _ string) {
		io.WriteString(conn, "HTTP/1.1 200 OK\r\nContent-Length: 1000\r\n\r\nabc")
		waitClosed(conn)
		close(closed)
	})
	c := newClient(t)
	c.request("a", httpRequestSpec{URL: "http://" + address + "/", Stream: true})
	c.expect(5*time.Second, "a", "CHUNK")
	c.send("CANCEL a\n")
	if f := c.expect(5*time.Second, "a", "END", "ERR"); f.command != "ERR" {
		t.Fatalf("cancelled stream ended with %s", f.command)
	}
	<-closed
}

func TestCancelRightAfterRequestIsNotLost(t *testing.T) {
	address := serve(t, func(conn net.Conn, _ string) { waitClosed(conn) })
	c := newClient(t)
	for i := range 50 {
		id := fmt.Sprintf("r%d", i)
		c.request(id, httpRequestSpec{URL: "http://" + address + "/"})
		c.send("CANCEL " + id + "\n")
		c.expect(5*time.Second, id, "ERR")
	}
}

func TestFirstByteTimeout(t *testing.T) {
	for name, head := range map[string]string{"no headers": "", "no body": "HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\n"} {
		t.Run(name, func(t *testing.T) {
			address := serve(t, func(conn net.Conn, _ string) { io.WriteString(conn, head); waitClosed(conn) })
			c := newClient(t)
			c.request("a", httpRequestSpec{URL: "http://" + address + "/", Stream: true, IdleMs: 30000, FirstByteMs: 500})
			if f := c.expect(5*time.Second, "a", "END", "ERR"); f.command != "ERR" || !strings.Contains(f.rest, "timeout") {
				t.Fatalf("%s %s", f.command, f.rest)
			}
		})
	}
}

func TestSteadyStreamHasNoTotalDeadline(t *testing.T) {
	old := defaultRequestTimeout
	defaultRequestTimeout = time.Second
	clientsOnce = sync.Once{} // a client-wide timeout would come from it
	defer func() { defaultRequestTimeout, clientsOnce = old, sync.Once{} }()
	address := serve(t, func(conn net.Conn, _ string) {
		io.WriteString(conn, "HTTP/1.1 200 OK\r\nContent-Length: 20\r\n\r\n")
		for range 20 {
			io.WriteString(conn, "x")
			time.Sleep(100 * time.Millisecond)
		}
	})
	c := newClient(t)
	c.request("a", httpRequestSpec{URL: "http://" + address + "/", Stream: true, IdleMs: 900})
	if f := c.expect(5*time.Second, "a", "END", "ERR"); f.command != "END" {
		t.Fatalf("steady stream was cut: %s", f.rest)
	}
}

func TestRequestTimeoutSaysTimeout(t *testing.T) {
	for name, head := range map[string]string{"no headers": "", "no body": "HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\n"} {
		t.Run(name, func(t *testing.T) {
			address := serve(t, func(conn net.Conn, _ string) { io.WriteString(conn, head); waitClosed(conn) })
			c := newClient(t)
			c.request("a", httpRequestSpec{URL: "http://" + address + "/", TimeoutMs: 300})
			if f := c.expect(5*time.Second, "a", "RES", "ERR"); f.command != "ERR" || !strings.Contains(f.rest, "timeout") {
				t.Fatalf("%s %s", f.command, f.rest)
			}
		})
	}
}

// A request without a total timeout lasts as long as data keeps arriving, and no longer.
func TestRequestWithoutTimeoutIsBoundedByIdleTime(t *testing.T) {
	old := defaultRequestTimeout
	defaultRequestTimeout = time.Second
	defer func() { defaultRequestTimeout = old }()
	serveSteadily := func(stall bool) string {
		return serve(t, func(conn net.Conn, _ string) {
			io.WriteString(conn, "HTTP/1.1 200 OK\r\nContent-Length: 20\r\n\r\n")
			for i := range 20 {
				if stall && i == 3 {
					waitClosed(conn)
					return
				}
				io.WriteString(conn, "x")
				time.Sleep(150 * time.Millisecond)
			}
		})
	}
	c := newClient(t)
	c.request("a", httpRequestSpec{URL: "http://" + serveSteadily(false) + "/", IdleMs: 900, FirstByteMs: 2000})
	if f := c.expect(8*time.Second, "a", "RES", "ERR"); f.command != "RES" {
		t.Fatalf("a flowing response was cut: %s", f.rest)
	}
	c.request("b", httpRequestSpec{URL: "http://" + serveSteadily(true) + "/", IdleMs: 700, FirstByteMs: 2000})
	if f := c.expect(5*time.Second, "b", "RES", "ERR"); f.command != "ERR" || !strings.Contains(f.rest, "timeout") {
		t.Fatalf("a stalled response: %s %s", f.command, f.rest)
	}
	silent := serve(t, func(conn net.Conn, _ string) { waitClosed(conn) })
	c.request("c", httpRequestSpec{URL: "http://" + silent + "/", IdleMs: 30000, FirstByteMs: 500})
	if f := c.expect(5*time.Second, "c", "RES", "ERR"); f.command != "ERR" || !strings.Contains(f.rest, "timeout") {
		t.Fatalf("no answer at all: %s %s", f.command, f.rest)
	}
}

// serveSilence accepts connections and never sends a byte.
func serveSilence(t *testing.T) string {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	go func() {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			t.Cleanup(func() { conn.Close() })
		}
	}()
	return listener.Addr().String()
}

func withHandshakeTimeout(d time.Duration) func() {
	old := handshakeTimeout.Swap(int64(d))
	return func() { handshakeTimeout.Store(old) }
}

func TestStalledHandshakeIsBounded(t *testing.T) {
	defer withHandshakeTimeout(500 * time.Millisecond)()
	c := newClient(t)
	// A large upload is given long to start; the handshake is not.
	c.request("a", httpRequestSpec{Method: "POST", URL: "https://" + serveSilence(t) + "/", FirstByteMs: 600_000, IdleMs: 60_000})
	if f := c.expect(4*time.Second, "a", "RES", "ERR"); f.command != "ERR" || !strings.Contains(f.rest, "timeout") {
		t.Fatalf("%s %s", f.command, f.rest)
	}
}

// The library dials one host at a time and its waiters ignore their deadlines: ours are kept all the same.
func TestDeadlineHoldsBehindAnotherHandshake(t *testing.T) {
	defer withHandshakeTimeout(5 * time.Second)()
	c := newClient(t)
	c.request("a", httpRequestSpec{URL: "https://" + serveSilence(t) + "/", TimeoutMs: 20_000})
	time.Sleep(200 * time.Millisecond)
	start := time.Now()
	c.request("b", httpRequestSpec{URL: "https://" + serveSilence(t) + "/", TimeoutMs: 400})
	if f := c.expect(3*time.Second, "b", "RES", "ERR"); f.command != "ERR" || !strings.Contains(f.rest, "timeout") {
		t.Fatalf("%s %s", f.command, f.rest)
	}
	c.request("s", httpRequestSpec{URL: "https://" + serveSilence(t) + "/", Stream: true, FirstByteMs: 400, IdleMs: 400})
	if f := c.expect(3*time.Second, "s", "END", "ERR"); f.command != "ERR" || !strings.Contains(f.rest, "timeout") {
		t.Fatalf("%s %s", f.command, f.rest)
	}
	if waited := time.Since(start); waited > 3*time.Second {
		t.Fatalf("waited %v", waited)
	}
}

// Only the handshake is bounded: a plain or an established connection may be silent for longer.
func TestHandshakeTimeoutEndsWithTheHandshake(t *testing.T) {
	defer withHandshakeTimeout(300 * time.Millisecond)()
	address := serve(t, func(conn net.Conn, _ string) {
		time.Sleep(900 * time.Millisecond)
		io.WriteString(conn, "HTTP/1.1 200 OK\r\nContent-Length: 1\r\n\r\nx")
	})
	c := newClient(t)
	c.request("a", httpRequestSpec{URL: "http://" + address + "/", TimeoutMs: 5000})
	if f := c.expect(4*time.Second, "a", "RES", "ERR"); f.command != "RES" {
		t.Fatalf("a slow plain answer was cut: %s", f.rest)
	}
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	accepted := make(chan net.Conn, 1)
	go func() { conn, _ := listener.Accept(); accepted <- conn }()
	conn, err := dialBounded(t.Context(), "tcp", listener.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	server := <-accepted
	defer server.Close()
	conn.Write([]byte{0x16, 3, 1}) // ClientHello
	conn.Write([]byte{0x14, 3, 3}) // our second flight: the server's has been read
	go func() { time.Sleep(800 * time.Millisecond); server.Write([]byte("x")) }()
	if _, err := conn.Read(make([]byte, 1)); err != nil {
		t.Fatalf("an established connection was cut: %v", err)
	}
}

// Without a first-byte limit the wait for the headers has its own, and the headers restart the idle window.
func TestSlowStreamStart(t *testing.T) {
	for name, delays := range map[string][2]time.Duration{"slow headers": {1100, 100}, "slow body": {400, 500}} {
		t.Run(name, func(t *testing.T) {
			address := serve(t, func(conn net.Conn, _ string) {
				time.Sleep(delays[0] * time.Millisecond)
				io.WriteString(conn, "HTTP/1.1 200 OK\r\nContent-Length: 1\r\n\r\n")
				time.Sleep(delays[1] * time.Millisecond)
				io.WriteString(conn, "x")
			})
			c := newClient(t)
			c.request("a", httpRequestSpec{URL: "http://" + address + "/", Stream: true, IdleMs: 700})
			if f := c.expect(6*time.Second, "a", "END", "ERR"); f.command != "END" {
				t.Fatalf("cut: %s", f.rest)
			}
		})
	}
	// Headers and then nothing: the idle window applies, not the longer one for the start.
	c0 := newClient(t)
	c0.request("h", httpRequestSpec{URL: "http://" + serve(t, func(conn net.Conn, _ string) {
		io.WriteString(conn, "HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\n")
		waitClosed(conn)
	}) + "/", Stream: true, IdleMs: 500})
	if f := c0.expect(3*time.Second, "h", "END", "ERR"); f.command != "ERR" || !strings.Contains(f.rest, "timeout") {
		t.Fatalf("%s %s", f.command, f.rest)
	}
	old := streamStartTimeout.Swap(int64(500 * time.Millisecond))
	defer streamStartTimeout.Store(old)
	c := newClient(t)
	c.request("b", httpRequestSpec{URL: "http://" + serve(t, func(conn net.Conn, _ string) { waitClosed(conn) }) + "/", Stream: true, IdleMs: 30000})
	if f := c.expect(4*time.Second, "b", "END", "ERR"); f.command != "ERR" || !strings.Contains(f.rest, "timeout") {
		t.Fatalf("%s %s", f.command, f.rest)
	}
}

// ---- WebSockets ----

func TestStalledPeerBlocksNothingElse(t *testing.T) {
	stalled := serve(t, func(conn net.Conn, request string) {
		conn.(*net.TCPConn).SetReadBuffer(4096)
		upgrade(conn, request)
		time.Sleep(30 * time.Second) // never reads
	})
	address := serve(t, func(conn net.Conn, _ string) { io.WriteString(conn, okResponse) })
	c := newClient(t)
	openSocket(c, "w1", stalled)
	payload := bytes.Repeat([]byte("x"), 1<<20)
	c.conn.SetWriteDeadline(time.Now().Add(5 * time.Second))
	for range 12 {
		c.send(fmt.Sprintf("WSSEND w1 binary %d\n", len(payload)) + string(payload))
	}
	c.request("after", httpRequestSpec{URL: "http://" + address + "/"})
	c.expect(3*time.Second, "after", "RES")
}

// A peer that never drains is given up on, rather than buffered for without limit.
func TestSendQueueIsBounded(t *testing.T) {
	stalled := serve(t, func(conn net.Conn, request string) {
		conn.(*net.TCPConn).SetReadBuffer(4096)
		upgrade(conn, request)
		time.Sleep(30 * time.Second)
	})
	c := newClient(t)
	openSocket(c, "w1", stalled)
	payload := bytes.Repeat([]byte("x"), 1<<20)
	c.conn.SetWriteDeadline(time.Now().Add(10 * time.Second))
	for range 2*(maxQueuedBytes>>20) + 4 {
		c.send(fmt.Sprintf("WSSEND w1 binary %d\n", len(payload)) + string(payload))
	}
	if f := c.expect(3*time.Second, "w1", "WSCLOSED"); !strings.HasPrefix(f.rest, "1006 ") {
		t.Fatalf("closed with %s", f.rest)
	}
}

func TestMessagesKeepTheirOrder(t *testing.T) {
	received := make(chan []byte, 1)
	address := serve(t, func(conn net.Conn, request string) {
		upgrade(conn, request)
		var order []byte
		for {
			header := make([]byte, 6)
			if _, err := io.ReadFull(conn, header); err != nil || header[0] == 0x88 {
				break
			}
			body := make([]byte, header[1]&0x7f)
			io.ReadFull(conn, body)
			order = append(order, body[0]^header[2])
		}
		received <- order
	})
	c := newClient(t)
	openSocket(c, "w1", address)
	var want []byte
	for i := range 200 {
		want = append(want, byte(i))
		c.send("WSSEND w1 binary 1\n" + string([]byte{byte(i)}))
	}
	c.send("WSCLOSE w1 1000\n")
	if got := <-received; !bytes.Equal(got, want) {
		t.Fatalf("got %v", got)
	}
}

func TestCloseDuringOpenAbandonsIt(t *testing.T) {
	requested, closed := make(chan struct{}), make(chan struct{})
	address := serve(t, func(conn net.Conn, request string) {
		close(requested)
		time.Sleep(500 * time.Millisecond)
		upgrade(conn, request)
		waitClosed(conn)
		close(closed)
	})
	c := newClient(t)
	c.send(`WSOPEN w1 {"url":"ws://` + address + `/","headers":[],"protocols":[]}` + "\n")
	<-requested
	c.send("WSCLOSE w1 1000\n")
	if f := c.expect(5*time.Second, "w1", "WSOPENED", "WSERR"); f.command != "WSERR" {
		t.Fatal("a closed socket opened")
	}
	select {
	case <-closed:
	case <-time.After(5 * time.Second):
		t.Fatal("upstream socket leaked")
	}
}

func TestConnectionEndClosesEverything(t *testing.T) {
	closed := make(chan string, 2)
	socket := serve(t, func(conn net.Conn, request string) { upgrade(conn, request); waitClosed(conn); closed <- "ws" })
	stream := serve(t, func(conn net.Conn, _ string) {
		io.WriteString(conn, "HTTP/1.1 200 OK\r\nContent-Length: 1000\r\n\r\nabc")
		waitClosed(conn)
		closed <- "stream"
	})
	c := newClient(t)
	openSocket(c, "w1", socket)
	c.request("a", httpRequestSpec{URL: "http://" + stream + "/", Stream: true})
	c.expect(5*time.Second, "a", "CHUNK")
	c.conn.Close()
	for range 2 {
		select {
		case <-closed:
		case <-time.After(5 * time.Second):
			t.Fatal("something outlived the connection")
		}
	}
}

// The hello of a wss socket is part of the fingerprint: reliability work must not change it.
func TestWebSocketHelloIsUnchanged(t *testing.T) {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	c := newClient(t)
	c.send(`WSOPEN w1 {"url":"wss://` + listener.Addr().String() + `/","headers":[],"protocols":[]}` + "\n")
	conn, err := listener.Accept()
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	record := make([]byte, 517)
	if _, err := io.ReadFull(conn, record); err != nil {
		t.Fatal(err)
	}
	rest := record[5+4+2+32:]
	rest = rest[1+int(rest[0]):]
	rest = rest[2+int(binary.BigEndian.Uint16(rest)):]
	rest = rest[1+int(rest[0])+2:]
	var types []uint16
	for len(rest) >= 4 {
		kind, length := binary.BigEndian.Uint16(rest), int(binary.BigEndian.Uint16(rest[2:]))
		if kind&0x0f0f == 0x0a0a {
			kind = 0 // GREASE
		}
		if kind == 16 && string(rest[4:4+length]) != "\x00\x09\x08http/1.1" {
			t.Errorf("ALPN %q", rest[4:4+length])
		}
		types = append(types, kind)
		rest = rest[4+length:]
	}
	// An IP address sends no server_name.
	if got, want := fmt.Sprint(types), "[0 23 65281 10 11 35 16 5 13 18 51 45 43 27 17513 0 21]"; got != want {
		t.Errorf("extensions %s, want %s", got, want)
	}
}

// ---- Lifetime ----

func buildHelper(t *testing.T, directory string) string {
	helper := filepath.Join(directory, "helper")
	if output, err := exec.Command("go", "build", "-o", helper, ".").CombinedOutput(); err != nil {
		t.Fatalf("%v %s", err, output)
	}
	return helper
}

func TestHelperExitsWithItsParent(t *testing.T) {
	directory, err := os.MkdirTemp("", "fp") // t.TempDir() is too long for a socket path
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(directory)
	helper := buildHelper(t, directory)
	for name, connect := range map[string]bool{"before connecting": false, "while connected": true} {
		t.Run(name, func(t *testing.T) {
			socket := filepath.Join(directory, "s"+strconv.FormatBool(connect))
			parent := exec.Command("/bin/sh", "-c", `"$0" -socket "$1" 2>/dev/null >&2 & echo $!; wait`, helper, socket)
			output, _ := parent.StdoutPipe()
			if err := parent.Start(); err != nil {
				t.Fatal(err)
			}
			line, _ := bufio.NewReader(output).ReadString('\n')
			pid, err := strconv.Atoi(strings.TrimSpace(line))
			if err != nil {
				t.Fatal(err)
			}
			defer syscall.Kill(pid, syscall.SIGKILL)
			for range 100 {
				if _, err = os.Stat(socket); err == nil {
					break
				}
				time.Sleep(50 * time.Millisecond)
			}
			if err != nil {
				t.Fatal(err)
			}
			if connect { // and keep it open, so only the parent's death can end it
				conn, err := net.Dial("unix", socket)
				if err != nil {
					t.Fatal(err)
				}
				defer conn.Close()
			}
			parent.Process.Kill()
			parent.Wait()
			for range 100 {
				if syscall.Kill(pid, 0) != nil {
					return
				}
				time.Sleep(100 * time.Millisecond)
			}
			t.Fatal("the helper outlived its parent by ten seconds")
		})
	}
}

func TestHelperExitsWhenOlazDisconnects(t *testing.T) {
	directory, err := os.MkdirTemp("", "fp")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(directory)
	helper, socket := buildHelper(t, directory), filepath.Join(directory, "s")
	process := exec.Command(helper, "-socket", socket)
	if err := process.Start(); err != nil {
		t.Fatal(err)
	}
	done := make(chan error, 1)
	go func() { done <- process.Wait() }()
	defer process.Process.Kill()
	for range 100 {
		if conn, err := net.Dial("unix", socket); err == nil {
			conn.Close()
			break
		}
		time.Sleep(50 * time.Millisecond)
	}
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		t.Fatal("the helper stayed without its only client")
	}
}
