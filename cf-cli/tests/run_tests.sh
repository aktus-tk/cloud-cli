#!/usr/bin/env bash
# cft の fixture テスト。
# stub cf (tests/stub/cf) を PATH に置き、公式 cf の JSON を fixture として再現する。
set -e

cd "$(dirname "$0")"
ROOT="$(dirname "$PWD")"

STUB_DIR="$PWD/stub"
FIXTURES="$PWD/fixtures"

fail=0
pass=0

check() {
  local desc=$1 expected=$2 actual=$3
  if [[ "$actual" == *"$expected"* ]]; then
    pass=$((pass+1))
    echo "ok: $desc"
  else
    fail=$((fail+1))
    echo "FAIL: $desc"
    echo "  expected to contain: $expected"
    echo "  actual: $actual"
  fi
}

run() {
  ( set +e; export CLOUD_CLI_CURL="$STUB_DIR/curl" CLOUDFLARE_API_TOKEN=test-token \
      CFT_CACHE_DIR="$PWD/tmp-cache"; PATH="$STUB_DIR:$PATH" "$ROOT/bin/cft" "$@" ) 2>&1
  return 0
}

rm -rf "$PWD/tmp-cache"

# tunnel list
out=$(run tunnel list)
check "tunnel list header"   $'Name\tID\tStatus' "$out"
check "tunnel list row"      "prod-tunnel" "$out"

# tunnel list --json
out=$(run tunnel list --json)
check "tunnel list json"     '"prod-tunnel"' "$out"

# tunnel show by name
out=$(run tunnel show prod-tunnel)
check "tunnel show status"   "Status:    healthy" "$out"
check "tunnel show colo"     "nrt01" "$out"

# tunnel show by UUID
out=$(run tunnel show ffffffff-1111-2222-3333-444444444444)
check "tunnel show by uuid"  "Name:      prod-tunnel" "$out"

# tunnel show: unknown name
out=$(run tunnel show no-such-tunnel)
check "tunnel show unknown"  "no tunnel: no-such-tunnel" "$out"

# tunnel status
out=$(run tunnel status prod-tunnel)
check "tunnel status"        "Status:    healthy" "$out"

# tunnel --debug (dry-run, stub を実行しない)
out=$(CLOUD_CLI_CF_BIN=cf PATH="$STUB_DIR:$PATH" CLOUD_CLI_DEBUG=1 "$ROOT/bin/cft" tunnel list 2>&1)
check "tunnel list debug"    "cf tunnels list" "$out"
if [[ "$out" == *"prod-tunnel"* ]]; then
  fail=$((fail+1)); echo "FAIL: --debug should not execute cf"
else
  pass=$((pass+1)); echo "ok: --debug dry-run"
fi

# route list
out=$(run route list)
check "route list row"       "10.0.0.0/8" "$out"

# gateway list
out=$(run gateway list)
check "gateway list row"     "block-social" "$out"

# gateway list dns (filter)
out=$(run gateway list dns)
check "gateway dns filter"   "force-safe-search" "$out"
check "gateway traffic col"  'dns.fqdn in {"social.example.com"}' "$out"
if [[ "$out" == *"block-social"* ]]; then
  fail=$((fail+1)); echo "FAIL: gateway list dns should filter to dns rules"
else
  pass=$((pass+1)); echo "ok: gateway dns filter excludes http rules"
fi

# gateway list --json
out=$(run gateway list --json)
check "gateway json"         '"block-social"' "$out"

# gateway dns list (security categories: API fixture, subcategories あり)
out=$(run gateway dns list)
check "gateway dns policy block header" "[4] block-security-cats" "$out"
check "gateway dns action upper"         "Action: BLOCK" "$out"
check "gateway dns scope identity"       "Scope: admin@example.com" "$out"
check "gateway dns categories header"    "Security Categories (3):" "$out"
check "gateway dns category line"   "117  Malware" "$out"  # shellcheck disable=SC2016
check "gateway dns unknown id"      "999  Unknown" "$out"
check "gateway dns traffic line"    "Traffic: any(dns.security_category[*] in {117 131 999})" "$out"
check "gateway dns filters line"    "Filters: dns" "$out"
check "gateway dns id line"         "ID: rule-4" "$out"

# identity 空（実環境の expression）でも空欄にならず、全 ID が名称付きで出る
check "gateway dns real expr policy"   "[100] Block security threats" "$out"
check "gateway dns real expr scope"    "Scope: All users" "$out"
check "gateway dns real expr count"    "Security Categories (12):" "$out"
for pair in "117  Malware" "131  Phishing" "80   Command and Control & Botnet" \
            "175  DNS Tunneling" "176  Domain Generation Algorithm" \
            "178  Brand Embedding" "83   Cryptomining" "151  Spam" \
            "153  Spyware" "187  Compromised Domain" \
            "188  Potentially unwanted software" "191  Scam"; do
  check "gateway dns 12ids: $pair" "    $pair" "$out"
done
check "gateway dns real expr traffic"  "Traffic: any(dns.security_category[*] in {117 131 80 175 176 178 83 151 153 187 188 191})" "$out"
check "gateway dns real expr id"       "ID: 2f1253d2-8a81-498c-92ec-045686cb256d" "$out"

# キャッシュが書かれている
if [[ -s "$PWD/tmp-cache/gateway_categories.json" ]]; then
  pass=$((pass+1)); echo "ok: gateway categories cache written"
else
  fail=$((fail+1)); echo "FAIL: gateway categories cache written"
fi

# API 失敗でもキャッシュを使い一覧は失敗しない
out=$(CFT_TEST_CATEGORIES=fail run gateway dns list)
check "gateway dns cache on api error" "117  Malware" "$out"
check "gateway dns cache on api error (unknown)" "999  Unknown" "$out"

# キャッシュなし + API 失敗 → 静的 fallback（ドキュメント由来）で全 ID が名称付き
rm -rf "$PWD/tmp-cache"
out=$(CFT_TEST_CATEGORIES=fail run gateway dns list)
check "gateway dns fallback names" "131  Phishing" "$out"
check "gateway dns fallback tunneling" "175  DNS Tunneling" "$out"

