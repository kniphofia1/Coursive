package cloudsync

import (
	"bytes"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/hex"
	"encoding/pem"
	"errors"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
	"math/big"
	"net/http"
	"os"
	"time"
)

// Identity persists a single keypair atomically. Regeneration requires an
// explicit re-pair, including when an existing identity is unreadable.
func Identity(root *os.Root) (*tls.Config, string, error) {
	const file = ".host.pem"
	raw, err := root.ReadFile(file)
	if os.IsNotExist(err) {
		pub, key, e := ed25519.GenerateKey(rand.Reader)
		if e != nil {
			return nil, "", e
		}
		now := time.Now()
		serial, e := rand.Int(rand.Reader, new(big.Int).Lsh(big.NewInt(1), 128))
		if e != nil {
			return nil, "", e
		}
		template := &x509.Certificate{SerialNumber: serial, Subject: pkix.Name{CommonName: "Coursive"}, NotBefore: now.Add(-time.Hour), NotAfter: now.AddDate(10, 0, 0), KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth}}
		der, e := x509.CreateCertificate(rand.Reader, template, template, pub, key)
		if e != nil {
			return nil, "", e
		}
		pk, e := x509.MarshalPKCS8PrivateKey(key)
		if e != nil {
			return nil, "", e
		}
		raw = append(pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der}), pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: pk})...)
		err = filecommit.Create(root, file, bytes.NewReader(raw), 0600)
	}
	if err != nil {
		return nil, "", err
	}
	cert, err := tls.X509KeyPair(raw, raw)
	if err != nil {
		return nil, "", err
	}
	hash := sha256.Sum256(cert.Certificate[0])
	return &tls.Config{MinVersion: tls.VersionTLS13, Certificates: []tls.Certificate{cert}}, hex.EncodeToString(hash[:]), nil
}

// The out-of-band leaf digest is the entire trust anchor. A publicly
// trusted replacement must fail too. Never send credentials on redirects.
func Pinned(pin string) (*http.Transport, error) {
	want, e := hex.DecodeString(pin)
	pinned := e == nil && len(want) == sha256.Size
	if !pinned {
		return nil, errors.New("无效的 TLS 指纹")
	}
	t := http.DefaultTransport.(*http.Transport).Clone()
	t.Proxy = nil
	// Only the validated out-of-band pin replaces PKIX verification.
	t.TLSClientConfig = &tls.Config{MinVersion: tls.VersionTLS13, InsecureSkipVerify: pinned, VerifyConnection: func(cs tls.ConnectionState) error {
		if pinned && len(cs.PeerCertificates) > 0 && cs.PeerCertificates[0] != nil {
			leaf := cs.PeerCertificates[0]
			hash := sha256.Sum256(leaf.Raw)
			now := time.Now()
			if subtle.ConstantTimeCompare(hash[:], want) == 1 && !now.Before(leaf.NotBefore) && now.Before(leaf.NotAfter) {
				return nil
			}
		}
		return errors.New("同步主机证书已变化或过期，请重新配对")
	}}
	return t, nil
}
