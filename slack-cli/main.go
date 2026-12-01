// slackt は Slack Web API の薄いラッパー CLI (Go 実装)。
//
// stdout はデータ、stderr は警告・エラー。
// exit code: 0=成功, 1=API エラー (ok:false), 2=使い方・設定エラー, 3=ネットワーク等トランスポートエラー
//
// トークン実値は決して出力しない。
package main

import (
	"context"
	"encoding/csv"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"strconv"
	"strings"
	"text/tabwriter"
	"time"

	"slackt/internal/slackapi"
)

const version = "0.1.0"

// Globals は全サブコマンド共通のオプション。
type Globals struct {
	JSON      bool   // --json: 生レスポンス JSON をそのまま出力
	CSV       bool   // --csv: 表形式を CSV で出力
	Token     string // --token: トークンを直接指定 (実値は出力しない)
	TokenType string // --token-type: bot | user | config
	Timeout   time.Duration
	BaseURL   string // --api-url: テスト用エンドポイント上書き
}

func main() {
	os.Exit(run(os.Args[1:], os.Stdout, os.Stderr))
}

func run(args []string, out, errw io.Writer) int {
	g := Globals{Timeout: 30 * time.Second, TokenType: "bot"}
	rest := parseGlobals(args, &g)

	if len(rest) == 0 {
		usage(errw)
		return 2
	}
	group, sub := rest[0], ""
	rest = rest[1:]
	if len(rest) > 0 {
		sub = rest[0]
		rest = rest[1:]
	}
	if group == "help" || group == "--help" || group == "-h" {
		usage(out)
		return 0
	}
	if group == "version" || group == "--version" {
		fmt.Fprintln(out, "slackt "+version)
		return 0
	}

	if sub == "help" || sub == "--help" || sub == "-h" || sub == "" {
		if sub == "" {
			groupUsage(errw, group)
			return 2
		}
		groupUsage(out, group)
		return 0
	}

	ctx := context.Background()
	c := &CmdCtx{G: g, Out: out, Err: errw, Args: rest, Ctx: ctx}

	client, tok, err := newClient(&g)
	if err != nil {
		return c.fail(2, err)
	}
	c.Client = client
	c.Token = tok

	switch group {
	case "auth":
		return c.cmdAuth(sub)
	case "channels":
		return c.cmdChannels(sub)
	case "users":
		return c.cmdUsers(sub)
	case "apps":
		return c.cmdApps(sub)
	case "messages":
		return c.cmdMessages(sub)
	case "api":
		return c.cmdAPI(sub)
	default:
		fmt.Fprintf(errw, "slackt: unknown group: %s\n", group)
		usage(errw)
		return 2
	}
}

// CmdCtx carries per-invocation state to command implementations.
type CmdCtx struct {
	G      Globals
	Out    io.Writer
	Err    io.Writer
	Args   []string
	Ctx    context.Context
	Client *slackapi.Client
	Token  string
}

// newClient builds the API client and resolves the token for the requested
// type. For config tokens it loads/rotates via the token store.
func newClient(g *Globals) (*slackapi.Client, string, error) {
	base := g.BaseURL
	if base == "" {
		base = os.Getenv("SLACKT_API_URL")
	}
	if base == "" {
		base = "https://slack.com/api"
	}
	client := &slackapi.Client{HTTP: slackapi.NewHTTPClient(g.Timeout), BaseURL: base}

	if g.Token != "" {
		if err := checkTokenPrefix(g.Token, g.TokenType); err != nil {
			return nil, "", err
		}
		client.Token = g.Token
		return client, g.Token, nil
	}

	switch g.TokenType {
	case "bot":
		t := os.Getenv("SLACK_BOT_TOKEN")
		if t == "" {
			return nil, "", fmt.Errorf("no bot token: set SLACK_BOT_TOKEN or use --token")
		}
		client.Token = t
		return client, t, nil
	case "user":
		t := os.Getenv("SLACK_USER_TOKEN")
		if t == "" {
			return nil, "", fmt.Errorf("no user token: set SLACK_USER_TOKEN or use --token")
		}
		client.Token = t
		return client, t, nil
	case "config":
		store := slackapi.DefaultTokenStore()
		t, err := store.GetValid(context.Background(), client, time.Now())
		if err != nil {
			return nil, "", err
		}
		client.Token = t.Token
		return client, t.Token, nil
	default:
		return nil, "", fmt.Errorf("--token-type must be bot, user or config (got %q)", g.TokenType)
	}
}