# subcategories なしの API レスポンスでも、fallback マージにより名称が埋まる
rm -rf "$PWD/tmp-cache"
out=$(CFT_TEST_CATEGORIES=nosub run gateway dns list)
check "gateway dns nosub merged" "117  Malware" "$out"
check "gateway dns nosub unknown only" "999  Unknown" "$out"

# 逆順 (dns list) も受け付ける
rm -rf "$PWD/tmp-cache"
out=$(run gateway dns ls)
check "gateway dns reversed order" "Malware" "$out"

# gateway logs (GraphQL Analytics API)
out=$(run gateway logs http)
check "gateway logs header"   $'Time\tUser\tAction\tTarget\tStatus' "$out"
check "gateway logs block"    "grok.com/api" "$out"
check "gateway logs action"   "block" "$out"

out=$(run gateway logs http --json)
check "gateway logs json"     'grok.com/api' "$out"

out=$(CLOUD_CLI_CF_BIN=cf CLOUD_CLI_CURL="$STUB_DIR/curl" CLOUDFLARE_API_TOKEN=test-token PATH="$STUB_DIR:$PATH" CLOUD_CLI_DEBUG=1 "$ROOT/bin/cft" gateway logs http --action block 2>&1 || true)
check "gateway logs debug"    "POST https://api.cloudflare.com/client/v4/graphql" "$out"
check "gateway logs debug body" "gatewayL7RequestsAdaptiveGroups" "$out"

# gateway sessions (cft logs sessions に委譲)
out=$(run gateway sessions --close-reason CLIENT_TLS_ERROR)
check "gateway sessions header" $'Time\tUser\tDevice\tSNI' "$out"
check "gateway sessions row"    "api2.cursor.sh" "$out"
check "gateway sessions reason" "CLIENT_TLS_ERROR" "$out"

# gateway tls-errors: TLS 関連の切断理由のみ (旧実装の不具合修正)
out=$(run gateway tls-errors)
check "gateway tls-errors note"   "--tls-errors" "$out"
check "gateway tls-errors row"    "api2.cursor.sh" "$out"
if [[ "$out" == *"example.com"* && "$out" != *'"sni": "example.com"'* ]]; then
  :
fi
if [[ "$out" == *"CLIENT_CLOSED"* ]]; then
  fail=$((fail+1)); echo "FAIL: tls-errors should exclude CLIENT_CLOSED"
else
  pass=$((pass+1)); echo "ok: tls-errors excludes non-TLS close reason"
fi

# gateway logs: 逆順 (http logs) も受け付ける
out=$(run gateway http logs)
check "gateway logs reversed order" "grok.com/api" "$out"

# application list
out=$(run application list)
check "application list row"  "redmine" "$out"

# application logs (REST via stub curl)
out=$(run application logs)
check "application logs header" $'Time\tUser\tApp\tAction\tAllowed\tIP' "$out"
check "application logs row"  "redmine" "$out"
out=$(CLOUD_CLI_CURL="$STUB_DIR/curl" CLOUDFLARE_API_TOKEN=test-token CLOUDFLARE_ACCOUNT_ID=acct-1 \
  CLOUD_CLI_DEBUG=1 PATH="$STUB_DIR:$PATH" "$ROOT/bin/cft" application logs 2>&1)
check "application logs debug" "GET https://api.cloudflare.com/client/v4/accounts/acct-1/access/logs/access_requests?limit=50" "$out"

# device list
out=$(run device list)
check "device list row"      "macbook-pro" "$out"

# user list
out=$(run user list)
check "user list row"        "user@example.com" "$out"

# raw delegation
out=$(run raw --help)
check "raw delegation"       "The Cloudflare CLI" "$out"

# api: REST 直接呼び出し (GET)
out=$(run api accounts/acct-1/gateway/categories)
check "api get categories"   '"Security threats"' "$out"

# api: POST (Logs Explorer SQL)
out=$(run api -X POST accounts/acct-1/logs/explorer/query/sql --type text/plain --body "SELECT 1")
check "api post sql"         '"malware.example.com"' "$out"

# api: token なし
out=$( ( set +e; unset CLOUDFLARE_API_TOKEN; export CLOUD_CLI_CURL="$STUB_DIR/curl" \
    CFT_CACHE_DIR="$PWD/tmp-cache"; PATH="$STUB_DIR:$PATH" "$ROOT/bin/cft" api accounts ) 2>&1 || true )
check "api requires token"   "CLOUDFLARE_API_TOKEN is required" "$out"

# ---------------------------------------------------------------------------
# cft logs (Log Explorer SQL)
# ---------------------------------------------------------------------------

# logs datasets list
out=$(run logs datasets list)
check "logs datasets list header"  $'Dataset\tDatasetID' "$out"
check "logs datasets list row"     "gateway_dns" "$out"
check "logs datasets list enabled" "01a21c6d0f6771e3961166965d2fcb05" "$out"

out=$(run logs datasets list --json)
check "logs datasets list json" '"deletion_protection":true' "$out"

# logs datasets available (configured / unsupported / not_enabled の区別)
out=$(run logs datasets available)
check "logs available configured"   'gateway_dns                  datetime           9   configured' "$out"
check "logs available unsupported"  'unsupported' "$out"
check "logs available not_enabled"  'not_enabled' "$out"

# logs datasets show
out=$(run logs datasets show gateway_dns)
check "logs datasets show state"  "State:              configured" "$out"
check "logs datasets show id"     "Dataset ID:         01a21c6d0f6771e3961166965d2fcb05" "$out"
check "logs datasets show time"   "TimeField:          datetime" "$out"

out=$(run logs datasets show http_requests)
check "logs datasets show unsupported" "State:              unsupported" "$out"
check "logs datasets show note"        "unsupported dataset" "$out"

out=$(run logs datasets show nosuch || true)
check "logs datasets show unknown" "unknown dataset: nosuch" "$out"

