package httpstream

import (
	"context"
	"fmt"
	"io"
	"net/http"
	"net/http/httptrace"
	"sync"
)

// Dial starts one HTTP/2 request with a streaming upload. Its caller owns
// the pipe writer and must close both that and the returned reader.
//
// The request context limits the dial. After Dial returns, callers such as
// the DNS pool may cancel it immediately. From then on the stream belongs to
// the connection, bounded by the lifetime of the transport.
func Dial(lifetime context.Context, transport http.RoundTripper, request *http.Request, protocol string) (io.ReadCloser, error) {
	dial := request.Context()
	if err := dial.Err(); err != nil {
		_ = request.Body.Close()
		return nil, err
	}
	if err := lifetime.Err(); err != nil {
		_ = request.Body.Close()
		return nil, err
	}

	ctx, cancel := context.WithCancel(context.WithoutCancel(dial))
	stop := context.AfterFunc(lifetime, cancel)
	reader := NewReader(func() {
		stop()
		cancel()
		// The transport can fail before it ever reads from the request pipe.
		_ = request.Body.Close()
	})
	connected := make(chan struct{})
	signal := sync.OnceFunc(func() { close(connected) })
	traced := httptrace.WithClientTrace(ctx, &httptrace.ClientTrace{
		GotConn: func(httptrace.GotConnInfo) { signal() },
	})
	go func() {
		defer signal()
		response, err := transport.RoundTrip(request.WithContext(traced))
		if err == nil && response.StatusCode != http.StatusOK {
			// A proxy controls the HTTP reason phrase. Only the code belongs in logs.
			err = fmt.Errorf("%s: unexpected status: %d", protocol, response.StatusCode)
			_ = response.Body.Close()
		}
		if err != nil {
			reader.Fail(err)
			_ = reader.Close()
			return
		}
		reader.Set(response.Body)
	}()
	// Do not wait for response headers: the peer may need our first write
	// before it can reply. Keep cancellation effective while connecting.
	select {
	case <-dial.Done():
	case <-lifetime.Done():
	case <-connected:
	}
	if err := dial.Err(); err != nil {
		_ = reader.Close()
		return nil, err
	}
	if err := lifetime.Err(); err != nil {
		_ = reader.Close()
		return nil, err
	}
	if err := reader.Failure(); err != nil {
		return nil, err
	}
	return reader, nil
}