func checkTokenPrefix(tok, typ string) error {
	switch typ {
	case "config":
		if !strings.HasPrefix(tok, "xoxe.") {
			return fmt.Errorf("config token must start with xoxe. (got a different prefix); Bot/App-Level tokens cannot call the Manifest API (not_allowed_token_type)")
		}
	case "bot":
		if !strings.HasPrefix(tok, "xoxb-") {
			return fmt.Errorf("bot token must start with xoxb-")
		}
	case "user":
		if !strings.HasPrefix(tok, "xoxp-") {
			return fmt.Errorf("user token must start with xoxp-")
		}
	}
	return nil
}

// parseGlobals extracts global flags from anywhere in args and returns the rest.
func parseGlobals(args []string, g *Globals) []string {
	var rest []string
	for i := 0; i < len(args); i++ {
		a := args[i]
		switch a {
		case "--json":
			g.JSON = true
		case "--csv":
			g.CSV = true
		case "--token":
			if i+1 < len(args) {
				i++
				g.Token = args[i]
			}
		case "--token-type":
			if i+1 < len(args) {
				i++
				g.TokenType = args[i]
			}
		case "--timeout":
			if i+1 < len(args) {
				i++
				if s, err := strconv.Atoi(args[i]); err == nil && s > 0 {
					g.Timeout = time.Duration(s) * time.Second
				}
			}
		case "--api-url":
			if i+1 < len(args) {
				i++
				g.BaseURL = args[i]
			}
		default:
			rest = append(rest, a)
		}
	}
	return rest
}

func (c *CmdCtx) fail(code int, err error) int {
	fmt.Fprintf(c.Err, "slackt: %s\n", err)
	return code
}

// failAPI prints an API/transport error with the proper exit code and returns it.
func (c *CmdCtx) failAPI(err error) int {
	switch e := err.(type) {
	case *slackapi.APIError:
		fmt.Fprintf(c.Err, "slackt: %s\n", err)
		if c.G.JSON && e.Response != nil {
			printJSON(c.Out, e.Response)
		}
		return 1
	case *slackapi.TransportError:
		// TLS / network / timeout の復旧はここでは行わない (AI/Skill 非依存)。
		fmt.Fprintf(c.Err, "slackt: transport error: %s\n", err)
		return 3
	default:
		fmt.Fprintf(c.Err, "slackt: %s\n", err)
		return 2
	}
}

// call runs one API call, mapping errors to exit codes, and prints the
// response (raw JSON if --json, otherwise the caller formats it).
func (c *CmdCtx) call(method string, payload map[string]any) (map[string]any, int) {
	resp, err := c.Client.Call(c.Ctx, method, payload)
	if err != nil {
		return nil, c.failAPI(err)
	}
	if c.G.JSON {
		printJSON(c.Out, resp)
	}
	return resp, 0
}

// ---- output helpers ----

func printJSON(w io.Writer, v any) {
	b, _ := json.MarshalIndent(v, "", "  ")
	fmt.Fprintln(w, string(b))
}

// printKV prints selected scalar fields as key<TAB>value lines.
func (c *CmdCtx) printKV(resp map[string]any, keys ...string) {
	for _, k := range keys {
		v, ok := resp[k]
		if !ok || v == nil {
			continue
		}
		switch t := v.(type) {
		case string, bool, float64, int64:
			fmt.Fprintf(c.Out, "%s\t%v\n", k, t)
		default:
			b, _ := json.Marshal(t)
			fmt.Fprintf(c.Out, "%s\t%s\n", k, string(b))
		}
	}
}

// printTable renders items as a table (tabwriter) or CSV.
func (c *CmdCtx) printTable(items []any, headers []string, row func(map[string]any) []string) {
	recs := [][]string{headers}
	for _, it := range items {
		m, ok := it.(map[string]any)
		if !ok {
			continue
		}
		recs = append(recs, row(m))
	}
	if c.G.CSV {
		w := csv.NewWriter(c.Out)
		w.WriteAll(recs)
		return
	}
	tw := tabwriter.NewWriter(c.Out, 2, 4, 2, ' ', 0)
	for _, r := range recs {
		fmt.Fprintln(tw, strings.Join(r, "\t"))
	}
	tw.Flush()
}