# logs fields
out=$(run logs fields gateway_dns)
check "logs fields queryname"   "queryname" "$out"
check "logs fields resolver"    "resolverdecision" "$out"
check "logs fields note"        "Logpush" "$out"

# logs query (汎用検索)
out=$(run logs query gateway_dns --limit 5)
check "logs query header"    $'Time\tUser\tDevice\tApp' "$out"
check "logs query row"       "malware.example.com" "$out"

out=$(run logs query gateway_dns --json)
check "logs query json" '"queryname":"malware.example.com"' "$out"

out=$(run logs query gateway_dns --csv)
check "logs query csv" '"malware.example.com"' "$out"

# logs query: unknown dataset / unsupported dataset
out=$(run logs query nosuch_dataset || true)
check "logs query unknown dataset" "unknown dataset: nosuch_dataset" "$out"

out=$(run logs query http_requests || true)
check "logs query unsupported" "not entitled for Log Explorer" "$out"

# logs query: 未知フィールドの拒否
out=$(run logs query gateway_dns --filter nosuchfield=1 || true)
check "logs query unknown field" "has no field 'nosuchfield'" "$out"

# logs query: 数値検証
out=$(run logs query gateway_dns --hours abc || true)
check "logs query bad hours" "--hours requires a non-negative integer" "$out"

# logs gateway
out=$(run logs gateway dns)
check "logs gateway dns header" $'Time\tUser\tDevice\tApp\tQuery' "$out"
check "logs gateway dns row"    "malware.example.com" "$out"
check "logs gateway dns policy" "block-security" "$out"

out=$(run logs gateway http --action block)
check "logs gateway http filter" "block" "$out"

# logs sessions
out=$(run logs sessions)
check "logs sessions header" $'Time\tUser\tDevice\tSNI\tOrigin IP\tCloseReason' "$out"
check "logs sessions row"    "api2.cursor.sh" "$out"

# logs sessions --tls-errors (CLIENT_CLOSED を除外)
out=$(run logs sessions --tls-errors)
check "logs sessions tls row" "api2.cursor.sh" "$out"
if [[ "$out" == *"CLIENT_CLOSED"* ]]; then
  fail=$((fail+1)); echo "FAIL: logs sessions --tls-errors should exclude CLIENT_CLOSED"
else
  pass=$((pass+1)); echo "ok: logs sessions tls-errors filter"
fi

# logs sessions --summary (母数はエラー絞り込み前の全セッション)
out=$(run logs sessions --summary)
check "logs summary header"  $'Device\tSNI\tTotal\tTLSErrors\tErrorRate%' "$out"
check "logs summary row"     'macbook-pro  api2.cursor.sh  2  2  100' "$out"
check "logs summary ok row"  'macbook-pro  example.com     1  0  0' "$out"

out=$(run logs sessions --summary --min-error-rate 50)
if [[ "$out" == *"example.com"* ]]; then
  fail=$((fail+1)); echo "FAIL: --min-error-rate 50 should exclude 0% group"
else
  pass=$((pass+1)); echo "ok: --min-error-rate filter"
fi

# --summary は SQL GROUP BY (サーバ側集計) を使う
out=$(CLOUD_CLI_CF_BIN=cf CLOUD_CLI_CURL="$STUB_DIR/curl" CLOUDFLARE_API_TOKEN=test-token PATH="$STUB_DIR:$PATH" CLOUD_CLI_DEBUG=1 "$ROOT/bin/cft" logs sessions --summary --hours 48 2>&1 || true)
check "logs summary sql group by" "GROUP BY devicename" "$out"

# --tls-errors は SQL 側で LIKE '%TLS%' により LIMIT 前に絞り込む
out=$(CLOUD_CLI_CF_BIN=cf CLOUD_CLI_CURL="$STUB_DIR/curl" CLOUDFLARE_API_TOKEN=test-token PATH="$STUB_DIR:$PATH" CLOUD_CLI_DEBUG=1 "$ROOT/bin/cft" logs sessions --tls-errors --hours 48 2>&1 || true)
check "logs tls-errors sql like" "connectionclosereason LIKE" "$out"

# graphql dns の --action は決め打ちせず SQL の判定フィールドへ誘導する
out=$(run analytics gateway dns --action block || true)
check "analytics dns action guidance" "use the Log Explorer decision field instead" "$out"
check "analytics dns action hint" "cft logs gateway dns --filter resolverdecision=" "$out"

out=$(run gateway logs dns --action block || true)
check "gateway logs dns action guidance" "use the Log Explorer decision field instead" "$out"

# logs sessions --json / --detail
out=$(run logs sessions --json)
check "logs sessions json" '"sessionid": "sess-1"' "$out"

out=$(run logs sessions --detail --limit 1)
check "logs sessions detail col"  "Session ID" "$out"
check "logs sessions detail cert" "Cert Issuer" "$out"

# logs sessions --user / --device
out=$(run logs sessions --user user@example.com --limit 1)
check "logs sessions user filter" "api2.cursor.sh" "$out"

# logs access
out=$(run logs access)
check "logs access header" $'Time\tUser\tApp\tAction\tAllowed' "$out"
check "logs access row"    "redmine.example.com" "$out"

# logs device posture
out=$(run logs device posture)
check "logs device posture header" $'Time\tUser\tDevice\tCheck' "$out"
check "logs device posture row"    "disk-encryption" "$out"

# logs warp toggle
out=$(run logs warp toggle)
check "logs warp toggle header" $'Time\tUser\tHostname\tToggled' "$out"
check "logs warp toggle row"    "macbook-pro" "$out"

# logs dex device
out=$(run logs dex device)
check "logs dex device header" $'Time\tPlatform\tStatus' "$out"
check "logs dex device row"    "darwin" "$out"

# logs dex device --user は非対応 (明示エラー)
out=$(run logs dex device --user user@example.com || true)
check "logs dex user unsupported" "--user is not supported" "$out"

# logs audit (v2 既定 / --legacy)
out=$(run logs audit)
check "logs audit header"  $'Time\tActor\tActor Type\tAction\tResult\tProduct' "$out"
check "logs audit row"     "access_application_update" "$out"

