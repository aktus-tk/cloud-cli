package slackapi

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"syscall"
	"time"
)

// ConfigToken is an App Configuration Token pair (xoxe.xoxp- access token
// and xoxe- refresh token). Slack rotates them via tooling.tokens.rotate;
// the old refresh token may be invalidated, so both must be saved together.
type ConfigToken struct {
	Token        string `json:"token"`
	RefreshToken string `json:"refresh_token"`
	ExpiresAt    int64  `json:"expires_at"` // unix seconds; 0 = unknown
	RotatedAt    int64  `json:"rotated_at"` // unix seconds; 0 = never rotated here
}

// RotateMargin is how long before expiry we proactively rotate (seconds).
const RotateMargin = 300

// TokenStore loads/saves the config token file atomically (0600).
// Concurrent rotation is prevented with an flock on a sidecar lock file.
type TokenStore struct {
	Path string
}

func DefaultTokenStore() *TokenStore {
	return &TokenStore{Path: filepath.Join(configDir(), "config-token.json")}
}

func configDir() string {
	if v := os.Getenv("SLACKT_CONFIG_DIR"); v != "" {
		return v
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return "."
	}
	return filepath.Join(home, ".config", "slackt")
}

// Load returns the stored token. If the file is missing, falls back to
// SLACK_CONFIG_TOKEN / SLACK_CONFIG_REFRESH / SLACK_CONFIG_EXPIRES_AT env
// (in-memory only; rotation still persists to the file).
func (s *TokenStore) Load() (*ConfigToken, error) {
	if b, err := os.ReadFile(s.Path); err == nil {
		var t ConfigToken
		if err := json.Unmarshal(b, &t); err != nil {
			return nil, fmt.Errorf("config token file %s: invalid JSON: %w", s.Path, err)
		}
		return &t, nil
	} else if !os.IsNotExist(err) {
		return nil, fmt.Errorf("read config token file: %w", err)
	}

	tok := os.Getenv("SLACK_CONFIG_TOKEN")
	if tok == "" {
		return nil, fmt.Errorf("no app configuration token: create it in api.slack.com/apps (Your App Configuration Tokens) and set SLACK_CONFIG_TOKEN, or store it in %s", s.Path)
	}
	t := &ConfigToken{Token: tok, RefreshToken: os.Getenv("SLACK_CONFIG_REFRESH")}
	if v := os.Getenv("SLACK_CONFIG_EXPIRES_AT"); v != "" {
		if e, err := parseUnix(v); err == nil {
			t.ExpiresAt = e
		}
	}
	return t, nil
}

// Save atomically writes the token with 0600 permissions.
func (s *TokenStore) Save(t *ConfigToken) error {
	dir := filepath.Dir(s.Path)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return fmt.Errorf("create config dir: %w", err)
	}
	b, err := json.MarshalIndent(t, "", "  ")
	if err != nil {
		return err
	}
	tmp, err := os.CreateTemp(dir, ".config-token-*.tmp")
	if err != nil {
		return fmt.Errorf("create temp file: %w", err)
	}
	tmpName := tmp.Name()
	cleanup := func() {
		tmp.Close()
		os.Remove(tmpName)
	}
	if err := tmp.Chmod(0o600); err != nil {
		cleanup()
		return fmt.Errorf("chmod temp file: %w", err)
	}
	if _, err := tmp.Write(b); err != nil {
		cleanup()
		return fmt.Errorf("write temp file: %w", err)
	}
	if err := tmp.Sync(); err != nil {
		cleanup()
		return fmt.Errorf("sync temp file: %w", err)
	}
	if err := tmp.Close(); err != nil {
		os.Remove(tmpName)
		return fmt.Errorf("close temp file: %w", err)
	}
	if err := os.Rename(tmpName, s.Path); err != nil {
		os.Remove(tmpName)
		return fmt.Errorf("rename to %s: %w", s.Path, err)
	}
	return nil
}

// GetValid returns a token that is still valid, rotating via
// tooling.tokens.rotate when it is near expiry. Rotation is serialized with
// flock so concurrent instances do not consume each other's refresh token.
func (s *TokenStore) GetValid(ctx context.Context, c *Client, now time.Time) (*ConfigToken, error) {
	t, err := s.Load()
	if err != nil {
		return nil, err
	}
	if t.ExpiresAt != 0 && now.Unix() < t.ExpiresAt-RotateMargin {
		return t, nil
	}
	// Unknown expiry: try as-is; the API error will tell us more.
	if t.ExpiresAt == 0 {
		return t, nil
	}
	return s.Rotate(ctx, c, now)
}

// Rotate refreshes the token pair under flock and persists it atomically.
func (s *TokenStore) Rotate(ctx context.Context, c *Client, now time.Time) (*ConfigToken, error) {
	dir := filepath.Dir(s.Path)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, fmt.Errorf("create config dir: %w", err)
	}
	lockPath := s.Path + ".lock"
	lock, err := os.OpenFile(lockPath, os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return nil, fmt.Errorf("open lock file: %w", err)
	}
	defer lock.Close()
	if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX); err != nil {
		return nil, fmt.Errorf("flock %s: %w", lockPath, err)
	}
	defer syscall.Flock(int(lock.Fd()), syscall.LOCK_UN)

	// Another instance may have rotated while we waited for the lock.
	if t, err := s.Load(); err == nil && t.ExpiresAt != 0 && now.Unix() < t.ExpiresAt-RotateMargin {
		return t, nil
	}

	t, err := s.Load()
	if err != nil {
		return nil, err
	}
	if t.RefreshToken == "" {
		return nil, fmt.Errorf("no refresh token stored; regenerate the App Configuration Token in api.slack.com/apps (browser) and set SLACK_CONFIG_REFRESH or %s", s.Path)
	}

	rotateURL := c.BaseURL
	resp, err := c.Call(ctx, "tooling.tokens.rotate", map[string]any{"refresh_token": t.RefreshToken})
	if err != nil {
		if ae, ok := err.(*APIError); ok && (ae.Err == "invalid_refresh_token" || ae.Err == "invalid_auth") {
			return nil, fmt.Errorf("config token rotation failed (%s): the refresh token is no longer valid. Regenerate the App Configuration Token in api.slack.com/apps (browser) and update the store/env", ae.Err)
		}
		return nil, err
	}
	_ = rotateURL

	newTok, _ := resp["token"].(string)
	newRefresh, _ := resp["refresh_token"].(string)
	if newTok == "" {
		return nil, &TransportError{Method: "tooling.tokens.rotate", Detail: "response has no token field"}
	}
	if newRefresh == "" {
		// Keep the old refresh token if Slack did not return a new one.
		newRefresh = t.RefreshToken
	}
	nt := &ConfigToken{Token: newTok, RefreshToken: newRefresh, RotatedAt: now.Unix()}
	if e, ok := resp["exp"].(float64); ok {
		nt.ExpiresAt = int64(e)
	}
	if err := s.Save(nt); err != nil {
		return nil, fmt.Errorf("save rotated token: %w (new token was received but NOT persisted; rotation may be lost)", err)
	}
	return nt, nil
}

func parseUnix(v string) (int64, error) {
	var n int64
	_, err := fmt.Sscanf(v, "%d", &n)
	return n, err
}
