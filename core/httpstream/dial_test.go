package httpstream

import (
	"context"
	"errors"
	"io"
	"net/http"
	"net/http/httptrace"
	"strings"
	"sync/atomic"
	"testing"
	"testing/synctest"
)

type trip func(*http.Request) (*http.Response, error)

func (f trip) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func upload(t *testing.T, ctx context.Context) (*http.Request, *io.PipeWriter) {
	t.Helper()
	r, w := io.Pipe()
	request, err := http.NewRequestWithContext(ctx, http.MethodPost, "https://peer.test/stream", r)
	if err != nil {
		t.Fatal(err)
	}
	return request, w
}

func TestAbortWhileDialling(t *testing.T) {
	for _, lifetime := range []bool{false, true} {
		name := "dial"
		if lifetime {
			name = "transport"
		}
		t.Run(name, func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				parent, shutdown := context.WithCancel(t.Context())
				defer shutdown()
				ctx, cancel := context.WithCancel(t.Context())
				defer cancel()
				req, w := upload(t, ctx)
				defer w.Close()
				_, err := Dial(parent, trip(func(r *http.Request) (*http.Response, error) {
					if lifetime {
						shutdown()
					} else {
						cancel()
					}
					<-r.Context().Done()
					return nil, r.Context().Err()
				}), req, "test")
				if !errors.Is(err, context.Canceled) {
					t.Fatalf("dial returned %v", err)
				}
				if _, err = w.Write([]byte("data")); !errors.Is(err, io.ErrClosedPipe) {
					t.Fatalf("writer: %v", err)
				}
			})
		})
	}
}

func TestCloseBeforeResponse(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		ctx, cancel := context.WithCancel(t.Context())
		defer cancel()
		req, w := upload(t, ctx)
		defer w.Close()
		response := new(countingBody)
		reader, err := Dial(t.Context(), trip(func(r *http.Request) (*http.Response, error) {
			httptrace.ContextClientTrace(r.Context()).GotConn(httptrace.GotConnInfo{})
			<-r.Context().Done()
			return &http.Response{StatusCode: 200, Body: response}, nil
		}), req, "test")
		if err != nil {
			t.Fatal(err)
		}
		cancel()
		read, write := make(chan error, 1), make(chan error, 1)
		go func() { _, err := reader.Read(make([]byte, 1)); read <- err }()
		go func() { _, err := w.Write([]byte("upload")); write <- err }()
		synctest.Wait()
		if response.closes.Load() != 0 || len(read) != 0 || len(write) != 0 {
			t.Fatal("request ended with its dial context")
		}
		_ = reader.Close()
		synctest.Wait()
		_ = reader.Close()
		if response.closes.Load() != 1 {
			t.Fatalf("closed late response %d times", response.closes.Load())
		}
		if !errors.Is(<-read, io.ErrClosedPipe) || !errors.Is(<-write, io.ErrClosedPipe) {
			t.Fatal("connection not closed")
		}
	})
}

type countingBody struct{ closes atomic.Int32 }

func (b *countingBody) Read([]byte) (int, error) { return 0, io.EOF }
func (b *countingBody) Close() error             { b.closes.Add(1); return nil }

func TestRejectStatusWithoutReasonPhrase(t *testing.T) {
	req, w := upload(t, t.Context())
	defer w.Close()
	response := new(countingBody)
	_, err := Dial(t.Context(), trip(func(r *http.Request) (*http.Response, error) {
		return &http.Response{StatusCode: 403, Status: "403 private-identifier", Body: response}, nil
	}), req, "test")
	if err == nil || !strings.Contains(err.Error(), "403") || strings.Contains(err.Error(), "private-identifier") {
		t.Fatalf("unexpected error: %v", err)
	}
	if response.closes.Load() != 1 {
		t.Fatalf("closed rejected response %d times", response.closes.Load())
	}
	if _, err = w.Write([]byte("data")); !errors.Is(err, io.ErrClosedPipe) {
		t.Fatalf("writer: %v", err)
	}
}

func TestCloseAfterResponse(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		req, w := upload(t, t.Context())
		defer w.Close()
		response := new(countingBody)
		reader, err := Dial(t.Context(), trip(func(r *http.Request) (*http.Response, error) {
			return &http.Response{StatusCode: 200, Body: response}, nil
		}), req, "test")
		if err != nil {
			t.Fatal(err)
		}
		if _, err = reader.Read(make([]byte, 1)); !errors.Is(err, io.EOF) {
			t.Fatalf("read: %v", err)
		}
		for range 4 {
			go reader.Close()
		}
		synctest.Wait()
		if response.closes.Load() != 1 {
			t.Fatalf("closed response %d times", response.closes.Load())
		}
	})
}