out=$(run logs audit --legacy)
check "logs audit legacy note" "audit_logs_v2 (既定)" "$out"

# logs audit: unknown option
out=$(run logs audit --nosuch || true)
check "logs audit unknown opt" "unknown option: --nosuch" "$out"

# ---------------------------------------------------------------------------
# cft analytics (GraphQL 集計)
# ---------------------------------------------------------------------------

out=$(run analytics gateway http)
check "analytics http header" $'Time\tUser\tAction\tTarget\tStatus\tCount' "$out"
check "analytics http row"    "grok.com/api" "$out"
check "analytics count col"   "1" "$out"

out=$(run analytics gateway dns)
check "analytics dns header" $'Time\tUser\tAction\tTarget\tDecision' "$out"

out=$(run analytics gateway http --json)
check "analytics json" '"count":1' "$out"

out=$(run analytics gateway nosuch || true)
check "analytics unknown dataset" "unknown gateway dataset: nosuch" "$out"

out=$(run analytics bogus || true)
check "analytics unknown command" "unknown analytics command: bogus" "$out"

# logs help
out=$(run logs help)
check "logs help" "cft logs <command>" "$out"

# ---------------------------------------------------------------------------
# cft d1 (D1 REST API)
# ---------------------------------------------------------------------------

out=$(run d1 list)
check "d1 list header"  $'Name\tUUID' "$out"
check "d1 list row"     "logs-db" "$out"

out=$(run d1 info logs-db)
check "d1 info name"   "Name:        logs-db" "$out"
check "d1 info tables" "Num Tables:  2" "$out"

out=$(run d1 tables logs-db)
check "d1 tables header" $'Table' "$out"
check "d1 tables row"    "gateway_sessions" "$out"

out=$(run d1 schema logs-db gateway_sessions)
check "d1 schema header" $'Column\tType' "$out"
check "d1 schema row"    "sessionid" "$out"
# 読み取り系 SQL はそのまま実行
out=$(run d1 query logs-db "SELECT count(*) FROM gateway_sessions")
check "d1 query select" "sess-1" "$out"

# 書き込み系 SQL は --write 無しで拒否
out=$(run d1 query logs-db "DELETE FROM gateway_sessions" || true)
check "d1 query refuses write" "refusing non-read-only SQL without --write" "$out"

# --write 付きなら実行 (stub が changes を返す)
out=$(run d1 query logs-db "DELETE FROM gateway_sessions WHERE sessionstarttime < 'x'" --write)
check "d1 query write ok" "ok (changes: 3)" "$out"

# --debug: dry-run (実 API を呼ばない)
out=$(CLOUD_CLI_CURL="$STUB_DIR/curl" CLOUDFLARE_API_TOKEN=test-token PATH="$STUB_DIR:$PATH" \
  CLOUD_CLI_DEBUG=1 CFT_CACHE_DIR="$PWD/tmp-cache" "$ROOT/bin/cft" d1 query logs-db "SELECT 1" 2>&1)
check "d1 debug dry-run" "POST https://api.cloudflare.com/client/v4/accounts/acct-1/d1/database/" "$out"
if [[ "$out" == *"sess-1"* ]]; then
  fail=$((fail+1)); echo "FAIL: d1 --debug should not execute query"
else
  pass=$((pass+1)); echo "ok: d1 --debug dry-run"
fi

# データベース未指定は明示エラー (ハードコード禁止)
out=$(run d1 query "SELECT 1" || true)
check "d1 no db specified" "usage: cft d1 query NAME" "$out"

# tables / schema は PRAGMA を主経路にする (GET /tables は一部アカウントで
# Route not found のため)。debug 表示で確認
out=$(CLOUD_CLI_CURL="$STUB_DIR/curl" CLOUDFLARE_API_TOKEN=test-token PATH="$STUB_DIR:$PATH" \
  CLOUD_CLI_DEBUG=1 CFT_CACHE_DIR="$PWD/tmp-cache" "$ROOT/bin/cft" d1 tables logs-db 2>&1)
check "d1 tables debug pragma" "PRAGMA table_list" "$out"

out=$(CLOUD_CLI_CURL="$STUB_DIR/curl" CLOUDFLARE_API_TOKEN=test-token PATH="$STUB_DIR:$PATH" \
  CLOUD_CLI_DEBUG=1 CFT_CACHE_DIR="$PWD/tmp-cache" "$ROOT/bin/cft" d1 schema logs-db gateway_sessions 2>&1)
check "d1 schema debug pragma" "PRAGMA table_info" "$out"

# 存在しないテーブルは空でなく明示メッセージ
out=$(run d1 schema logs-db no_such_table)
check "d1 schema no table" "no table or no columns: no_such_table" "$out"

# ---------------------------------------------------------------------------
# gateway sessions export / import (Log Explorer → D1) / purge
# ---------------------------------------------------------------------------

out=$(run gateway sessions export)
check "sessions export json" '"sessionid"' "$out"

out=$(run gateway sessions import --database logs-db)
check "sessions import summary" "imported" "$out"
check "sessions import watermark" "watermark:" "$out"

# データベース未指定は明示エラー
out=$(run gateway sessions import || true)
check "sessions import requires db" "--database NAME" "$out"

# purge は既定 dry-run (DELETE 文表示のみ)
out=$(run gateway sessions purge --database logs-db --older-than-days 90)
check "sessions purge dry-run" "DELETE FROM gateway_sessions" "$out"
check "sessions purge hint"    "--write" "$out"

# purge --write で実行
out=$(run gateway sessions purge --database logs-db --older-than-days 90 --write)
check "sessions purge write" "ok (changes: 3)" "$out"

# ---------------------------------------------------------------------------
# gateway tls-errors --db (D1 蓄積ログの集計)
# ---------------------------------------------------------------------------

out=$(run gateway tls-errors --db logs-db)
check "tls db header"    $'Device\tUser\tSNI\tTotal\tTLSErrors' "$out"
check "tls db row"       "api2.cursor.sh" "$out"
check "tls db rate col"  "ErrorRate%" "$out"

