package latency_test

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
	"time"

	"github.com/Makhkets/commy/core/latency"
	box "github.com/sagernet/sing-box"
	"github.com/sagernet/sing-box/include"
	"github.com/sagernet/sing-box/option"
	sjson "github.com/sagernet/sing/common/json"
)

// Keep the non-working member selected. A successful request must therefore
// have used the named server, never the active selector or a cached delay.
func newLiveBox(t *testing.T) *box.Box {
	t.Helper()
	document := fmt.Sprintf(`{
		"log": {"disabled": true},
		"outbounds": [
			{"type": "selector", "tag": "proxy", "outbounds": ["node-down", "node-live", "node-direct", "node-group"]},
			{"type": "socks", "tag": "node-down", "server": "127.0.0.1", "server_port": %d},
			{"type": "shadowsocks", "tag": "node-live", "server": "127.0.0.1", "server_port": %[2]d,
			 "method": "aes-128-gcm", "password": "commy"},
			{"type": "shadowsocks", "tag": "node-other", "server": "127.0.0.1", "server_port": %[2]d,
			 "method": "aes-128-gcm", "password": "commy"},
			{"type": "direct", "tag": "node-direct"},
			{"type": "selector", "tag": "node-group", "outbounds": ["node-live"]}
		]
	}`, closedPort(t), startShadowsocksServer(t))
	ctx, cancel := context.WithCancel(include.Context(t.Context()))
	t.Cleanup(cancel)
	options, err := sjson.UnmarshalExtendedContext[option.Options](ctx, []byte(document))
	if err != nil {
		t.Fatal(err)
	}
	instance, err := box.New(box.Options{Context: ctx, Options: options})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = instance.Close() })
	if err := instance.Start(); err != nil {
		t.Fatal(err)
	}
	return instance
}

func TestMeasureLiveHonorsMemberURLAndRedirectBoundary(t *testing.T) {
	instance := newLiveBox(t)
	var calls atomic.Int32
	page := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		calls.Add(1)
		if r.Method != http.MethodGet || r.URL.Path != "/chosen" {
			t.Errorf("unexpected probe %s %s", r.Method, r.URL.Path)
		}
		http.Redirect(w, r, "/wrong", http.StatusFound)
	}))
	t.Cleanup(page.Close)
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	if delay := latency.MeasureLive(ctx, instance, "proxy", "node-live", page.URL+"/chosen"); delay == 0 {
		t.Fatal("no answer through the named outbound")
	}
	if delay := latency.MeasureLive(ctx, instance, "proxy", "node-down", page.URL+"/chosen"); delay != 0 {
		t.Fatalf("reported %d ms on the unreachable server", delay)
	}
	if got := calls.Load(); got != 1 {
		t.Fatalf("wanted one request, got %d", got)
	}
}

func TestMeasureLiveRefusesUnsafeRequestsWithoutDialing(t *testing.T) {
	instance := newLiveBox(t)
	page := newProbePage(t)
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	for _, tag := range []string{"node-direct", "node-other", "node-group", "node-missing", "proxy", ""} {
		if latency.MeasureLive(ctx, instance, "proxy", tag, page.URL) != 0 {
			t.Errorf("accepted outbound %q", tag)
		}
	}
	for _, link := range []string{"", "://", "ftp://example.invalid", "http://example.invalid:0", "http://example.invalid:65536", page.URL + "?token=private", page.URL + "#private", "http://a:b@127.0.0.1/"} {
		if latency.MeasureLive(ctx, instance, "proxy", "node-live", link) != 0 {
			t.Errorf("accepted invalid probe %q", link)
		}
	}
	if latency.MeasureLive(ctx, instance, "node-direct", "node-live", page.URL) != 0 ||
		latency.MeasureLive(ctx, instance, "missing", "node-live", page.URL) != 0 ||
		latency.MeasureLive(ctx, nil, "proxy", "node-live", page.URL) != 0 {
		t.Error("accepted a missing group or service")
	}
	cancel()
	if latency.MeasureLive(ctx, instance, "proxy", "node-live", page.URL) != 0 {
		t.Error("accepted a cancelled request")
	}
	if got := page.methods(); len(got) > 0 {
		t.Fatalf("unexpected requests: %v", got)
	}
}
