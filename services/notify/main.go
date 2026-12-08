// Command notify delivers ZITADEL emails through an HTTPS email API (Resend) for deployments
// that cannot use outbound SMTP (Railway Free, Trial and Hobby plans).
//
// ZITADEL's "HTTP" email provider posts a signed JSON message to POST /notify/email; this
// service verifies the ZITADEL-Signature, renders the email and sends it to the provider.
//
// Environment:
//
//	PORT                 listening port (default 8080)
//	ZITADEL_SIGNING_KEY  signing key shown by ZITADEL when the HTTP email provider is created
//	RESEND_API_KEY       Resend API key (send-only access is enough)
//	EMAIL_FROM           sender, e.g. "Identity <no-reply@auth.example.com>" (domain verified at Resend)
//	EMAIL_REPLY_TO       optional reply-to address
//	RESEND_API_URL       override for tests (default https://api.resend.com)
//
// With none of the first three variables set the service runs idle and answers 503:
// that is the normal state of a deployment that sends email over SMTP.
package main

import (
	"context"
	"errors"
	"log/slog"
	"net/http"
	"net/mail"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"
)

type config struct {
	Port, SigningKey, APIKey, APIURL, From, ReplyTo string
}

func (c config) enabled() bool { return c.SigningKey != "" }

func loadConfig(getenv func(string) string) (config, error) {
	c := config{
		Port:       firstNonEmpty(getenv("PORT"), "8080"),
		SigningKey: strings.TrimSpace(getenv("ZITADEL_SIGNING_KEY")),
		APIKey:     strings.TrimSpace(getenv("RESEND_API_KEY")),
		APIURL:     strings.TrimRight(firstNonEmpty(getenv("RESEND_API_URL"), "https://api.resend.com"), "/"),
		From:       strings.TrimSpace(getenv("EMAIL_FROM")),
		ReplyTo:    strings.TrimSpace(getenv("EMAIL_REPLY_TO")),
	}
	set := 0
	for _, v := range []string{c.SigningKey, c.APIKey, c.From} {
		if v != "" {
			set++
		}
	}
	if set != 0 && set != 3 {
		return c, errors.New("ZITADEL_SIGNING_KEY, RESEND_API_KEY and EMAIL_FROM must all be set (or none, to keep the service idle)")
	}
	for _, a := range []string{c.From, c.ReplyTo} {
		if a != "" {
			if _, err := mail.ParseAddress(a); err != nil {
				return c, errors.New("EMAIL_FROM / EMAIL_REPLY_TO must be valid addresses")
			}
		}
	}
	return c, nil
}

func main() {
	log := slog.New(slog.NewJSONHandler(os.Stdout, nil)).With("service", "notify")
	cfg, err := loadConfig(os.Getenv)
	if err != nil {
		log.Error("invalid configuration", "err", err.Error())
		os.Exit(1)
	}
	s := newServer(cfg, &resend{baseURL: cfg.APIURL, apiKey: cfg.APIKey, client: &http.Client{Timeout: deliveryBudget}}, log)
	srv := &http.Server{
		Addr:              ":" + cfg.Port,
		Handler:           s.routes(),
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       10 * time.Second,
		WriteTimeout:      10 * time.Second,
		IdleTimeout:       60 * time.Second,
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer stop()
	go func() {
		log.Info("listening", "port", cfg.Port, "emailConfigured", cfg.enabled())
		if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			log.Error("server failed", "err", err.Error())
			os.Exit(1)
		}
	}()
	<-ctx.Done()
	shutdown, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if err := srv.Shutdown(shutdown); err != nil {
		log.Error("shutdown failed", "err", err.Error())
		os.Exit(1)
	}
	log.Info("stopped")
}
