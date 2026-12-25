// Command coursive-cloud runs a single-owner v5 replica behind a local
// TLS reverse proxy, or on loopback for development.
package main

import (
	"context"
	"crypto/tls"
	"errors"
	"flag"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/cloudsync"
)

func main() {
	addr := flag.String("listen", "127.0.0.1:7742", "loopback host:port")
	dir := flag.String("root", "", "dedicated replica directory")
	auto := flag.Bool("tls-auto", false, "persist a pinned TLS identity under root")
	flag.Parse()
	host, _, err := net.SplitHostPort(*addr)
	token := os.Getenv("COURSIVE_CLOUD_TOKEN")
	if err != nil || (!*auto && !net.ParseIP(host).IsLoopback()) || *dir == "" || len(token) < 32 {
		log.Fatal("provide -root, a loopback IP and COURSIVE_CLOUD_TOKEN (at least 32 characters)")
	}
	if err = os.MkdirAll(*dir, 0700); err != nil {
		log.Fatal(err)
	}
	root, err := os.OpenRoot(*dir)
	if err != nil {
		log.Fatal(err)
	}
	defer root.Close()
	listener, err := net.Listen("tcp", *addr)
	if err != nil {
		log.Fatal(err)
	}
	if *auto {
		config, pin, e := cloudsync.Identity(root)
		if e != nil {
			log.Fatal(e)
		}
		listener = tls.NewListener(listener, config)
		log.Printf("tls_pin=%s", pin)
	}
	server := &http.Server{Handler: &cloudsync.Handler{Root: root, Token: token}, ReadHeaderTimeout: 10 * time.Second, ReadTimeout: 30 * time.Minute, WriteTimeout: 30 * time.Minute, IdleTimeout: time.Minute}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt)
	defer stop()
	done := make(chan struct{})
	go func() {
		defer close(done)
		<-ctx.Done()
		timeout, cancel := context.WithTimeout(context.Background(), 25*time.Second)
		defer cancel()
		if server.Shutdown(timeout) != nil {
			server.Close()
		}
	}()
	log.Printf("Coursive cloud listening on %s", listener.Addr())
	if err := server.Serve(listener); !errors.Is(err, http.ErrServerClosed) {
		log.Fatal(err)
	}
	<-done
}
