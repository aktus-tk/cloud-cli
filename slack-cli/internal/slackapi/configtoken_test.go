package slackapi

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestSaveAtomicPermissions(t *testing.T) {
	dir := t.TempDir()
	s := &TokenStore{Path: filepath.Join(dir, "config-token.json")}
	err := s.Save(&ConfigToken{Token: "xoxe.xoxp-abc", RefreshToken: "xoxe-ref", ExpiresAt: 123})
	if err != nil {
		t.Fatal(err)
	}
	fi, err := os.Stat(s.Path)
	if err != nil {
		t.Fatal(err)
	}
	if fi.Mode().Perm() != 0o600 {
		t.Errorf("perm = %v, want 0600", fi.Mode().Perm())
	}
	// no leftover temp files
	entries, _ := os.ReadDir(dir)
	if len(entries) != 1 {
		t.Errorf("dir entries = %d", len(entries))
	}
	var got ConfigToken
	b, _ := os.ReadFile(s.Path)
	json.Unmarshal(b, &got)
	if got.Token != "xoxe.xoxp-abc" || got.RefreshToken != "xoxe-ref" {
		t.Errorf("got = %+v", got)
	}
}

func TestRotateFlow(t *testing.T) {
	dir := t.TempDir()
	s := &TokenStore{Path: filepath.Join(dir, "config-token.json")}
	// near-expiry token triggers rotation
	if err := s.Save(&ConfigToken{Token: "xoxe.xoxp-old", RefreshToken: "xoxe-old-refresh", ExpiresAt: time.Now().Unix() - 10}); err != nil {
		t.Fatal(err)
	}

	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/tooling.tokens.rotate" {
			t.Errorf("path = %s", r.URL.Path)
		}
		if r.Header.Get("Authorization") != "" {
			t.Errorf("rotate must not send auth header")
		}
		var body map[string]any
		json.NewDecoder(r.Body).Decode(&body)
		if body["refresh_token"] != "xoxe-old-refresh" {
			t.Errorf("refresh_token = %v", body["refresh_token"])
		}
		w.Write([]byte(`{"ok":true,"token":"xoxe.xoxp-new","refresh_token":"xoxe-new-refresh","exp":` +
			jsonNum(time.Now().Add(12*time.Hour).Unix()) + `}`))
	}))
	defer ts.Close()
	c := &Client{HTTP: NewHTTPClient(5 * time.Second), BaseURL: ts.URL}

	got, err := s.Rotate(context.Background(), c, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	if got.Token != "xoxe.xoxp-new" || got.RefreshToken != "xoxe-new-refresh" {
		t.Errorf("rotated = %+v", got)
	}
	// persisted atomically with 0600
	fi, _ := os.Stat(s.Path)
	if fi.Mode().Perm() != 0o600 {
		t.Errorf("perm = %v", fi.Mode().Perm())
	}
	var stored ConfigToken
	b, _ := os.ReadFile(s.Path)
	json.Unmarshal(b, &stored)
	if stored.Token != "xoxe.xoxp-new" {
		t.Errorf("stored = %+v", stored)
	}
}

func TestRotateInvalidRefresh(t *testing.T) {
	dir := t.TempDir()
	s := &TokenStore{Path: filepath.Join(dir, "config-token.json")}
	s.Save(&ConfigToken{Token: "xoxe.xoxp-old", RefreshToken: "xoxe-dead", ExpiresAt: time.Now().Unix() - 10})
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Write([]byte(`{"ok":false,"error":"invalid_refresh_token"}`))
	}))
	defer ts.Close()
	c := &Client{HTTP: NewHTTPClient(5 * time.Second), BaseURL: ts.URL}
	_, err := s.Rotate(context.Background(), c, time.Now())
	if err == nil || !strings.Contains(err.Error(), "invalid_refresh_token") {
		t.Fatalf("err = %v", err)
	}
}

func TestLoadEnvFallback(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("SLACKT_CONFIG_DIR", dir)
	t.Setenv("SLACK_CONFIG_TOKEN", "xoxe.xoxp-env")
	t.Setenv("SLACK_CONFIG_REFRESH", "xoxe-env-ref")
	t.Setenv("SLACK_CONFIG_EXPIRES_AT", "9999999999")
	s := DefaultTokenStore()
	got, err := s.Load()
	if err != nil {
		t.Fatal(err)
	}
	if got.Token != "xoxe.xoxp-env" || got.ExpiresAt != 9999999999 {
		t.Errorf("got = %+v", got)
	}
}

func TestGetValidNoRotationWhenFresh(t *testing.T) {
	dir := t.TempDir()
	s := &TokenStore{Path: filepath.Join(dir, "config-token.json")}
	s.Save(&ConfigToken{Token: "xoxe.xoxp-fresh", ExpiresAt: time.Now().Add(6 * time.Hour).Unix()})
	c := &Client{HTTP: NewHTTPClient(time.Second), BaseURL: "http://127.0.0.1:1"} // 呼ばれたら失敗する
	got, err := s.GetValid(context.Background(), c, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	if got.Token != "xoxe.xoxp-fresh" {
		t.Errorf("got = %+v", got)
	}
}

func jsonNum(n int64) string {
	b, _ := json.Marshal(n)
	return string(b)
}
