package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"html"
	"html/template"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"strings"
)

// templateData mirrors internal/notification/templates/templateData.go (ZITADEL v4.21).
// Text is already translated and filled in by ZITADEL (it contains the code or link).
type templateData struct {
	Title           string `json:"title"`
	PreHeader       string `json:"preHeader"`
	Subject         string `json:"subject"`
	Greeting        string `json:"greeting"`
	Text            string `json:"text"`
	URL             string `json:"url"`
	ButtonText      string `json:"buttonText"`
	PrimaryColor    string `json:"primaryColor"`
	BackgroundColor string `json:"backgroundColor"`
	FontColor       string `json:"fontColor"`
	LogoURL         string `json:"logoUrl"`
	FontFamily      string `json:"fontFamily"`
	IncludeFooter   bool   `json:"includeFooter"`
	FooterText      string `json:"footerText"`
}

var (
	colorRe = regexp.MustCompile(`^#[0-9a-fA-F]{3,8}$`)
	fontRe  = regexp.MustCompile(`^[\w\s,'"-]{1,100}$`)
	tagRe   = regexp.MustCompile(`<[^>]*>`)
	// Message texts can be customized by organization administrators: like ZITADEL's
	// RestrictCustomHTML, only these tags survive, everything else is escaped.
	allowedTags = strings.NewReplacer(
		"&lt;br&gt;", "<br>", "&lt;br/&gt;", "<br>", "&lt;br /&gt;", "<br>",
		"&lt;p&gt;", "<p>", "&lt;/p&gt;", "</p>",
		"&lt;strong&gt;", "<strong>", "&lt;/strong&gt;", "</strong>",
		"&lt;b&gt;", "<b>", "&lt;/b&gt;", "</b>",
		"&lt;em&gt;", "<em>", "&lt;/em&gt;", "</em>",
		"&lt;i&gt;", "<i>", "&lt;/i&gt;", "</i>",
		"&lt;u&gt;", "<u>", "&lt;/u&gt;", "</u>",
	)
)

var emailTemplate = template.Must(template.New("email").Parse(`<!doctype html>
<html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>{{.Title}}</title></head>
<body style="margin:0;padding:0;background:{{.Background}};color:{{.FontColor}};font-family:{{.Font}}">
<div style="display:none;max-height:0;overflow:hidden">{{.PreHeader}}</div>
<table role="presentation" width="100%" cellpadding="0" cellspacing="0"><tr><td align="center" style="padding:24px">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:560px;background:#ffffff;border-radius:8px">
<tr><td style="padding:32px;font-size:15px;line-height:1.5">
{{if .LogoURL}}<p><img src="{{.LogoURL}}" alt="" height="40"></p>{{end}}
{{if .Title}}<h1 style="font-size:20px;margin:0 0 16px">{{.Title}}</h1>{{end}}
{{if .Greeting}}<p>{{.Greeting}}</p>{{end}}
<p>{{.Text}}</p>
{{if .URL}}<p style="margin:24px 0"><a href="{{.URL}}" style="background:{{.Primary}};color:#ffffff;padding:12px 20px;border-radius:6px;text-decoration:none;display:inline-block">{{.ButtonText}}</a></p>
<p style="font-size:12px;color:#666666;word-break:break-all">{{.URL}}</p>{{end}}
{{if .Footer}}<p style="font-size:12px;color:#666666">{{.Footer}}</p>{{end}}
</td></tr></table></td></tr></table></body></html>`))

func render(d templateData) (htmlBody, textBody string, err error) {
	link := safeURL(d.URL)
	view := map[string]any{
		"Title": d.Title, "PreHeader": d.PreHeader, "Greeting": d.Greeting,
		"Text":       template.HTML(allowedTags.Replace(template.HTMLEscapeString(d.Text))),
		"URL":        link,
		"ButtonText": firstNonEmpty(d.ButtonText, "Open"),
		"LogoURL":    safeURL(d.LogoURL),
		"Primary":    orDefault(d.PrimaryColor, colorRe, "#5469d4"),
		"Background": orDefault(d.BackgroundColor, colorRe, "#fafafa"),
		"FontColor":  orDefault(d.FontColor, colorRe, "#000000"),
		"Font":       orDefault(d.FontFamily, fontRe, "Arial, sans-serif"),
		"Footer":     map[bool]string{true: d.FooterText}[d.IncludeFooter],
	}
	var b bytes.Buffer
	if err := emailTemplate.Execute(&b, view); err != nil {
		return "", "", err
	}
	text := strings.TrimSpace(d.Greeting + "\n\n" + html.UnescapeString(tagRe.ReplaceAllString(strings.ReplaceAll(d.Text, "<br>", "\n"), "")))
	if link != "" {
		text += "\n\n" + firstNonEmpty(d.ButtonText, "Open") + ": " + link
	}
	return b.String(), text, nil
}

// safeURL keeps only absolute http(s) links; html/template escapes them further.
func safeURL(raw string) string {
	u, err := url.Parse(strings.TrimSpace(raw))
	if err != nil || (u.Scheme != "https" && u.Scheme != "http") || u.Host == "" {
		return ""
	}
	return u.String()
}

func orDefault(v string, re *regexp.Regexp, def string) string {
	if re.MatchString(v) {
		return v
	}
	return def
}

type message struct {
	From, ReplyTo, To, Subject, HTML, Text string
	IdempotencyKey                         string
}

// sender delivers a message through one provider. Add a provider by implementing it.
type sender interface {
	Send(ctx context.Context, m message) (providerMessageID string, err error)
}

type providerError struct {
	Status int
	Name   string
}

func (e *providerError) Error() string {
	return fmt.Sprintf("provider returned %d %s", e.Status, e.Name)
}

// retryable: rate limits and server errors may succeed later; other 4xx never will.
func (e *providerError) retryable() bool {
	return e.Status == http.StatusTooManyRequests || e.Status >= 500
}

// resend implements sender with https://resend.com/docs/api-reference/emails/send-email.
type resend struct {
	baseURL, apiKey string
	client          *http.Client
}

func (r *resend) Send(ctx context.Context, m message) (string, error) {
	body := map[string]any{"from": m.From, "to": []string{m.To}, "subject": m.Subject, "html": m.HTML, "text": m.Text}
	if m.ReplyTo != "" {
		body["reply_to"] = m.ReplyTo
	}
	buf, err := json.Marshal(body)
	if err != nil {
		return "", err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, r.baseURL+"/emails", bytes.NewReader(buf))
	if err != nil {
		return "", err
	}
	req.Header.Set("Authorization", "Bearer "+r.apiKey)
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Idempotency-Key", m.IdempotencyKey)
	req.Header.Set("User-Agent", "idp-zitadel-notify")
	resp, err := r.client.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	var out struct {
		ID   string `json:"id"`
		Name string `json:"name"` // error type, e.g. validation_error; the message may contain addresses
	}
	_ = json.NewDecoder(io.LimitReader(resp.Body, 64<<10)).Decode(&out)
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return "", &providerError{Status: resp.StatusCode, Name: out.Name}
	}
	return out.ID, nil
}
