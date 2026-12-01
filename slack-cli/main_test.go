package main

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func testServerJSON(t *testing.T, resp string) string {
	t.Helper()
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		w.Write([]byte(resp))
	}))
	t.Cleanup(ts.Close)
	return ts.URL
}

func TestRunAuthTestOK(t *testing.T) {
	url := testServerJSON(t, `{"ok":true,"team_id":"T1","team":"RHEMS","user_id":"U1","user":"ops","url":"https://rhems.slack.com/"}`)
	var out, errw strings.Builder
	code := run([]string{"auth", "test", "--api-url", url, "--token", "xoxb-t"}, &out, &errw)
	if code != 0 {
		t.Fatalf("code = %d, stderr = %s", code, errw.String())
	}
	if !strings.Contains(out.String(), "team_id\tT1") {
		t.Errorf("out = %s", out.String())
	}
	if strings.Contains(out.String()+errw.String(), "xoxb-t") {
		t.Errorf("token leaked: %s %s", out.String(), errw.String())
	}
}

func TestRunOkFalseExitCode1(t *testing.T) {
	url := testServerJSON(t, `{"ok":false,"error":"missing_scope"}`)
	var out, errw strings.Builder
	code := run([]string{"channels", "list", "--api-url", url, "--token", "xoxb-t"}, &out, &errw)
	if code != 1 {
		t.Errorf("code = %d, want 1", code)
	}
	if !strings.Contains(errw.String(), "missing_scope") {
		t.Errorf("stderr = %s", errw.String())
	}
}

func TestRunTransportErrorExitCode3(t *testing.T) {
	url := testServerJSON(t, `{"ok":true}`) // server closed right after
	var out, errw strings.Builder
	code := run([]string{"users", "list", "--api-url", "http://127.0.0.1:1", "--token", "xoxb-t", "--timeout", "1"}, &out, &errw)
	if code != 3 {
		t.Errorf("code = %d, want 3 (stderr=%s)", code, errw.String())
	}
	_ = url
}

func TestRunMissingTokenExitCode2(t *testing.T) {
	t.Setenv("SLACK_BOT_TOKEN", "")
	t.Setenv("SLACK_USER_TOKEN", "")
	var out, errw strings.Builder
	code := run([]string{"auth", "test"}, &out, &errw)
	if code != 2 {
		t.Errorf("code = %d, want 2", code)
	}
}

func TestRunGenericAPI(t *testing.T) {
	url := testServerJSON(t, `{"ok":true,"channel":"C1"}`)
	var out, errw strings.Builder
	code := run([]string{"api", "conversations.info", "channel=C1", "include_num_members=true", "--api-url", url, "--token", "xoxb-t"}, &out, &errw)
	if code != 0 {
		t.Fatalf("code = %d, stderr = %s", code, errw.String())
	}
	if !strings.Contains(out.String(), `"C1"`) {
		t.Errorf("out = %s", out.String())
	}
}

func TestRunHelp(t *testing.T) {
	var out, errw strings.Builder
	if code := run([]string{"help"}, &out, &errw); code != 0 {
		t.Errorf("code = %d", code)
	}
	if !strings.Contains(out.String(), "slackt") {
		t.Errorf("out = %s", out.String())
	}
}

func TestRunWrongTokenTypePrefix(t *testing.T) {
	var out, errw strings.Builder
	code := run([]string{"apps", "export", "--app-id", "A1", "--token-type", "config", "--token", "xoxb-nope"}, &out, &errw)
	if code != 2 {
		t.Errorf("code = %d, want 2", code)
	}
}
