package xhttp

import (
	"context"
	"io"
	"net/http"
	"net/http/httptrace"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"

	"github.com/Makhkets/commy/core/xhttp/config"
)

const testPostBytes = 2048

// delayedFirstPost withholds exactly the first response. Later uploads can
// complete, which exercises the difference between limiting concurrency and
// bounding how far ahead of one missing packet the sender can get.
type delayedFirstPost struct {
	release chan struct{}
	started atomic.Int32
	active  atomic.Int32
	failAt  int32
}

func (p *delayedFirstPost) RoundTrip(req *http.Request) (*http.Response, error) {
	if req.Method != http.MethodGet {
		_, _ = io.Copy(io.Discard, req.Body)
		_ = req.Body.Close()
		n := p.started.Add(1)
		p.active.Add(1)
		defer p.active.Add(-1)
		httptrace.ContextClientTrace(req.Context()).WroteRequest(httptrace.WroteRequestInfo{})
		if n == p.failAt {
			return &http.Response{StatusCode: http.StatusBadGateway, Status: "502 Bad Gateway", Body: http.NoBody}, nil
		}
		if n == 1 {
			select {
			case <-req.Context().Done():
				return nil, req.Context().Err()
			case <-p.release:
			}
		}
	}
	return &http.Response{StatusCode: http.StatusOK, Body: http.NoBody}, nil
}

func openPacketTest(t *testing.T, interval int32) (*splitConn, *muxClient, *delayedFirstPost, *Client) {
	t.Helper()
	opts, err := (config.Options{
		Mode:                 config.ModePacketUp,
		Path:                 "/packet",
		ScMinPostsIntervalMs: &config.Range{From: interval, To: interval},
		ScMaxEachPostBytes:   &config.Range{From: testPostBytes, To: testPostBytes},
	}).Resolve()
	if err != nil {
		t.Fatal(err)
	}
	peer := &delayedFirstPost{release: make(chan struct{})}
	r := &route{options: opts, requestURL: "https://stand.test/packet/", httpVersion: "2"}
	r.mux = newMuxManager(&r.options, func() *httpClient {
		return &httpClient{options: &r.options, streams: &http.Client{Transport: peer}}
	})
	c := &Client{mode: config.ModePacketUp, upload: r, download: r}
	c.reset, c.cancelReset = context.WithCancel(context.Background())
	t.Cleanup(func() { _ = c.Close() })
	conn, err := c.DialContext(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = conn.Close() })
	return conn.(*splitConn), r.mux.clients[0], peer, c
}

func TestClosingPacketSessionDrainsThenCancelsStalledPosts(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		conn, mux, peer, _ := openPacketTest(t, 1)
		defer close(peer.release)
		if _, err := conn.Write([]byte("last bytes")); err != nil {
			t.Fatal(err)
		}
		synctest.Wait()
		_ = conn.Close()
		time.Sleep(drainTimeout - time.Millisecond)
		synctest.Wait()
		if peer.active.Load() != 1 {
			t.Fatal("gave up on an accepted write before the drain timeout")
		}
		time.Sleep(2 * time.Millisecond)
		synctest.Wait()
		if peer.active.Load() != 0 || mux.uploads.Load() != 0 || mux.running.Load() != 0 {
			t.Fatalf("close retained %d requests, %d uploads, %d sessions", peer.active.Load(), mux.uploads.Load(), mux.running.Load())
		}
		if mux.http.isClosed() {
			t.Fatal("cancelling one upload retired the shared HTTP client")
		}
	})
}

func TestStalledPostBoundsSequenceWindow(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		conn, _, peer, _ := openPacketTest(t, 1)
		const total = 2 * maxBufferedPosts
		wrote := make(chan error, 1)
		go func() {
			_, err := conn.Write(make([]byte, total*testPostBytes))
			wrote <- err
		}()
		time.Sleep(time.Second)
		synctest.Wait()
		started := peer.started.Load()
		close(peer.release)
		if err := <-wrote; err != nil {
			t.Fatal(err)
		}
		_ = conn.Close()
		time.Sleep(time.Second)
		synctest.Wait()
		if started < 2 || started > maxBufferedPosts {
			t.Fatalf("sent %d packets with the first response still missing", started)
		}
		if peer.started.Load() != total {
			t.Fatalf("after the reply only %d of %d uploads arrived", peer.started.Load(), total)
		}
	})
}

func TestClosingDuringPacketSpacingStopsTheUploadLoop(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		conn, mux, peer, _ := openPacketTest(t, 60000)
		close(peer.release)
		if _, err := conn.Write(make([]byte, testPostBytes*2)); err != nil {
			t.Fatal(err)
		}
		synctest.Wait()
		_ = conn.Close()
		time.Sleep(drainTimeout + time.Millisecond)
		synctest.Wait()
		if mux.uploads.Load() != 0 {
			t.Error("upload loop outlived the drain timeout")
		}
		time.Sleep(time.Minute)
		synctest.Wait()
		if peer.started.Load() != 1 {
			t.Error("a queued POST was sent after the session ended")
		}
	})
}

func TestResetRejectsOutstandingPacketWritesAndAllowsNewSession(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		conn, mux, peer, client := openPacketTest(t, 1)
		defer close(peer.release)
		previous := client.reset
		wrote := make(chan error, 1)
		go func() {
			_, err := conn.Write(make([]byte, testPostBytes*2*maxBufferedPosts))
			wrote <- err
		}()
		time.Sleep(time.Second)
		synctest.Wait()
		if peer.active.Load() != 1 {
			t.Fatal("the initial POST is not pending")
		}
		_ = client.Close()
		synctest.Wait()
		if err := <-wrote; err == nil {
			t.Fatal("an old session continued writing across the reset")
		}
		if peer.active.Load() != 0 || mux.uploads.Load() != 0 {
			t.Fatal("the old network still holds pending uploads")
		}
		if got := client.acquireUpload(previous); got != nil {
			got.doneUpload()
			t.Fatal("retired session acquired a client on the new network")
		}
		if _, err := conn.Write([]byte("old")); err == nil {
			t.Fatal("write accepted after a network change")
		}
		fresh, err := client.DialContext(context.Background())
		if err != nil {
			t.Fatal(err)
		}
		before := peer.started.Load()
		if _, err := fresh.Write([]byte("new")); err != nil {
			t.Fatal(err)
		}
		_ = fresh.Close()
		synctest.Wait()
		if peer.started.Load() != before+1 {
			t.Fatal("fresh session could not post after a reset")
		}
	})
}

func TestRejectedPacketCancelsEarlierStalledPost(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		conn, mux, peer, _ := openPacketTest(t, 1)
		defer close(peer.release)
		peer.failAt = 2
		if _, err := conn.Write(make([]byte, 2*testPostBytes)); err != nil {
			t.Fatal(err)
		}
		time.Sleep(time.Second)
		synctest.Wait()
		if peer.active.Load() != 0 || mux.uploads.Load() != 0 {
			t.Fatal("the first request was left hanging after the second failed")
		}
		if _, err := conn.Write([]byte("tail")); err == nil {
			t.Fatal("session accepted another write after a rejected packet")
		}
	})
}
