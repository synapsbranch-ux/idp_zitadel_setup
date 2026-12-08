package main

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

const testKey = "zitadel-test-signing-key"

func sign(body []byte, key string, t time.Time) string {
	mac := hmac.New(sha256.New, []byte(key))
	fmt.Fprintf(mac, "%d.", t.Unix())
	mac.Write(body)
	return fmt.Sprintf("t=%d,v1=%s", t.Unix(), hex.EncodeToString(mac.Sum(nil)))
}

// Vector computed independently: printf '1700000000.<body>' | openssl dgst -sha256 -hmac <key>
func TestVerifySignatureKnownVector(t *testing.T) {
	body := []byte(`{"contextInfo":{"recipientEmailAddress":"a@b.c"}}`)
	header := "t=1700000000,v1=f0aad8b1de4747323196407b34560b789eb3cf1402d0b14124b915ed5ecd1940"
	if err := verifySignature(body, header, testKey, time.Unix(1700000010, 0)); err != nil {
		t.Fatalf("valid vector rejected: %v", err)
	}
}

func TestVerifySignatureRejects(t *testing.T) {
	now := time.Unix(1700000000, 0)
	body := []byte(`{"x":1}`)
	good := sign(body, testKey, now)
	cases := map[string]struct {
		body   []byte
		header string
		at     time.Time
	}{
		"missing":      {body, "", now},
		"malformed":    {body, "garbage", now},
		"wrong key":    {body, sign(body, "other-key", now), now},
		"tampered":     {[]byte(`{"x":2}`), good, now},
		"expired":      {body, good, now.Add(301 * time.Second)},
		"future":       {body, sign(body, testKey, now.Add(10*time.Minute)), now},
		"no signature": {body, "t=1700000000", now},
	}
	for name, c := range cases {
		if err := verifySignature(c.body, c.header, testKey, c.at); err == nil {
			t.Errorf("%s: accepted", name)
		}
	}
	// ZITADEL may send several v1 values (key rotation): any match is enough.
	multi := sign(body, "old-key", now) + "," + strings.Split(good, ",")[1]
	if err := verifySignature(body, multi, testKey, now); err != nil {
		t.Errorf("multiple signatures: %v", err)
	}
}

type fakeProvider struct {
	statuses []int // returned in order, then 200
	calls    atomic.Int32
	last     map[string]any
	lastKey  string
}

func (f *fakeProvider) server(t *testing.T) *httptest.Server {
	return httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		n := int(f.calls.Add(1)) - 1
		if r.Header.Get("Authorization") != "Bearer re_test" {
			t.Errorf("missing API key")
		}
		f.lastKey = r.Header.Get("Idempotency-Key")
		_ = json.NewDecoder(r.Body).Decode(&f.last)
		if n < len(f.statuses) {
			w.WriteHeader(f.statuses[n])
			_, _ = io.WriteString(w, `{"name":"some_error","message":"contains user@example.com"}`)
			return
		}
		_, _ = io.WriteString(w, `{"id":"msg_123"}`)
	}))
}

func newTestServer(t *testing.T, p *fakeProvider) (*server, *bytes.Buffer, func()) {
	srv := p.server(t)
	logs := &bytes.Buffer{}
	cfg := config{SigningKey: testKey, APIKey: "re_test", APIURL: srv.URL, From: "IDP <no-reply@idp.test>"}
	s := newServer(cfg, &resend{baseURL: srv.URL, apiKey: "re_test", client: srv.Client()}, slog.New(slog.NewJSONHandler(logs, nil)))
	s.sleep = func(time.Duration) {}
	return s, logs, srv.Close
}

const samplePayload = `{"contextInfo":{"recipientEmailAddress":"jane@example.com","eventType":"user.human.password.code.added"},
"templateData":{"title":"Reset password","subject":"Reset password","greeting":"Hello Jane,","text":"Use the code <strong>ABC123</strong><script>alert(1)</script>",
"url":"https://auth.example.com/ui/v2/login/password/set?code=ABC123","buttonText":"Reset","primaryColor":"red;background:url(x)"},
"args":{"code":"ABC123"}}`

func post(s *server, body, sig string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(http.MethodPost, "/notify/email", strings.NewReader(body))
	if sig != "" {
		req.Header.Set(signatureHeader, sig)
	}
	rec := httptest.NewRecorder()
	s.routes().ServeHTTP(rec, req)
	return rec
}

func TestSendsEmailAndNeverLogsSecrets(t *testing.T) {
	p := &fakeProvider{}
	s, logs, stop := newTestServer(t, p)
	defer stop()
	rec := post(s, samplePayload, sign([]byte(samplePayload), testKey, time.Now()))
	if rec.Code != http.StatusOK {
		t.Fatalf("status %d: %s", rec.Code, rec.Body)
	}
	if p.last["to"].([]any)[0] != "jane@example.com" || p.last["subject"] != "Reset password" || p.last["from"] != "IDP <no-reply@idp.test>" {
		t.Errorf("unexpected provider request: %v", p.last)
	}
	sum := sha256.Sum256([]byte(samplePayload))
	if p.lastKey != hex.EncodeToString(sum[:]) {
		t.Errorf("idempotency key is not sha256(body)")
	}
	html := p.last["html"].(string)
	if strings.Contains(html, "<script>") || !strings.Contains(html, "<strong>ABC123</strong>") {
		t.Errorf("text not sanitized as expected: %s", html)
	}
	if strings.Contains(html, "url(x)") || !strings.Contains(html, "#5469d4") {
		t.Errorf("invalid color not replaced")
	}
	for _, secret := range []string{"ABC123", "jane@", "password/set"} {
		if strings.Contains(logs.String(), secret) {
			t.Errorf("logs contain %q: %s", secret, logs)
		}
	}
}