func itemString(m map[string]any, key string) string {
	if v, ok := m[key]; ok {
		return fmt.Sprintf("%v", v)
	}
	return ""
}

func itemBool(m map[string]any, key string) string {
	if v, ok := m[key].(bool); ok && v {
		return "true"
	}
	return "false"
}

func usage(w io.Writer) {
	fmt.Fprint(w, `slackt — Slack Web API の薄いラッパー CLI (cloud-cli)

Usage:
  slackt <group> <subcommand> [options] [args]

Groups:
  auth      トークン自己検証 (test) / Config Token 手動更新 (refresh)
  channels  チャンネル一覧・作成・メンバー一覧
  users     ユーザー一覧・詳細
  apps      App Manifest API (export / validate / create / update)
  messages  メッセージ送信・更新
  api       汎用 Web API 呼び出し

Common options:
  --json                  生レスポンス JSON をそのまま出力
  --csv                   表形式を CSV で出力 (list 系)
  --token TOKEN           トークンを直接指定 (実値は出力しない)
  --token-type TYPE       bot | user | config (既定: bot)
  --timeout SECONDS       HTTP タイムアウト (既定: 30)
  --api-url URL           API エンドポイント上書き (テスト用)

Tokens:
  Bot token   (xoxb-)   環境変数 SLACK_BOT_TOKEN
  User token  (xoxp-)   環境変数 SLACK_USER_TOKEN (--token-type user)
  Config token(xoxe.)    ~/.config/slackt/config-token.json (0600, 自動 rotate)
                         または環境変数 SLACK_CONFIG_TOKEN / SLACK_CONFIG_REFRESH

Exit codes:
  0 成功 / 1 API エラー (ok:false) / 2 使い方・設定エラー / 3 トランスポートエラー

Run "slackt <group> help" for group details.
`)
}

func groupUsage(w io.Writer, group string) {
	switch group {
	case "auth":
		fmt.Fprint(w, `Usage: slackt auth <subcommand>

  auth test     --token-type bot|user  トークンを検証 (team_id, user_id 等を表示; トークン実値は出力しない)
  auth refresh  Config Token を tooling.tokens.rotate で更新して保存
`)
	case "channels":
		fmt.Fprint(w, `Usage: slackt channels <subcommand>

  channels list [--csv] [-n MAX] [--types public_channel,private_channel]
  channels create NAME [--private] [--purpose TEXT]
  channels members CHANNEL [--csv]    (チャンネル名でも可。ID へ自動解決)
`)
	case "users":
		fmt.Fprint(w, `Usage: slackt users <subcommand>

  users list [--csv] [-n MAX]
  users get USER    (ユーザー名でも可。ID へ自動解決)
`)
	case "apps":
		fmt.Fprint(w, `Usage: slackt apps <subcommand>   (Config Token 必須: --token-type config / ~/.config/slackt/config-token.json)

  apps export  --app-id APP_ID                現在の manifest を取得
  apps validate --manifest FILE [--app-id ID] manifest を検証 (errors を表示)
  apps create  --manifest FILE                アプリ作成 (oauth_authorize_url を表示。承認は人間がブラウザで)
  apps update  --manifest FILE --app-id ID    manifest を適用

manifest は JSON で指定 (YAML は事前に変換すること)。
注意: apps.manifest.update の前に export + 差分確認を行うこと (slack-api Skill のルール)。
削除系 (apps.manifest.delete 等) は本 CLI では提供しない (破壊的操作・要ユーザー承認)。
`)
	case "messages":
		fmt.Fprint(w, `Usage: slackt messages <subcommand>

  messages send   --channel CH --text TEXT [--thread-ts TS]
  messages update --channel CH --ts TS --text TEXT
`)
	case "api":
		fmt.Fprint(w, `Usage: slackt api METHOD [key=value ...] [--data-json JSON]

  汎用 Web API 呼び出し (POST application/json)。
  key=value の value が JSON として解析できる場合はそのまま渡す。
  トークン種別は --token-type で指定 (既定: bot)。
`)
	default:
		fmt.Fprintf(w, "slackt: unknown group: %s\n", group)
	}
}
