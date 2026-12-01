// Package slackapi implements a minimal Slack Web API client.
//
// Design rules:
//   - stdout はデータ、stderr は警告・エラー
//   - トークン実値は出力しない (ログ・エラーメッセージにも含めない)
//   - 429 は Retry-After に従ってリトライする
//   - トランスポート層 (ネットワーク/TLS) の復旧は行わない (AI/Skill 非依存)
//     失敗時は事実を報告して exit code 3 で終了する
package slackapi

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strconv"
	"time"
)

const (
	// Max429Retries is the number of retries allowed on HTTP 429.
	Max429Retries = 3
	// MaxRetryAfterSec caps a single Retry-After wait (seconds).
	MaxRetryAfterSec = 30
)

// Client calls the Slack Web API with a bearer token.
type Client struct {
	HTTP      *http.Client
	BaseURL   string
	Token     string
	TokenType string // bot | user | config | "" (rotate: no auth header)
}

// APIError is a Slack response with ok:false (or missing ok).
// Exit code mapping: 1.
type APIError struct {
	Method   string
	Err      string
	Response map[string]any
}

func (e *APIError) Error() string { return fmt.Sprintf("%s: %s", e.Method, e.Err) }

// TransportError covers network / TLS / timeout / non-200 HTTP / bad JSON body.
// Exit code mapping: 3. No automatic recovery is attempted except 429 retry.
type TransportError struct {
	Method string
	Detail string
}

func (e *TransportError) Error() string { return fmt.Sprintf("%s: %s", e.Method, e.Detail) }

func NewHTTPClient(timeout time.Duration) *http.Client {
	return &http.Client{Timeout: timeout}
}

// Call sends a POST (application/json) request and returns the parsed response.
func (c *Client) Call(ctx context.Context, method string, payload map[string]any) (map[string]any, error) {
	var body []byte
	if payload != nil {
		var err error
		body, err = json.Marshal(payload)
		if err != nil {
			return nil, &TransportError{Method: method, Detail: "marshal payload: " + err.Error()}
		}
	}

	var lastErr error
	for attempt := 0; attempt <= Max429Retries; attempt++ {
		req, err := http.NewRequestWithContext(ctx, http.MethodPost, c.BaseURL+"/"+method, bytes.NewReader(body))
		if err != nil {
			return nil, &TransportError{Method: method, Detail: "build request: " + err.Error()}
		}
		req.Header.Set("Content-Type", "application/json")
		if c.Token != "" {
			req.Header.Set("Authorization", "Bearer "+c.Token)
		}

		resp, err := c.HTTP.Do(req)
		if err != nil {
			// TLS / DNS / timeout / connection errors: report, do not recover.
			return nil, &TransportError{Method: method, Detail: "http: " + err.Error()}
		}

		raw, err := io.ReadAll(io.LimitReader(resp.Body, 8<<20))
		resp.Body.Close()
		if err != nil {
			return nil, &TransportError{Method: method, Detail: "read body: " + err.Error()}
		}

		if resp.StatusCode == http.StatusTooManyRequests {
			ra := resp.Header.Get("Retry-After")
			sec := 1
			if v, err := strconv.Atoi(ra); err == nil {
				sec = v
			}
			if sec > MaxRetryAfterSec {
				return nil, &TransportError{Method: method,
					Detail: fmt.Sprintf("rate limited (429), Retry-After %ds exceeds cap %ds", sec, MaxRetryAfterSec)}
			}
			lastErr = &TransportError{Method: method, Detail: fmt.Sprintf("rate limited (429), retry after %ds", sec)}
			if attempt < Max429Retries {
				select {
				case <-ctx.Done():
					return nil, &TransportError{Method: method, Detail: "canceled while waiting 429 retry: " + ctx.Err().Error()}
				case <-time.After(time.Duration(sec) * time.Second):
				}
				continue
			}
			return nil, lastErr
		}

		if resp.StatusCode != http.StatusOK {
			return nil, &TransportError{Method: method,
				Detail: fmt.Sprintf("HTTP %d: %s", resp.StatusCode, truncate(raw, 200))}
		}

		var out map[string]any
		if err := json.Unmarshal(raw, &out); err != nil {
			return nil, &TransportError{Method: method, Detail: "invalid JSON response: " + err.Error()}
		}
		if ok, _ := out["ok"].(bool); !ok {
			msg := "unknown error"
			if v, okv := out["error"].(string); okv && v != "" {
				msg = v
			}
			return nil, &APIError{Method: method, Err: msg, Response: out}
		}
		return out, nil
	}
	return nil, lastErr // unreachable
}

// PageInfo is a cursor-based pagination page result.
type PageInfo struct {
	Items    []any
	Next     string
	Response map[string]any
}

// CallPage calls a paginated method once with the given cursor.
func (c *Client) CallPage(ctx context.Context, method string, params map[string]any, cursor string) (*PageInfo, error) {
	p := map[string]any{}
	for k, v := range params {
		p[k] = v
	}
	if cursor != "" {
		p["cursor"] = cursor
	}
	resp, err := c.Call(ctx, method, p)
	if err != nil {
		return nil, err
	}
	page := &PageInfo{Response: resp}
	if v, ok := resp["response_metadata"].(map[string]any); ok {
		if nc, ok := v["next_cursor"].(string); ok {
			page.Next = nc
		}
	}
	if arr, ok := resp["channels"].([]any); ok {
		page.Items = arr
	} else if arr, ok := resp["members"].([]any); ok {
		page.Items = arr
	} else if arr, ok := resp["users"].([]any); ok {
		page.Items = arr
	}
	return page, nil
}

// CollectPages gathers all items across cursor pages, up to max (0 = no limit).
func (c *Client) CollectPages(ctx context.Context, method string, params map[string]any, max int) ([]any, error) {
	var items []any
	cursor := ""
	for p := 0; ; p++ {
		if p > 1000 {
			return nil, &TransportError{Method: method, Detail: "too many pages (cursor loop?)"}
		}
		page, err := c.CallPage(ctx, method, params, cursor)
		if err != nil {
			return nil, err
		}
		for _, it := range page.Items {
			items = append(items, it)
			if max > 0 && len(items) >= max {
				return items, nil
			}
		}
		if page.Next == "" {
			return items, nil
		}
		cursor = page.Next
	}
}

func truncate(b []byte, n int) string {
	s := string(b)
	if len(s) > n {
		return s[:n] + "..."
	}
	return s
}