out=$(run gateway tls-errors --db logs-db --summary)
check "tls db summary day col" $'Day' "$out"

out=$(run gateway tls-errors --db logs-db --json)
check "tls db json" '"tls_errors": 4' "$out"

# --db 未指定は従来どおり Log Explorer 直照会に委譲
out=$(run gateway tls-errors)
check "tls legacy delegate" "cft logs sessions --tls-errors" "$out"

# ---------------------------------------------------------------------------
# tokens (API Token 棚卸し・参照系のみ)
# ---------------------------------------------------------------------------

out=$(run tokens list)
check "tokens list header"  $'Name\tID\tStatus\tPermissions\tLastUsed\tCreated\tExpires' "$out"
check "tokens list row"     "zt-readonly" "$out"
check "tokens list status"  "expired" "$out"
check "tokens list perm"    "Account Analytics Read" "$out"
check "tokens list no-exp"  "-" "$out"
if [[ "$out" == *"value"* || "$out" == *"Bearer"* ]]; then
  fail=$((fail+1)); echo "FAIL: tokens list must not contain secret values"
else
  pass=$((pass+1)); echo "ok: tokens list has no secret"
fi

out=$(run tokens get tok-aaaa-1111)
check "tokens get name"     "Name:        zt-readonly" "$out"
check "tokens get status"   "Status:      active" "$out"
check "tokens get perm"     "Zone Read [com.cloudflare.api.account.zone]" "$out"

out=$(run tokens get no-such-token || true)
check "tokens get notfound" "could not find token" "$out"

out=$(run tokens list --user)
check "tokens user row"     "user-token" "$out"
check "tokens user perm"    "Account Read" "$out"

out=$(run tokens list --json)
check "tokens list json"    '"zt-readonly"' "$out"
check "tokens list json2"   '"last_used_on": "2026-11-30T10:00:00Z"' "$out"

out=$(run tokens list --csv)
check "tokens list csv"     '"tok-bbbb-2222"' "$out"

# --debug: dry-run (実行しない)
out=$(CLOUD_CLI_CURL="$STUB_DIR/curl" CLOUDFLARE_API_TOKEN=test-token CLOUDFLARE_ACCOUNT_ID=acct-1 \
  CLOUD_CLI_DEBUG=1 "$ROOT/bin/cft" tokens list 2>&1)
check "tokens list debug"   "/accounts/acct-1/tokens" "$out"

# unknown command
out=$(run tokens bogus || true)
check "tokens unknown"      "unknown tokens command: bogus" "$out"

# missing get arg
out=$(run tokens get || true)
check "tokens get no id"    "token-id required" "$out"

# ---------------------------------------------------------------------------
# --debug 共通挙動 (位置非依存 / stderr 分離 / 秘密値マスク) とグループ help
# ---------------------------------------------------------------------------

# debug 専用ヘルパ: stdout と stderr を分離して受け取る
run_dbg() {
  local so se rc=0
  so=$( ( set +e; export CLOUD_CLI_CURL="$STUB_DIR/curl" CLOUDFLARE_API_TOKEN=test-token \
      CLOUDFLARE_ACCOUNT_ID=acct-1 CFT_CACHE_DIR="$PWD/tmp-cache"; \
      PATH="$STUB_DIR:$PATH" "$ROOT/bin/cft" "$@" ) 2>/tmp/cft_dbg_stderr.$$ ) || rc=$?
  se=$(cat /tmp/cft_dbg_stderr.$$); rm -f /tmp/cft_dbg_stderr.$$
  DBG_STDOUT="$so"; DBG_STDERR="$se"; DBG_RC=$rc
}

# 末尾指定: cft logs datasets show gateway_dns --debug
run_dbg logs datasets show gateway_dns --debug
check "debug trailing stderr"   "GET https://api.cloudflare.com/client/v4/accounts/acct-1/logs/explorer/datasets" "$DBG_STDERR"
check "debug trailing available" "GET https://api.cloudflare.com/client/v4/accounts/acct-1/logs/explorer/datasets/available" "$DBG_STDERR"
if [[ -z "$DBG_STDOUT" ]]; then
  pass=$((pass+1)); echo "ok: debug keeps stdout clean"
else
  fail=$((fail+1)); echo "FAIL: debug polluted stdout: $DBG_STDOUT"
fi
if [[ "$DBG_STDOUT$DBG_STDERR" == *"test-token"* || "$DBG_STDOUT$DBG_STDERR" == *"Bearer test"* ]]; then
  fail=$((fail+1)); echo "FAIL: debug must not leak token value"
else
  pass=$((pass+1)); echo "ok: debug masks token value"
fi

# env 未設定時は GET /accounts で解決した実 ID を debug 表示に使う (whoami と同一解決)
so=$( ( set +e; export CLOUD_CLI_CURL="$STUB_DIR/curl" CLOUDFLARE_API_TOKEN=test-token \
    CFT_CACHE_DIR="$PWD/tmp-cache"; unset CLOUDFLARE_ACCOUNT_ID; \
    PATH="$STUB_DIR:$PATH" "$ROOT/bin/cft" logs datasets list --debug ) 2>&1 1>/dev/null )
check "debug resolves account id" "/accounts/acct-1/logs/explorer/datasets" "$so"

# 先頭指定: cft --debug logs datasets show gateway_dns
run_dbg --debug logs datasets show gateway_dns
check "debug leading stderr"    "GET https://api.cloudflare.com/client/v4/accounts/acct-1/logs/explorer/datasets" "$DBG_STDERR"
[[ -z "$DBG_STDOUT" ]] && { pass=$((pass+1)); echo "ok: debug leading stdout clean"; } \
  || { fail=$((fail+1)); echo "FAIL: debug leading polluted stdout"; }

# 階層途中指定: cft logs gateway http --debug --hours 2
run_dbg logs gateway http --debug --hours 2
check "debug middle stderr"     "gateway_http" "$DBG_STDERR"
[[ -z "$DBG_STDOUT" ]] && { pass=$((pass+1)); echo "ok: debug middle stdout clean"; } \
  || { fail=$((fail+1)); echo "FAIL: debug middle polluted stdout"; }

