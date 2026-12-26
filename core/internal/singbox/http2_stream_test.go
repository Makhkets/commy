//go:build commy_overlay

package singbox_test

import (
	"context"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/tls"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing-box/transport/v2raygrpclite"
	"github.com/sagernet/sing-box/transport/v2rayhttp"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
)

// The DNS connection pool cancels the dial context the moment DialContext
// returns. Both lightweight gRPC and HTTP/2 used it for the entire request,
// so the first proxied DNS write failed even though ordinary TCP worked.
func TestHTTP2StreamSurvivesDialContext(t *testing.T) {
	for _, kind := range []string{"grpc", "http"} {
		t.Run(kind, func(t *testing.T) {
			closed := make(chan struct{}, 1)
			client := http2Client(t, kind, func(w http.ResponseWriter, r *http.Request) {
				defer close(closed)
				if r.ProtoMajor != 2 {
					t.Errorf("unexpected protocol: %s", r.Proto)
					return
				}
				buf := make([]byte, 1024)
				for {
					n, err := r.Body.Read(buf)
					if n > 0 {
						if _, writeErr := w.Write(buf[:n]); writeErr != nil {
							return
						}
						w.(http.Flusher).Flush()
					}
					if err != nil {
						return
					}
				}
			})
			ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
			conn, err := client.DialContext(ctx)
			cancel()
			if err != nil {
				t.Fatal(err)
			}
			defer conn.Close()
			// A cancelled RoundTrip may never start reading its request pipe.
			fuse := time.AfterFunc(5*time.Second, func() { _ = conn.Close() })
			defer fuse.Stop()
			for _, msg := range []string{"first request", "second request"} {
				if _, err := io.WriteString(conn, msg); err != nil {
					t.Fatal(err)
				}
				response := make([]byte, len(msg))
				if _, err := io.ReadFull(conn, response); err != nil {
					t.Fatal(err)
				}
				if string(response) != msg {
					t.Fatalf("invalid echo: %q", response)
				}
			}
			if err := conn.Close(); err != nil {
				t.Fatal(err)
			}
			select {
			case <-closed:
			case <-time.After(5 * time.Second):
				t.Fatal("server did not see stream close")
			}
		})
	}
}

func TestHTTP2StreamRefusesCancelledDial(t *testing.T) {
	for _, kind := range []string{"grpc", "http"} {
		t.Run(kind, func(t *testing.T) {
			client := http2Client(t, kind, func(w http.ResponseWriter, r *http.Request) { t.Error("cancelled dial reached the server") })
			ctx, cancel := context.WithCancel(t.Context())
			cancel()
			conn, err := client.DialContext(ctx)
			if conn != nil {
				_ = conn.Close()
			}
			if !errors.Is(err, context.Canceled) {
				t.Fatalf("cancelled dial returned %v", err)
			}
		})
	}
}

func http2Client(t *testing.T, kind string, handler http.HandlerFunc) adapter.V2RayClientTransport {
	t.Helper()
	server := httptest.NewUnstartedServer(handler)
	server.EnableHTTP2 = true
	server.StartTLS()
	t.Cleanup(server.Close)
	address := M.SocksaddrFromNet(server.Listener.Addr())
	cert := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: server.Certificate().Raw})
	cfg, err := tls.NewSTDClient(t.Context(), nil, "127.0.0.1", option.OutboundTLSOptions{
		Enabled:     true,
		ServerName:  "127.0.0.1",
		Certificate: []string{string(cert)},
	})
	if err != nil {
		t.Fatal(err)
	}
	var client adapter.V2RayClientTransport
	switch kind {
	case "grpc":
		client = v2raygrpclite.NewClient(t.Context(), N.SystemDialer, address, option.V2RayGRPCOptions{ServiceName: "test"}, cfg)
	case "http":
		client, err = v2rayhttp.NewClient(t.Context(), N.SystemDialer, address, option.V2RayHTTPOptions{Host: []string{"test.example"}}, cfg)
	default:
		err = fmt.Errorf("unknown transport %q", kind)
	}
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = client.Close() })
	return client
}
