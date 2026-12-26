// Package httpstream manages streamed HTTP responses that arrive after a
// transport has already handed a connection to its caller.
package httpstream

import (
	"context"
	"io"
	"sync"
)

// Reader is a response body that may not have arrived yet.
//
// Opening a stream returns as soon as there is a connection to send the
// request on; the response comes later. Reads wait for it. Waiting for it
// before handing the connection out would add a round trip to every proxied
// connection, which is the cost this transport exists to avoid.
type Reader struct {
	cancel context.CancelFunc
	ready  chan struct{}

	mu   sync.Mutex
	body io.ReadCloser
	err  error
	done bool
}

// NewReader ties the response to the cancellation of its request.
func NewReader(cancel context.CancelFunc) *Reader {
	return &Reader{cancel: cancel, ready: make(chan struct{})}
}

// Set hands over the response body. A reader closed in the meantime closes it.
func (r *Reader) Set(body io.ReadCloser) {
	r.mu.Lock()
	if r.done {
		r.mu.Unlock()
		_ = body.Close()
		return
	}
	r.done = true
	r.body = body
	close(r.ready)
	r.mu.Unlock()
}

// Fail ends the wait with [err]; every read from now on returns it.
func (r *Reader) Fail(err error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.done {
		return
	}
	r.done = true
	r.err = err
	close(r.ready)
}

// Failure reports the error the stream ended with, if it has ended.
func (r *Reader) Failure() error {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.err
}

func (r *Reader) Read(b []byte) (int, error) {
	<-r.ready
	r.mu.Lock()
	body, err := r.body, r.err
	r.mu.Unlock()
	if body == nil {
		if err == nil {
			err = io.ErrClosedPipe
		}
		return 0, err
	}
	return body.Read(b)
}

func (r *Reader) Close() error {
	r.mu.Lock()
	body := r.body
	r.body = nil
	if !r.done {
		r.done = true
		r.err = io.ErrClosedPipe
		close(r.ready)
	} else if r.err == nil {
		r.err = io.ErrClosedPipe
	}
	r.mu.Unlock()
	// Cancelling the request resets the stream, which is how the server learns
	// the session is over. Closing the body alone would only stop reading it.
	r.cancel()
	if body != nil {
		return body.Close()
	}
	return nil
}
