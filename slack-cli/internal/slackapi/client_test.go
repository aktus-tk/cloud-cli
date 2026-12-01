package slackapi

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func newTestClient(t *testing.T, h http.HandlerFunc) (*Client, *httptest.Server) {
	t.Helper()
	ts := httptest.NewServer(h)
	t.Cleanup(ts.Close)
	return &Client{HTTP: NewHTTPClient(5 * time.Second), BaseURL: ts.URL, Token: "xoxb-test"}, ts
}

func TestCallOK(t *testing.T) {
	c, _ := newTestClient(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer xoxb-test" {
			t.Errorf("missing auth header")
		}
		if ct := r.Header.Get("Content-Type"); ct != "application/json" {
			t.Errorf("content-type = %q", ct)
		}
		var body map[string]any
		json.NewDecoder(r.Body).Decode(&body)
		if body["channel"] != "C123" {
			t.Errorf("payload = %v", body)
		}
		w.Header().Set("Content-Type", "application/json")
		w.Write([]byte(`{"ok":true,"channel":"C123","ts":"1"}`))
	})
	resp, err := c.Call(context.Background(), "chat.postMessage", map[string]any{"channel": "C123"})
	if err != nil {
		t.Fatal(err)
	}
	if resp["ts"] != "1" {
		t.Errorf("resp = %v", resp)
	}
}

func TestCallOkFalse(t *testing.T) {
	c, _ := newTestClient(t, func(w http.ResponseWriter, r *http.Request) {
		w.Write([]byte(`{"ok":false,"error":"channel_not_found"}`))
	})
	_, err := c.Call(context.Background(), "chat.postMessage", nil)
	ae, ok := err.(*APIError)
	if !ok {
		t.Fatalf("want APIError, got %T: %v", err, err)
	}
	if ae.Err != "channel_not_found" {
		t.Errorf("err = %q", ae.Err)
	}
}

func TestCallRetry429(t *testing.T) {
	n := 0
	c, _ := newTestClient(t, func(w http.ResponseWriter, r *http.Request) {
		n++
		if n == 1 {
			w.Header().Set("Retry-After", "0")
			w.WriteHeader(http.StatusTooManyRequests)
			return
		}
		w.Write([]byte(`{"ok":true}`))
	})
	resp, err := c.Call(context.Background(), "auth.test", nil)
	if err != nil {
		t.Fatal(err)
	}
	if resp["ok"] != true || n != 2 {
		t.Errorf("attempts = %d, resp = %v", n, resp)
	}
}

func TestCallHTTP500(t *testing.T) {
	c, _ := newTestClient(t, func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusInternalServerError)
		w.Write([]byte(`{"error":"boom"}`))
	})
	_, err := c.Call(context.Background(), "auth.test", nil)
	if _, ok := err.(*TransportError); !ok {
		t.Fatalf("want TransportError, got %T: %v", err, err)
	}
}

func TestCallTimeout(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		time.Sleep(300 * time.Millisecond)
		w.Write([]byte(`{"ok":true}`))
	}))
	defer ts.Close()
	c := &Client{HTTP: NewHTTPClient(50 * time.Millisecond), BaseURL: ts.URL, Token: "xoxb-test"}
	_, err := c.Call(context.Background(), "auth.test", nil)
	te, ok := err.(*TransportError)
	if !ok {
		t.Fatalf("want TransportError (timeout), got %T: %v", err, err)
	}
	if te.Detail == "" {
		t.Errorf("empty detail")
	}
}

func TestCollectPages(t *testing.T) {
	page := 0
	c, _ := newTestClient(t, func(w http.ResponseWriter, r *http.Request) {
		page++
		var body map[string]any
		json.NewDecoder(r.Body).Decode(&body)
		cur, _ := body["cursor"].(string)
		if page == 1 {
			if cur != "" {
				t.Errorf("page1 cursor = %q", cur)
			}
			w.Write([]byte(`{"ok":true,"channels":[{"id":"C1","name":"a"},{"id":"C2","name":"b"}],"response_metadata":{"next_cursor":"NEXT"}}`))
		} else {
			if cur != "NEXT" {
				t.Errorf("page2 cursor = %q", cur)
			}
			w.Write([]byte(`{"ok":true,"channels":[{"id":"C3","name":"c"}],"response_metadata":{"next_cursor":""}}`))
		}
	})
	items, err := c.CollectPages(context.Background(), "conversations.list", map[string]any{"limit": 200}, 0)
	if err != nil {
		t.Fatal(err)
	}
	if len(items) != 3 {
		t.Errorf("items = %d", len(items))
	}
}

func TestCollectPagesMax(t *testing.T) {
	c, _ := newTestClient(t, func(w http.ResponseWriter, r *http.Request) {
		w.Write([]byte(`{"ok":true,"users":[{"id":"U1"},{"id":"U2"},{"id":"U3"}],"response_metadata":{"next_cursor":""}}`))
	})
	items, err := c.CollectPages(context.Background(), "users.list", nil, 2)
	if err != nil {
		t.Fatal(err)
	}
	if len(items) != 2 {
		t.Errorf("items = %d", len(items))
	}
}