# tokens --debug は GET + path を stderr に出す
run_dbg tokens list --debug
check "debug tokens method"     "GET $(printf 'https://api.cloudflare.com/client/v4')/accounts/acct-1/tokens" "$DBG_STDERR"
run_dbg --debug api -X POST accounts/acct-1/logs/explorer/query/sql
check "debug api method"        "POST https://api.cloudflare.com/client/v4/accounts/acct-1/logs/explorer/query/sql" "$DBG_STDERR"

# debug では stub に到達しない (実行しない)
run_dbg --debug d1 query logs-db "SELECT count(*) FROM gateway_sessions"
check "debug d1 dry-run"        "POST https://api.cloudflare.com/client/v4/accounts/acct-1/d1/database/" "$DBG_STDERR"
[[ -z "$DBG_STDOUT" ]] && { pass=$((pass+1)); echo "ok: d1 debug stdout clean"; } \
  || { fail=$((fail+1)); echo "FAIL: d1 debug polluted stdout"; }

# ---------------------------------------------------------------------------
# グループ省略時は help、暗黙 list は廃止 (明示 list で実行)
# ---------------------------------------------------------------------------

run_dbg logs datasets
check "logs datasets bare help"  "usage: cft logs datasets" "$DBG_STDOUT"
run_dbg analytics gateway
check "analytics gateway bare help" "usage: cft analytics gateway" "$DBG_STDOUT"
run_dbg gateway logs
check "gateway logs bare usage"  "usage: cft gateway logs <http|dns|network>" "$DBG_STDERR"
if [[ "$DBG_RC" -ne 0 ]]; then
  pass=$((pass+1)); echo "ok: gateway logs bare exits non-zero"
else
  fail=$((fail+1)); echo "FAIL: gateway logs bare should exit non-zero"
fi
run_dbg gateway dns || true
check "gateway dns bare usage"   "usage: cft gateway dns list" "$DBG_STDERR"
if [[ "$DBG_RC" -ne 0 ]]; then
  pass=$((pass+1)); echo "ok: gateway dns bare exits non-zero"
else
  fail=$((fail+1)); echo "FAIL: gateway dns bare should exit non-zero"
fi

# 明示 list は従来どおり動く
out=$(run logs datasets list)
check "logs datasets explicit list" $'Dataset\tDatasetID' "$out"
out=$(run gateway dns list)
check "gateway dns explicit list"   "[4] block-security-cats" "$out"

# 未知サブコマンドはエラー + help (非ゼロ)
run_dbg logs datasets bogus
check "logs datasets unknown err"  "unknown datasets subcommand: bogus" "$DBG_STDERR"
if [[ "$DBG_RC" -ne 0 ]]; then
  pass=$((pass+1)); echo "ok: unknown datasets subcommand exits non-zero"
else
  fail=$((fail+1)); echo "FAIL: unknown datasets subcommand should exit non-zero"
fi
run_dbg analytics gateway bogus
check "analytics gateway unknown err" "unknown gateway dataset: bogus" "$DBG_STDERR"

# ---------------------------------------------------------------------------
# whoami (認証コンテキストの確認。秘密値は出力しない)
# ---------------------------------------------------------------------------

out=$(run whoami)
check "whoami auth method"   "Auth Method:  API token" "$out"
check "whoami auth source"   "env CLOUDFLARE_API_TOKEN" "$out"
check "whoami account"       "Account Name: test-account" "$out"
check "whoami token status"  "Token Status: active" "$out"
check "whoami token kind"    "Token Kind:   account" "$out"
if [[ "$out" == *"test-token"* || "$out" == *"Bearer"* ]]; then
  fail=$((fail+1)); echo "FAIL: whoami must not leak token value"
else
  pass=$((pass+1)); echo "ok: whoami masks token value"
fi

out=$(run whoami --json)
check "whoami json status"   '"status": "active"' "$out"
check "whoami json name"     '"account_name": "test-account"' "$out"
check "whoami json kind"     '"kind": "account"' "$out"
if [[ "$out" == *"test-token"* ]]; then
  fail=$((fail+1)); echo "FAIL: whoami --json must not leak token value"
else
  pass=$((pass+1)); echo "ok: whoami --json masks token value"
fi

# 権限不足は無効トークンと区別する
out=$(CFT_TEST_WHOAMI=permfail run whoami)
check "whoami permfail status"  "verify endpoint が権限不足 (code=9109)" "$out"
if [[ "$out" == *"invalid"* ]]; then
  fail=$((fail+1)); echo "FAIL: permfail must not be reported as invalid token"
else
  pass=$((pass+1)); echo "ok: whoami permfail not conflated with invalid"
fi

out=$(CFT_TEST_WHOAMI=invalid run whoami)
check "whoami invalid status"   "invalid (code=1000" "$out"

# debug: dry-run (実行予定 endpoint を stderr へ。stdout は空)
run_dbg whoami --debug
check "whoami debug verify"     "tokens/verify" "$DBG_STDERR"
[[ -z "$DBG_STDOUT" ]] && { pass=$((pass+1)); echo "ok: whoami debug stdout clean"; } \
  || { fail=$((fail+1)); echo "FAIL: whoami debug polluted stdout"; }

# Account ID 形式チェックの警告
out=$(CLOUDFLARE_ACCOUNT_ID=not-hex-id run whoami)
check "whoami bad id warning"   "Account ID 形式が不正" "$out"

# legacy API key (token 無し + key/email): verify 非対応を明示
# 親シェルの CLOUDFLARE_API_TOKEN を引き継ぐと API token 経路になるため、明示的に unset する
out=$( ( set +e; unset CLOUDFLARE_API_TOKEN CLOUDFLARE_ACCOUNT_ID; \
    export CLOUD_CLI_CURL="$STUB_DIR/curl" CLOUDFLARE_API_KEY=k CLOUDFLARE_EMAIL=e@x; \
    PATH="$STUB_DIR:$PATH" "$ROOT/bin/cft" whoami ) 2>&1 )
