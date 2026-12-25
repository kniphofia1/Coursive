package sources

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"sync"
	"testing"
	"time"
)

type blockedStdin struct {
	entered chan struct{}
	closed  chan struct{}
	once    sync.Once
	start   sync.Once
}

func (w *blockedStdin) Write([]byte) (int, error) {
	w.start.Do(func() { close(w.entered) })
	<-w.closed
	return 0, io.ErrClosedPipe
}

func (w *blockedStdin) Close() error {
	w.once.Do(func() { close(w.closed) })
	return nil
}

func TestRPCStalledPipeHonorsQueueAndWriterCancellation(t *testing.T) {
	out, closeOutput := io.Pipe()
	defer closeOutput.Close()
	w := &blockedStdin{entered: make(chan struct{}), closed: make(chan struct{})}
	defer w.Close()
	c := newConn(out, w, nil)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	first, second := make(chan error, 1), make(chan error, 1)
	go func() { first <- c.call(ctx, "courses", struct{}{}, nil) }()
	<-w.entered
	queued, stop := context.WithCancel(context.Background())
	stop()
	go func() { second <- c.call(queued, "courses", struct{}{}, nil) }()
	assertCancelled := func(which string, ch chan error) {
		t.Helper()
		select {
		case err := <-ch:
			if !errors.Is(err, context.Canceled) {
				t.Errorf("%s returned %v", which, err)
			}
		case <-time.After(time.Second):
			t.Errorf("%s ignored cancellation", which)
		}
	}
	assertCancelled("queued call", second)
	select {
	case <-w.closed:
		t.Fatal("cancelled queued request shut down unrelated active write")
	default:
	}
	cancel()
	assertCancelled("active call", first)
}

type rpcOutput struct {
	bytes.Buffer
	truncate bool
}

func (w *rpcOutput) Close() error { return nil }
func (w *rpcOutput) Write(b []byte) (int, error) {
	if w.truncate {
		return len(b) - 1, nil
	}
	return w.Buffer.Write(b)
}

func TestRPCMarshalFailureRepliesWithError(t *testing.T) {
	out, closeOutput := io.Pipe()
	defer closeOutput.Close()
	w := &rpcOutput{}
	c := newConn(out, w, func(string, json.RawMessage) (any, error) { return make(chan int), nil })
	id := int64(42)
	c.serve(message{ID: &id, Method: "unsupported"})
	var reply message
	if err := json.Unmarshal(w.Bytes(), &reply); err != nil {
		t.Fatal(err)
	}
	if reply.Error == nil || reply.ID == nil || *reply.ID != id || len(reply.Result) != 0 {
		t.Fatalf("invalid error reply: %s", w.Bytes())
	}
}

func TestRPCShortWriteInvalidatesFraming(t *testing.T) {
	out, closeOutput := io.Pipe()
	defer closeOutput.Close()
	c := newConn(out, &rpcOutput{truncate: true}, func(string, json.RawMessage) (any, error) { return true, nil })
	id := int64(42)
	c.serve(message{ID: &id, Method: "get"})
	select {
	case <-c.closed:
	default:
		t.Fatal("connection accepted a truncated frame")
	}
}
