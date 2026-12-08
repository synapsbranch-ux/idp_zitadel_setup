package main

import (
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/mail"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	signatureHeader    = "ZITADEL-Signature"
	signatureTolerance = 300 * time.Second // same tolerance as ZITADEL's pkg/actions
	maxBodyBytes       = 256 << 10
	// ZITADEL aborts the webhook call after 5 s: answer before that, ZITADEL retries failures.
	deliveryBudget = 4 * time.Second
)

// payload is what ZITADEL's HTTP email provider posts (internal/notification/types/user_email.go).
type payload struct {
	ContextInfo struct {
		RecipientEmailAddress string `json:"recipientEmailAddress"`
		EventType             string `json:"eventType"`
	} `json:"contextInfo"`
	TemplateData templateData `json:"templateData"`
}

// verifySignature checks "t=<unix>,v1=<hex>" where v1 = HMAC-SHA256(key, "<t>.<body>").
func verifySignature(body []byte, header, key string, now time.Time) error {
	if header == "" {
		return errors.New("missing signature")
	}
	var ts int64
	var sigs [][]byte
	for part := range strings.SplitSeq(header, ",") {
		k, v, ok := strings.Cut(part, "=")
		if !ok {
			return errors.New("malformed signature header")
		}
		switch k {
		case "t":
			n, err := strconv.ParseInt(v, 10, 64)
			if err != nil {
				return errors.New("malformed signature timestamp")
			}
			ts = n
		case "v1":
			if s, err := hex.DecodeString(v); err == nil {
				sigs = append(sigs, s)
			}
		}
	}
	if ts == 0 || len(sigs) == 0 {
		return errors.New("malformed signature header")
	}
	if d := now.Sub(time.Unix(ts, 0)); d > signatureTolerance || d < -signatureTolerance {
		return errors.New("signature timestamp outside tolerance")
	}
	mac := hmac.New(sha256.New, []byte(key))
	fmt.Fprintf(mac, "%d.", ts)
	mac.Write(body)
	want := mac.Sum(nil)
	for _, s := range sigs {
		if hmac.Equal(want, s) {
			return nil
		}
	}
	return errors.New("invalid signature")
}

// replayCache remembers signatures of delivered requests for the tolerance window, so a
// captured request cannot trigger the same email twice.
type replayCache struct {
	mu   sync.Mutex
	seen map[string]time.Time
}

func (c *replayCache) has(sig string) bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	_, ok := c.seen[sig]
	return ok
}

func (c *replayCache) add(sig string, now time.Time) {
	c.mu.Lock()
	defer c.mu.Unlock()
	for k, t := range c.seen {
		if now.Sub(t) > 2*signatureTolerance {
			delete(c.seen, k)
		}
	}
	c.seen[sig] = now
}

type server struct {
	cfg    config
	sender sender
	log    *slog.Logger
	replay *replayCache
	now    func() time.Time
	sleep  func(time.Duration)
}

func newServer(cfg config, s sender, log *slog.Logger) *server {
	return &server{cfg: cfg, sender: s, log: log, replay: &replayCache{seen: map[string]time.Time{}}, now: time.Now, sleep: time.Sleep}
}

func (s *server) routes() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, _ *http.Request) {
		writeJSON(w, http.StatusOK, map[string]any{"status": "ok", "emailConfigured": s.cfg.enabled()})
	})
	mux.HandleFunc("POST /notify/email", s.handleEmail)
	return mux
}

func (s *server) handleEmail(w http.ResponseWriter, r *http.Request) {
	start := s.now()
	if !s.cfg.enabled() {
		writeJSON(w, http.StatusServiceUnavailable, map[string]string{"error": "email delivery is not configured"})
		return
	}
	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxBodyBytes))
	if err != nil {
		writeJSON(w, http.StatusRequestEntityTooLarge, map[string]string{"error": "body too large"})
		return
	}
	sig := r.Header.Get(signatureHeader)
	if err := verifySignature(body, sig, s.cfg.SigningKey, start); err != nil {
		s.log.Warn("rejected request", "reason", err.Error(), "remote", r.RemoteAddr)
		writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "invalid signature"})
		return
	}
	if s.replay.has(sig) {
		s.log.Info("duplicate request ignored")
		writeJSON(w, http.StatusOK, map[string]string{"status": "duplicate"})
		return
	}

	var p payload
	if err := json.Unmarshal(body, &p); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid JSON"})
		return
	}
	to, err := mail.ParseAddress(p.ContextInfo.RecipientEmailAddress)
	if err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid recipient"})
		return
	}
	subject := firstNonEmpty(p.TemplateData.Subject, p.TemplateData.Title)
	if subject == "" {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "missing subject"})
		return
	}
	html, text, err := render(p.TemplateData)
	if err != nil {
		s.log.Error("render failed", "err", err.Error(), "eventType", p.ContextInfo.EventType)
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "render failed"})
		return
	}
	msg := message{
		From: s.cfg.From, ReplyTo: s.cfg.ReplyTo, To: to.Address, Subject: subject, HTML: html, Text: text,
		// The same notification retried by ZITADEL has the same body: the provider deduplicates it.
		IdempotencyKey: hex.EncodeToString(sha256sum(body)),
	}

	ctx, cancel := context.WithTimeout(r.Context(), deliveryBudget)
	defer cancel()
	id, attempts, err := s.deliver(ctx, msg)
	fields := []any{"eventType", p.ContextInfo.EventType, "recipientDomain", domainOf(to.Address), "attempts", attempts, "durationMs", s.now().Sub(start).Milliseconds()}
	if err != nil {
		s.log.Error("email delivery failed", append(fields, "err", err.Error())...)
		writeJSON(w, http.StatusBadGateway, map[string]string{"error": "email provider failed"})
		return
	}
	s.replay.add(sig, s.now())
	s.log.Info("email sent", append(fields, "providerMessageId", id)...)
	writeJSON(w, http.StatusOK, map[string]string{"status": "sent"})
}

// deliver retries transient provider failures with exponential backoff inside the budget.
func (s *server) deliver(ctx context.Context, m message) (id string, attempts int, err error) {
	backoff := 250 * time.Millisecond
	for attempts = 1; ; attempts++ {
		id, err = s.sender.Send(ctx, m)
		var pe *providerError
		retryable := err != nil && (!errors.As(err, &pe) || pe.retryable())
		if !retryable || attempts == 3 {
			return id, attempts, err
		}
		if deadline, ok := ctx.Deadline(); ok && time.Until(deadline) < backoff+time.Second {
			return id, attempts, err
		}
		s.sleep(backoff)
		backoff *= 2
	}
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func sha256sum(b []byte) []byte { h := sha256.Sum256(b); return h[:] }

func domainOf(addr string) string { return addr[strings.LastIndexByte(addr, '@')+1:] }

func firstNonEmpty(v ...string) string {
	for _, s := range v {
		if strings.TrimSpace(s) != "" {
			return strings.TrimSpace(s)
		}
	}
	return ""
}
