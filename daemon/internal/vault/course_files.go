package vault

import (
	"crypto/sha256"
	"fmt"
)

func MaterialHash(b []byte) string { return fmt.Sprintf("%x", sha256.Sum256(b)) }
