// Package vault seals local secrets with a per-install key, and keeps each
// source plugin's sealed values in its own namespace.
package vault

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"os"
	"path/filepath"
	"sync"
)

// KeyPath is the per-install key used to seal secrets at rest.
// It keeps the password out of plain-text config and backups that skip the
// key; it is not a substitute for an OS keychain against a local attacker.
var KeyPath string

var keyMu sync.Mutex

func sealKey() ([]byte, error) {
	keyMu.Lock()
	defer keyMu.Unlock()
	if KeyPath == "" {
		return nil, errors.New("seal key path not set")
	}
	b, err := os.ReadFile(KeyPath)
	if err == nil {
		if len(b) != 32 {
			return nil, errors.New("invalid seal key")
		}
		return b, nil
	}
	if !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	b = make([]byte, 32)
	if _, err = rand.Read(b); err != nil {
		return nil, err
	}
	if err = os.MkdirAll(filepath.Dir(KeyPath), 0700); err != nil {
		return nil, err
	}
	root, err := os.OpenRoot(filepath.Dir(KeyPath))
	if err != nil {
		return nil, err
	}
	defer root.Close()
	if err = publishSecret(root, filepath.Base(KeyPath), b, true); err != nil {
		if errors.Is(err, os.ErrExist) {
			existing, err := root.ReadFile(filepath.Base(KeyPath))
			if err == nil && len(existing) == 32 {
				return existing, nil
			}
		}
		return nil, err
	}
	return b, nil
}

func aead() (cipher.AEAD, error) {
	k, err := sealKey()
	if err != nil {
		return nil, err
	}
	sum := sha256.Sum256(append([]byte("daemon-seal-v1"), k...))
	blk, err := aes.NewCipher(sum[:])
	if err != nil {
		return nil, err
	}
	return cipher.NewGCM(blk)
}

func seal(plain string) (string, error) {
	g, err := aead()
	if err != nil {
		return "", err
	}
	nonce := make([]byte, g.NonceSize())
	rand.Read(nonce)
	return base64.StdEncoding.EncodeToString(g.Seal(nonce, nonce, []byte(plain), nil)), nil
}

func unseal(s string) (string, error) {
	g, err := aead()
	if err != nil {
		return "", err
	}
	b, err := base64.StdEncoding.DecodeString(s)
	if err != nil || len(b) < g.NonceSize() {
		return "", errors.New("bad sealed value")
	}
	p, err := g.Open(nil, b[:g.NonceSize()], b[g.NonceSize():], nil)
	return string(p), err
}

// Seal and Unseal protect local secrets (remembered passwords, API tokens)
// with the per-install key.
func Seal(plain string) (string, error) { return seal(plain) }
func Unseal(s string) (string, error)   { return unseal(s) }

// DeskPolicyMAC authenticates policy bytes in a domain separate from vault secrets.
func DeskPolicyMAC(data []byte) ([]byte, error) {
	key, err := sealKey()
	if err != nil {
		return nil, err
	}
	mac := hmac.New(sha256.New, key)
	mac.Write([]byte("coursive/desk-policy/v1\x00"))
	mac.Write(data)
	return mac.Sum(nil), nil
}