check "whoami legacy method"    "Legacy API key" "$out"
check "whoami legacy status"    "verify 非対応" "$out"

# token も key も無い場合は cf auth プロファイルに委譲 (stub は未ログインを返す)
out=$( ( set +e; unset CLOUDFLARE_API_TOKEN CLOUDFLARE_ACCOUNT_ID CLOUDFLARE_API_KEY CLOUDFLARE_EMAIL; \
    PATH="$STUB_DIR:$PATH" "$ROOT/bin/cft" whoami ) 2>&1 || true )
check "whoami no env delegates to cf profile" "cf auth profile (OAuth)" "$out"
check "whoami no env profile error"           "Not logged in" "$out"

# debug: cf auth プロファイル委譲時の表示 (cf コマンドを二重に前置しない)
out=$( ( set +e; unset CLOUDFLARE_API_TOKEN CLOUDFLARE_ACCOUNT_ID CLOUDFLARE_API_KEY CLOUDFLARE_EMAIL; \
    PATH="$STUB_DIR:$PATH" "$ROOT/bin/cft" --debug whoami ) 2>&1 )
check "whoami profile debug"   "cf auth whoami" "$out"
if [[ "$out" == *"cf cf "* ]]; then
  fail=$((fail+1)); echo "FAIL: whoami profile debug must not double the cf prefix"
else
  pass=$((pass+1)); echo "ok: whoami profile debug single cf prefix"
fi

# ---------------------------------------------------------------------------
# reuse (Zero Trust Lists / Rules Lists)
# ---------------------------------------------------------------------------
out=$(run reuse lists)
check "reuse lists header"   $'Name\tType' "$out"
check "reuse lists row"      "tls_dni_dynamic" "$out"
out=$(run reuse get tls_dni_dynamic)
check "reuse get id"         "ID:          lst-11111111-1111-1111-1111-111111111111" "$out"
out=$(run reuse items tls_dni_dynamic)
check "reuse items value"    "api.example.com" "$out"

# debug: 名前解決 GET は読み取り例外、対象 API は表示のみ
run_dbg reuse items tls_dni_dynamic --debug
check "reuse items debug url" "GET https://api.cloudflare.com/client/v4/accounts/acct-1/gateway/lists/lst-11111111-1111-1111-1111-111111111111/items" "$DBG_STDERR"
[[ -z "$DBG_STDOUT" ]] && { pass=$((pass+1)); echo "ok: reuse items debug stdout clean"; } \
  || { fail=$((fail+1)); echo "FAIL: reuse items debug polluted stdout"; }

# 変更系: 既定は表示のみ (実行しない)
out=$(run reuse update tls_dni_dynamic --item a.example.com --item b.example.com)
check "reuse update dry-run method" "PUT https://api.cloudflare.com/client/v4/accounts/acct-1/gateway/lists/lst-11111111-1111-1111-1111-111111111111" "$out"
check "reuse update dry-run body"   '"items": [' "$out"
check "reuse update dry-run notice" "dry-run" "$out"
if [[ "$out" == *"ok: updated"* ]]; then
  fail=$((fail+1)); echo "FAIL: reuse update must not PUT without --write"
else
  pass=$((pass+1)); echo "ok: reuse update does not execute without --write"
fi

out=$(run reuse update tls_dni_dynamic --item a.example.com --item b.example.com --write)
check "reuse update write ok" "ok: updated tls_dni_dynamic (2 items)" "$out"

run_dbg reuse update tls_dni_dynamic --item a.example.com --write --debug
check "reuse update write debug" "PUT https://api.cloudflare.com/client/v4/accounts/acct-1/gateway/lists/" "$DBG_STDERR"
[[ "$DBG_STDERR" == *"ok: updated"* ]] && { fail=$((fail+1)); echo "FAIL: reuse update --debug must not execute"; } \
  || { pass=$((pass+1)); echo "ok: reuse update --debug does not execute"; }

# ---------------------------------------------------------------------------
# r2
# ---------------------------------------------------------------------------
out=$(run r2 buckets)
check "r2 buckets header" "Name" "$out"
check "r2 buckets row"    "tls-dni-logs" "$out"
out=$(run r2 bucket tls-dni-logs)
check "r2 bucket location" "Location:     APAC" "$out"
out=$(run r2 objects tls-dni-logs --prefix 20261202/ --limit 2)
check "r2 objects key"      "20261202/00/abc.json.gz" "$out"
check "r2 objects cursor"   "next_cursor: cur-next-page" "$out"
out=$(run r2 objects tls-dni-logs --limit 2 --json)
check "r2 objects json cursor" '"cursor": "cur-next-page"' "$out"
out=$(run r2 objects tls-dni-logs --limit 0 || true)
check "r2 objects limit range" "--limit must be 1-1000" "$out"

run_dbg r2 objects tls-dni-logs --prefix 20261202/ --limit 2 --debug
check "r2 objects debug url" "GET https://api.cloudflare.com/client/v4/accounts/acct-1/r2/buckets/tls-dni-logs/objects?per_page=2&prefix=20261202%2F" "$DBG_STDERR"
[[ -z "$DBG_STDOUT" ]] && { pass=$((pass+1)); echo "ok: r2 objects debug stdout clean"; } \
  || { fail=$((fail+1)); echo "FAIL: r2 objects debug polluted stdout"; }

# ---------------------------------------------------------------------------
# logpush (destination_conf の R2 認証情報は常にマスク)
# ---------------------------------------------------------------------------
out=$(run logpush jobs)
check "logpush jobs row"    "tls-dni-sessions" "$out"
if [[ "$out" == *"AKIAEXAMPLEKEY"* || "$out" == *"SECRETEXAMPLEKEY"* ]]; then
  fail=$((fail+1)); echo "FAIL: logpush jobs leaked R2 credentials"
else
  pass=$((pass+1)); echo "ok: logpush jobs masks R2 credentials"
