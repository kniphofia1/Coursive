// Package relay lets two devices meet when neither can dial the other.
// Protocol: docs/reference/relay-protocol.md
//
// Both devices dial out to the relay over WebSocket and it copies what one
// sends to the other. The link inside is the same mutually authenticated TLS
// as on a direct path, so the relay carries ciphertext and stores nothing.
package relay

import (
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"net"
	"net/url"
	"strconv"
	"strings"
	"time"
	"unicode"
)

const (
	secretHeader = "X-Relay-Secret"
	maxMessage   = 64 << 10 // The most that one message carries.
	window       = 1 << 20  // How far a sender may run ahead of its reader.
	ackEvery     = window / 4
	readLimit    = maxMessage + 1<<10
	meetLimit    = 10 * time.Second
	pingEvery    = 20 * time.Second

	// closeReplaced tells a host that a newer connection took over its room.
	closeReplaced = 4001
)

var (
	ErrAbsent  = errors.New("the other device is not connected to the relay")
	ErrBusy    = errors.New("the relay has too many connections to this device")
	ErrKey     = errors.New("the relay refused the key")
	ErrAddress = errors.New("a relay needs an https address")
	ErrNoRelay = errors.New("this address is not a Coursive relay")
)

// Route is where a device can be met. Knowing it lets another device knock.
// It does not let anyone take the device's place, because only the secret
// behind the room does that.
type Route struct {
	URL  string `json:"url"`
	Room string `json:"room"`
}

// Address returns the relay's origin in one spelling. Plain HTTP is for a
// relay on this machine.
func Address(raw string) (string, error) {
	u, err := url.Parse(strings.TrimSpace(raw))
	if err != nil || len(raw) > 512 || u.Hostname() == "" || u.User != nil || u.RawQuery != "" || u.ForceQuery || strings.Contains(raw, "#") || strings.HasSuffix(u.Host, ":") {
		return "", ErrAddress
	}
	if port := u.Port(); port != "" {
		if n, err := strconv.ParseUint(port, 10, 16); err != nil || n == 0 {
			return "", ErrAddress
		}
	}
	if strings.ContainsAny(u.Hostname(), "[]:") && net.ParseIP(u.Hostname()) == nil ||
		strings.Contains(u.Path, "\\") || strings.IndexFunc(u.Path, unicode.IsControl) >= 0 {
		return "", ErrAddress
	}
	for part := range strings.SplitSeq(u.Path, "/") {
		if part == "." || part == ".." {
			return "", ErrAddress
		}
	}
	scheme := strings.ToLower(u.Scheme)
	if ip := net.ParseIP(u.Hostname()); scheme != "https" && scheme != "wss" && ((scheme != "http" && scheme != "ws") || ip == nil || !ip.IsLoopback()) {
		return "", ErrAddress
	}
	return scheme + "://" + strings.ToLower(u.Host) + strings.TrimRight(u.EscapedPath(), "/"), nil
}

// Valid reports whether another device sent a route that can be used.
func (r Route) Valid() bool {
	address, err := Address(r.URL)
	return err == nil && address == r.URL && validRoom(r.Room)
}

func validRoom(room string) bool {
	raw, err := hex.DecodeString(room)
	return err == nil && len(raw) == sha256.Size && strings.ToLower(room) == room
}

// NewSecret makes the secret that owns a room.
func NewSecret() string {
	raw := make([]byte, 32)
	_, _ = rand.Read(raw)
	return hex.EncodeToString(raw)
}

// Room is the name of the room that a secret owns. The relay checks a claim
// by hashing, so it needs no accounts and no storage.
func Room(secret string) string {
	sum := sha256.Sum256([]byte(secret))
	return hex.EncodeToString(sum[:])
}

// Carries reports whether a connection runs through a relay.
func Carries(c net.Conn) bool { return c.RemoteAddr().Network() == "relay" }

// signal is a text message. Everything else is data.
type signal struct {
	Open  string `json:"open,omitempty"`  // relay to host: a guest waits
	Ready bool   `json:"ready,omitempty"` // relay to guest: the host is here
	Ack   int    `json:"ack,omitempty"`   // device to device: bytes read
}
