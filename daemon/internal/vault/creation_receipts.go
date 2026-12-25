package vault

import (
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"
)

const creationReceiptSchema = "coursive/creation-receipt@1"

const MaxScheduleMatchIDBytes = 1024

var ErrCreationUnavailable = errors.New("原资料已删除或尚未同步")

var ErrCreationIncomplete = errors.New("资料的创建记录尚未同步")

type CreationOperation struct {
	kind string
	ID   string
}

type CreationReceipt struct {
	ScheduleHash string `json:"schedule_sha256,omitempty"`
	Schema       string `json:"schema"`
	Kind         string `json:"kind"`
	EntityID     string `json:"entity_id"`
	Request      string `json:"request_sha256"`
	MatchedID    string `json:"matched_id,omitempty"`
}

func NewCreationOperation(kind, key string) (CreationOperation, error) {
	if len(key) < 6 || len(key) > 80 {
		return CreationOperation{}, ErrInvalidRecord
	}
	for _, ch := range key {
		if (ch < 'a' || ch > 'z') && (ch < '0' || ch > '9') {
			return CreationOperation{}, ErrInvalidRecord
		}
	}
	return CreationOperation{kind: kind, ID: "agent-" + kind + "-" + MaterialHash([]byte(key))}, nil
}

func (op CreationOperation) Path() string {
	return "creation-receipts/" + op.kind + "/" + op.ID + ".json"
}

func (receipt CreationReceipt) Path() string {
	return CreationOperation{kind: receipt.Kind, ID: receipt.EntityID}.Path()
}

func (op CreationOperation) Receipt(payload any) (CreationReceipt, error) {
	b, err := json.Marshal(payload)
	if err != nil {
		return CreationReceipt{}, err
	}
	return CreationReceipt{Schema: creationReceiptSchema, Kind: op.kind, EntityID: op.ID, Request: MaterialHash(b)}, nil
}

func (op CreationOperation) Read(ctx context.Context, root *os.Root) (CreationReceipt, error) {
	var receipt CreationReceipt
	if _, err := ReadLibraryJSON(ctx, root, op.Path(), 8192, &receipt); err != nil {
		return receipt, err
	}
	if receipt.Schema != creationReceiptSchema || receipt.Kind != op.kind || receipt.EntityID != op.ID || len(receipt.Request) != 64 {
		return receipt, ErrInvalidRecord
	}
	if _, err := hex.DecodeString(receipt.Request); err != nil {
		return receipt, ErrInvalidRecord
	}
	if receipt.MatchedID != "" && (op.kind != "schedule" || receipt.MatchedID == op.ID || len(receipt.MatchedID) > MaxScheduleMatchIDBytes) {
		return receipt, ErrInvalidRecord
	}
	return receipt, nil
}
