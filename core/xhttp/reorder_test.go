package xhttp

import (
	"bytes"
	"errors"
	"io"
	"testing"
	"testing/synctest"
)

// An in-order upload is allowed to be faster than the target. A full input
// buffer holds up the next HTTP handler until the target starts consuming it.
func TestSlowTargetBackpressuresPacketPosts(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		q := newReorderQueue()
		defer q.close()
		want := make([]byte, maxBufferedPosts+1)
		for i := range want {
			want[i] = byte(i)
		}
		for i := range maxBufferedPosts {
			if err := q.pushPacket(uint64(i), want[i:i+1]); err != nil {
				t.Fatal(err)
			}
		}

		posted := make(chan error, 1)
		go func() { posted <- q.pushPacket(maxBufferedPosts, want[maxBufferedPosts:]) }()
		synctest.Wait()
		select {
		case err := <-posted:
			t.Fatalf("full input buffer allowed another POST to finish: %v", err)
		default:
		}

		got := make([]byte, len(want))
		if _, err := io.ReadFull(q, got); err != nil {
			t.Fatal(err)
		}
		if err := <-posted; err != nil {
			t.Fatal(err)
		}
		if !bytes.Equal(got, want) {
			t.Fatalf("unexpected payload: %v", got)
		}
	})
}

func TestClosingAFullQueueReleasesPendingPost(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		q := newReorderQueue()
		for i := range maxBufferedPosts {
			if err := q.pushPacket(uint64(i), []byte{1}); err != nil {
				t.Fatal(err)
			}
		}
		posted := make(chan error, 1)
		go func() { posted <- q.pushPacket(maxBufferedPosts, []byte{1}) }()
		synctest.Wait()
		q.close()
		if err := <-posted; !errors.Is(err, io.ErrClosedPipe) {
			t.Fatalf("expected a closed pipe, got %v", err)
		}
	})
}

// Missing packet zero must still break the session if reassembly fills up.
func TestUnresolvedSequenceGapIsBounded(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		q := newReorderQueue()
		defer q.close()
		go func() {
			for i := 1; i < 2*maxBufferedPosts; i++ {
				if err := q.pushPacket(uint64(i), []byte{1}); err != nil {
					return
				}
			}
		}()
		done := make(chan error, 1)
		go func() {
			_, err := q.Read(make([]byte, 1))
			done <- err
		}()
		synctest.Wait()
		select {
		case err := <-done:
			if err == nil || errors.Is(err, io.EOF) {
				t.Fatalf("expected a reassembly error, got %v", err)
			}
		default:
			t.Fatal("reader still waiting after the reassembly buffer filled up")
		}
	})
}