func TestResponseCodes(t *testing.T) {
	p := &fakeProvider{}
	s, _, stop := newTestServer(t, p)
	defer stop()
	now := time.Now()
	sig := func(b string) string { return sign([]byte(b), testKey, now) }

	if rec := post(s, samplePayload, ""); rec.Code != http.StatusUnauthorized {
		t.Errorf("unsigned: %d", rec.Code)
	}
	if rec := post(s, samplePayload, sign([]byte(samplePayload), "wrong", now)); rec.Code != http.StatusUnauthorized {
		t.Errorf("bad signature: %d", rec.Code)
	}
	if rec := post(s, "{", sig("{")); rec.Code != http.StatusBadRequest {
		t.Errorf("bad JSON: %d", rec.Code)
	}
	noRecipient := `{"templateData":{"subject":"x"}}`
	if rec := post(s, noRecipient, sig(noRecipient)); rec.Code != http.StatusBadRequest {
		t.Errorf("no recipient: %d", rec.Code)
	}
	big := `{"x":"` + strings.Repeat("a", maxBodyBytes) + `"}`
	if rec := post(s, big, sig(big)); rec.Code != http.StatusRequestEntityTooLarge {
		t.Errorf("oversized: %d", rec.Code)
	}
	if p.calls.Load() != 0 {
		t.Errorf("provider called for rejected requests")
	}

	// A replayed (already delivered) request does not send the email again.
	good := sig(samplePayload)
	post(s, samplePayload, good)
	if rec := post(s, samplePayload, good); rec.Code != http.StatusOK || p.calls.Load() != 1 {
		t.Errorf("replay: status %d, provider calls %d", rec.Code, p.calls.Load())
	}
}

func TestRetries(t *testing.T) {
	// Transient errors are retried, then succeed.
	p := &fakeProvider{statuses: []int{503, 429}}
	s, _, stop := newTestServer(t, p)
	if rec := post(s, samplePayload, sign([]byte(samplePayload), testKey, time.Now())); rec.Code != http.StatusOK || p.calls.Load() != 3 {
		t.Errorf("transient: status %d, calls %d", rec.Code, p.calls.Load())
	}
	stop()

	// Permanent errors are not retried and return 502 so ZITADEL records the failure.
	p = &fakeProvider{statuses: []int{422}}
	s, logs, stop := newTestServer(t, p)
	defer stop()
	if rec := post(s, samplePayload, sign([]byte(samplePayload), testKey, time.Now())); rec.Code != http.StatusBadGateway || p.calls.Load() != 1 {
		t.Errorf("permanent: status %d, calls %d", rec.Code, p.calls.Load())
	}
	if strings.Contains(logs.String(), "user@example.com") {
		t.Errorf("provider error message (may hold addresses) was logged")
	}

	// Retries stop at 3 attempts.
	p = &fakeProvider{statuses: []int{500, 500, 500, 500}}
	s, _, stop2 := newTestServer(t, p)
	defer stop2()
	if rec := post(s, samplePayload, sign([]byte(samplePayload), testKey, time.Now())); rec.Code != http.StatusBadGateway || p.calls.Load() != 3 {
		t.Errorf("exhausted: status %d, calls %d", rec.Code, p.calls.Load())
	}
}

func TestIdleAndConfig(t *testing.T) {
	s := newServer(config{}, nil, slog.New(slog.NewJSONHandler(io.Discard, nil)))
	if rec := post(s, samplePayload, "t=1,v1=00"); rec.Code != http.StatusServiceUnavailable {
		t.Errorf("idle service: %d", rec.Code)
	}
	rec := httptest.NewRecorder()
	s.routes().ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/healthz", nil))
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"emailConfigured":false`) {
		t.Errorf("healthz: %d %s", rec.Code, rec.Body)
	}

	env := func(m map[string]string) func(string) string { return func(k string) string { return m[k] } }
	if _, err := loadConfig(env(map[string]string{"ZITADEL_SIGNING_KEY": "k"})); err == nil {
		t.Errorf("partial configuration accepted")
	}
	if _, err := loadConfig(env(map[string]string{"ZITADEL_SIGNING_KEY": "k", "RESEND_API_KEY": "r", "EMAIL_FROM": "not an address"})); err == nil {
		t.Errorf("invalid sender accepted")
	}
	if c, err := loadConfig(env(map[string]string{"ZITADEL_SIGNING_KEY": "k", "RESEND_API_KEY": "r", "EMAIL_FROM": "IDP <a@b.co>"})); err != nil || !c.enabled() {
		t.Errorf("valid configuration rejected: %v", err)
	}
}

func TestRenderRejectsUnsafeLinks(t *testing.T) {
	html, text, err := render(templateData{Text: "Hi<br>there", URL: "javascript:alert(1)", LogoURL: "data:image/png;base64,xx"})
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(html, "javascript:") || strings.Contains(html, "data:image") {
		t.Errorf("unsafe URL rendered: %s", html)
	}
	if !strings.Contains(text, "Hi\nthere") {
		t.Errorf("text part: %q", text)
	}
}

func TestDeliverRespectsBudget(t *testing.T) {
	p := &fakeProvider{statuses: []int{500, 500, 500}}
	s, _, stop := newTestServer(t, p)
	defer stop()
	ctx, cancel := context.WithTimeout(context.Background(), 500*time.Millisecond)
	defer cancel()
	if _, attempts, err := s.deliver(ctx, message{}); err == nil || attempts != 1 {
		t.Errorf("expected a single attempt when the budget is short, got %d (%v)", attempts, err)
	}
}