fi
out=$(run logpush jobs --dataset gateway_dns)
check "logpush jobs dataset filter" "tls-dni-dns" "$out"
out=$(run logpush jobs --dataset nope || true)
check "logpush jobs unknown dataset" "no logpush job for dataset: nope" "$out"
out=$(run logpush job 2063950)
check "logpush job dataset" "Dataset:        zero_trust_network_sessions" "$out"
if [[ "$out" == *"SECRETEXAMPLEKEY"* ]]; then
  fail=$((fail+1)); echo "FAIL: logpush job leaked R2 credentials"
else
  pass=$((pass+1)); echo "ok: logpush job masks R2 credentials"
fi
out=$(run logpush jobs --json)
if [[ "$out" == *"SECRETEXAMPLEKEY"* ]]; then
  fail=$((fail+1)); echo "FAIL: logpush jobs --json leaked R2 credentials"
else
  pass=$((pass+1)); echo "ok: logpush jobs --json masks R2 credentials"
fi

run_dbg logpush jobs --debug
check "logpush debug url" "GET https://api.cloudflare.com/client/v4/accounts/acct-1/logpush/jobs" "$DBG_STDERR"
[[ -z "$DBG_STDOUT" ]] && { pass=$((pass+1)); echo "ok: logpush debug stdout clean"; } \
  || { fail=$((fail+1)); echo "FAIL: logpush debug polluted stdout"; }

# ---------------------------------------------------------------------------
# workers
# ---------------------------------------------------------------------------
out=$(run workers list)
check "workers list header" $'Name\tCreated' "$out"
check "workers list row"    "tls-dni-worker" "$out"
out=$(run workers get tls-dni-worker)
check "workers get compat"  "CompatibilityDate: 2026-11-01" "$out"
check "workers get d1"      "db111111-1111-1111-1111-111111111111" "$out"
check "workers get r2"      "tls-dni-logs" "$out"
if [[ "$out" == *"SHOULD-NOT-BE-DISPLAYED"* ]]; then
  fail=$((fail+1)); echo "FAIL: workers get displayed secret binding value"
else
  pass=$((pass+1)); echo "ok: workers get hides secret binding value"
fi
out=$(run workers get tls-dni-worker --json)
if [[ "$out" == *"SHOULD-NOT-BE-DISPLAYED"* ]]; then
  fail=$((fail+1)); echo "FAIL: workers get --json displayed secret binding value"
else
  pass=$((pass+1)); echo "ok: workers get --json hides secret binding value"
fi
out=$(run workers cron tls-dni-worker)
check "workers cron row" "*/5 * * * *" "$out"
out=$(run workers deployments tls-dni-worker)
check "workers deployments row" "ver-2222:100%" "$out"
out=$(run workers versions tls-dni-worker)
check "workers versions row" "ver-2222" "$out"
out=$(run workers logs tls-dni-worker --level error)
check "workers logs message" "sync failed: d1 timeout" "$out"
check "workers logs outcome" "exception" "$out"
out=$(run workers logs tls-dni-worker --json)
check "workers logs json level" '"level": "error"' "$out"
out=$(run workers metrics tls-dni-worker --hours 24)
check "workers metrics script" "tls-dni-worker" "$out"
check "workers metrics request" "10" "$out"

run_dbg workers logs tls-dni-worker --debug
check "workers logs debug url" "POST https://api.cloudflare.com/client/v4/accounts/acct-1/workers/observability/telemetry/query" "$DBG_STDERR"
check "workers logs debug body" '$metadata.service' "$DBG_STDERR"
[[ -z "$DBG_STDOUT" ]] && { pass=$((pass+1)); echo "ok: workers logs debug stdout clean"; } \
  || { fail=$((fail+1)); echo "FAIL: workers logs debug polluted stdout"; }

run_dbg workers metrics tls-dni-worker --debug
check "workers metrics debug url"  "POST https://api.cloudflare.com/client/v4/graphql" "$DBG_STDERR"
check "workers metrics debug query" "workersInvocationsAdaptive" "$DBG_STDERR"
[[ -z "$DBG_STDOUT" ]] && { pass=$((pass+1)); echo "ok: workers metrics debug stdout clean"; } \
  || { fail=$((fail+1)); echo "FAIL: workers metrics debug polluted stdout"; }

# ---------------------------------------------------------------------------
# cf 委譲コマンドの --debug (cf コマンド自体を再現形として表示する)
# ---------------------------------------------------------------------------
for spec in \
  "tunnel list:cf tunnels list" \
  "route list:cf network routes cidr list" \
  "user list:cf zero-trust access users list" \
  "device list:cf zero-trust devices list" \
  "application list:cf zero-trust access applications list" \
  "gateway list:cf zero-trust gateway rules list"; do
  args=${spec%%:*}; expected=${spec#*:}
  run_dbg $args --debug
  check "cf delegation debug: $args" "$expected" "$DBG_STDERR"
  if [[ -n "$DBG_STDOUT" ]]; then
    fail=$((fail+1)); echo "FAIL: cf delegation debug polluted stdout ($args)"
  else
    pass=$((pass+1)); echo "ok: cf delegation debug stdout clean ($args)"
  fi
  if [[ "$DBG_STDERR" == *"/client/v4"* ]]; then
    fail=$((fail+1)); echo "FAIL: cf delegation debug must not invent a REST URL ($args)"
  else
    pass=$((pass+1)); echo "ok: cf delegation debug has no invented REST URL ($args)"
  fi
done

# analytics は GraphQL を REST builder で表示する (cf 委譲ではない)
run_dbg analytics gateway http --hours 1 --debug
check "analytics debug url"   "POST https://api.cloudflare.com/client/v4/graphql" "$DBG_STDERR"
check "analytics debug query" "gatewayL7RequestsAdaptiveGroups" "$DBG_STDERR"
[[ -z "$DBG_STDOUT" ]] && { pass=$((pass+1)); echo "ok: analytics debug stdout clean"; } \
  || { fail=$((fail+1)); echo "FAIL: analytics debug polluted stdout"; }

# unknown command
out=$(run tunnel bogus || true)
check "unknown subcommand"   "unknown tunnel command: bogus" "$out"

echo
echo "pass=$pass fail=$fail"
[[ "$fail" -eq 0 ]]
