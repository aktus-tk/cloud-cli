#!/usr/bin/env bash
# Shared helpers for cft subcommands (thin wrapper around the official cf CLI).

# cf 本体。既存の環境変数 (CLOUDFLARE_API_TOKEN 等) と cf auth プロファイルを尊重する。
CF_BIN="${CLOUD_CLI_CF_BIN:-cf}"

# --debug (CLOUD_CLI_DEBUG=1) 時はネイティブ CLI を実行せず、実行予定コマンドのみ表示する。
# 診断情報 (HTTP method / path) は stderr へ出力する（stdout / --json を汚染しない）。
# 秘密情報 (Authorization / API token 値 / Cookie 等) は表示しない。
# パイプラインの外（関数冒頭）で呼ぶこと。
cf_debug_exit() {
  if [[ "${CLOUD_CLI_DEBUG:-0}" == "1" ]]; then
    echo "cf $*" >&2
    exit 0
  fi
}

# cf を実行し stdout を返す。stderr（Loading spinner 等の進行表示）は成功時は
# 非表示、失敗時のみ表示する。-q (--quiet) で result_info 等の非本質出力も抑制する。
_cf_capture() {
  local err_file out rc=0
  err_file=$(mktemp "${TMPDIR:-/tmp}/cft.err.XXXXXX")
  out=$("$CF_BIN" -q "$@" 2>"$err_file") || rc=$?
  if [ "$rc" -ne 0 ]; then
    cat "$err_file" >&2
  fi
  rm -f "$err_file"
  [ "$rc" -eq 0 ] || return "$rc"
  printf '%s\n' "$out"
}

# cf を実行し JSON (stdout) を返す。出力をそのまま使う場合（--json 等）はこちら。
cf_json() {
  cf_debug_exit "$@"
  _cf_capture "$@"
}

# cf list 系コマンドを実行し、item の JSON 配列に正規化して stdout へ返す。
# cf v1.0.0-rc 系は bare JSON 配列を返すが、API envelope ({result: [...]}) 形式も許容する。
cf_list_json() {
  cf_debug_exit "$@"
  _cf_capture "$@" | jq -c 'if type == "array" then . else (.result // []) end'
}

# JSON をテーブル (column) で整形して出力する
# 引数: JSON文字列 を jq に渡す関数呼び出しと組み合わせて使う
cf_table() {
  column -t -s $'\t'
}

# 名前または UUID からトンネル ID を解決する
#   完全一致が 1 件 → ID を出力
#   0 件 / 複数件   → エラー (stderr) して exit 1
tunnel_get_id() {
  local name=$1
  local json id
  json="$(cf_list_json tunnels list)"
  # UUID として渡された場合はそのまま採用
  id="$(jq -r --arg n "$name" '.[] | select(.id == $n) | .id' <<<"$json" | head -1)"
  if [[ -n "$id" ]]; then
    echo "$id"
    return 0
  fi
  local matches
  matches="$(jq -r --arg n "$name" '.[] | select(.name == $n) | .id' <<<"$json")"
  local count
  count="$(jq -r --arg n "$name" '.[] | select(.name == $n) | .id' <<<"$json" | grep -c . || true)"
  if [[ "$count" -eq 0 ]]; then
    echo "no tunnel: $name" >&2
    exit 1
  elif [[ "$count" -gt 1 ]]; then
    echo "ambiguous tunnel name: $name (matched $count tunnels)" >&2
    echo "$matches" | sed 's/^/  /' >&2
    exit 1
  fi
  echo "$matches"
}

# CSV 安全出力用の簡易 @tsv ラッパー
cf_csv() {
  jq -r '.[] | @csv'
}

# ---------------------------------------------------------------------------
# REST 直接呼び出し (cf CLI が公開していないエンドポイント用・読み取り専用)
# ---------------------------------------------------------------------------

cf_api_base() {
  printf '%s' "${CLOUDFLARE_API_BASE:-https://api.cloudflare.com/client/v4}"
}

cf_rest_curl() {
  printf '%s' "${CLOUD_CLI_CURL:-curl}"
}

# REST 呼び出しには CLOUDFLARE_API_TOKEN が必須（cf auth プロファイルは使えない）。
cf_require_token() {
  if [[ -z "${CLOUDFLARE_API_TOKEN:-}" ]]; then
    echo "CLOUDFLARE_API_TOKEN is required for this subcommand" >&2
    return 1
  fi
}

# ---------------------------------------------------------------------------
# REST request builder (通常実行と --debug で同一の値を使う)
#
# cf_req_build METHOD PATH [BODY] [CONTENT_TYPE] で CF_REQ_* を組み立て、
#   cf_req_print      : 再現可能な curl コマンドとして stderr へ表示
#   cf_req_exec       : 同じ CF_REQ_* で実際に送信
#   cf_rest_call      : build → (--debug なら表示して exit 0) → exec
#   cf_rest_dry_run   : build → (--debug なら表示して exit 0) → 何もしない
# を使う。BODY はリテラル (JSON / text) または @file。
# ---------------------------------------------------------------------------

CF_REQ_METHOD=""
CF_REQ_PATH=""
CF_REQ_URL=""
CF_REQ_BODY=""
CF_REQ_CTYPE=""

cf_req_build() {
  CF_REQ_METHOD="$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')"
  CF_REQ_PATH="$2"
  CF_REQ_BODY="${3:-}"
  CF_REQ_CTYPE="${4:-}"
  if [[ -n "$CF_REQ_BODY" && -z "$CF_REQ_CTYPE" ]]; then
    CF_REQ_CTYPE="application/json"
  fi
  CF_REQ_URL="$(cf_api_base)/$CF_REQ_PATH"
}

# cf_redact_stream : 秘密情報 (Authorization / token / secret 系の値) を伏せる。
cf_redact_stream() {
  local input
  input="$(cat)"
  if [[ "$input" == \{* || "$input" == \[* ]] && jq -e . >/dev/null 2>&1 <<<"$input"; then
    jq 'walk(
          if type == "object" then
            with_entries(
              if (.key | ascii_downcase | test("token|secret|password|api_?key|private_?key|authorization"))
              then .value = "<REDACTED>" else . end)
          else . end)' <<<"$input" 2>/dev/null || printf '%s' "$input"
  else
    printf '%s' "$input" | sed -E \
      -e 's/(Bearer )[A-Za-z0-9._~+\/=-]+/\1<REDACTED>/g' \
      -e 's/((secret-access-key|access-key-id|api[_-]?token|api[_-]?key|token|password)=)[^&"[:space:]]+/\1<REDACTED>/g'
  fi
}

cf_req_body_for_display() {
  local body="$CF_REQ_BODY"
  if [[ "$body" == @* ]]; then
    local file="${body#@}"
    if [[ -r "$file" && "$(wc -c <"$file" 2>/dev/null || echo 0)" -le 8192 ]] \
       && grep -Iq . "$file" 2>/dev/null; then
      cf_redact_stream <"$file"
    else
      printf '# body not shown: %s (binary or larger than 8KiB)\n' "$body"
    fi
    return 0
  fi
  printf '%s' "$body" | cf_redact_stream
}

# cf_req_print : CF_REQ_* を再現可能な curl コマンドとして stderr に出す。
# Authorization は変数参照のまま (値は出さない)。body は秘密値をマスクする。
cf_req_print() {
  {
    printf '%s %s\n' "$CF_REQ_METHOD" "$CF_REQ_URL"
    printf 'curl -sS -X %s \\\n' "$CF_REQ_METHOD"
    printf '  -H "Authorization: Bearer ${CLOUDFLARE_API_TOKEN}" \\\n'
    if [[ -n "$CF_REQ_CTYPE" ]]; then
      printf '  -H "Content-Type: %s" \\\n' "$CF_REQ_CTYPE"
    fi
    if [[ -n "$CF_REQ_BODY" ]]; then
      if [[ "$CF_REQ_BODY" == @* ]]; then
        printf '  --data-binary %s \\\n' "$CF_REQ_BODY"
        printf '  "%s"\n' "$CF_REQ_URL"
        printf '# body: %s\n' "$CF_REQ_BODY"
      else
        printf '  --data-binary @- \\\n'
        printf '  "%s" <<%s\n' "$CF_REQ_URL" "'EOF'"
        cf_req_body_for_display
        printf '\nEOF\n'
      fi
    else
      printf '  "%s"\n' "$CF_REQ_URL"
    fi
  } >&2
}

cf_req_exec() {
  cf_require_token || return 1
  local -a args=(-sS -X "$CF_REQ_METHOD" -H "Authorization: Bearer ${CLOUDFLARE_API_TOKEN}")
  if [[ -n "$CF_REQ_CTYPE" ]]; then
    args+=(-H "Content-Type: $CF_REQ_CTYPE")
  fi
  if [[ -n "$CF_REQ_BODY" ]]; then
    args+=(--data-binary "$CF_REQ_BODY")
  fi
  args+=("$CF_REQ_URL")
  "$(cf_rest_curl)" "${args[@]}"
}

# cf_rest_call METHOD PATH [BODY] [CONTENT_TYPE]
# --debug 時はリクエストを表示して終了し、対象 API は実行しない (dry-run)。
cf_rest_call() {
  cf_req_build "$@"
  if [[ "${CLOUD_CLI_DEBUG:-0}" == "1" ]]; then
    cf_req_print
    exit 0
  fi
  cf_req_exec
}

# cf_rest_dry_run METHOD PATH [BODY] [CONTENT_TYPE]
# トップレベルで呼ぶ --debug 用ガード。通常時は何もしない。
# (コマンド置換の中では exit が親へ伝わらないため、必ずトップレベルで呼ぶ)
cf_rest_dry_run() {
  cf_req_build "$@"
  if [[ "${CLOUD_CLI_DEBUG:-0}" == "1" ]]; then
    cf_req_print
    exit 0
  fi
}

# cf_rest_preview METHOD PATH [BODY] [CONTENT_TYPE]
# 複数リクエストをまとめて表示する --debug 用。- 表示のみで exit しない。
# 1 コマンドが複数 API を呼ぶ場合に preview を並べ、最後に cf_rest_dry_run で終了する。
cf_rest_preview() {
  [[ "${CLOUD_CLI_DEBUG:-0}" == "1" ]] || return 0
  cf_req_build "$@"
  cf_req_print
}

# cf_debug_stop : --debug のときだけ exit 0 する。
cf_debug_stop() {
  [[ "${CLOUD_CLI_DEBUG:-0}" == "1" ]] && exit 0
  return 0
}

# cf_rest_fetch <path> : debug でも実行する解決用の読み取り。
# Account ID / DB 名などの解決にのみ使い、対象 API の実行には使わない。
cf_rest_fetch() {
  cf_req_build GET "$1"
  cf_req_exec
}

# cf_rest_get <path> : REST API (GET) を呼び JSON を stdout へ返す。
cf_rest_get() {
  cf_rest_call GET "$1"
}

# cf_rest_post <path> <json-body> : REST API (POST) を呼び JSON を stdout へ返す。
cf_rest_post() {
  cf_rest_call POST "$1" "$2" application/json
}

# cf_account_id : CLOUDFLARE_ACCOUNT_ID があればそれを、無ければ token の
# アクセスできる最初のアカウント ID を返す。--debug でも解決のため読み取る。
cf_account_id() {
  if [[ -n "${CLOUDFLARE_ACCOUNT_ID:-}" ]]; then
    printf '%s\n' "$CLOUDFLARE_ACCOUNT_ID"
    return 0
  fi
  cf_rest_fetch "accounts" | jq -r '.result[0].id // empty'
}

# cf_debug_acct : --debug 表示用に実際の Account ID を返す。
# CLOUDFLARE_ACCOUNT_ID があればそれを使い、無ければ GET /accounts (読み取り専用 1 回)
# で解決する。解決できない場合はプレースホルダ。debug でも whoami と同じ実値を表示する。
cf_debug_acct() {
  local id
  id="$(cf_account_id 2>/dev/null || true)"
  if [[ -n "$id" ]]; then
    printf '%s' "$id"
  else
    printf '%s' '{account_id}'
  fi
}

# cf_graphql_body <query> [variables-json] : GraphQL リクエスト body を返す。
cf_graphql_body() {
  local query=$1 variables=${2:-}
  if [[ -n "$variables" ]]; then
    jq -nc --arg q "$query" --argjson v "$variables" '{query: $q, variables: $v}'
  else
    jq -nc --arg q "$query" '{query: $q}'
  fi
}

# cf_graphql_dry_run <query> [variables-json] : --debug 用ガード (表示して exit 0)。
cf_graphql_dry_run() {
  cf_req_build POST "graphql" "$(cf_graphql_body "$1" "${2:-}")" application/json
  if [[ "${CLOUD_CLI_DEBUG:-0}" == "1" ]]; then
    cf_req_print
    exit 0
  fi
}

# cf_graphql_call <query> [variables-json] : GraphQL Analytics API を呼び JSON を返す。
# リクエスト生成は REST と同じ builder を使う (--debug は同じ body を表示して exit)。
cf_graphql_call() {
  local query=$1 variables=${2:-}
  cf_rest_call POST "graphql" "$(cf_graphql_body "$query" "$variables")" application/json
}

# cf_graphql <query> : GraphQL Analytics API を呼び JSON を stdout へ返す。
# API token に Analytics 権限 (Account Analytics Read) が必要。
cf_graphql() {
  cf_graphql_call "$1"
}

# cf_urlencode <value> : クエリ文字列用に URL エンコードする。
cf_urlencode() {
  jq -rn --arg v "$1" '$v|@uri'
}

# cf_jst_times : 行内の ISO8601 UTC (末尾 Z) を JST (+0900) へ変換する。
# 表・CSV 表示用。--json 出力は素通し（変換しない）。
cf_jst_times() {
  TZ=Asia/Tokyo awk '
    {
      while (match($0, /[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9][.0-9]*Z/)) {
        t = substr($0, RSTART, RLENGTH)
        k = t
        gsub(/[-:T]/, " ", k)
        sub(/\..*/, "", k)
        sub(/Z$/, "", k)
        $0 = substr($0, 1, RSTART - 1) strftime("%Y-%m-%dT%H:%M:%S+0900", mktime(k, 1)) substr($0, RSTART + RLENGTH)
      }
      print
    }'
}

# cf_iso_hours_ago <N> : N 時間前の UTC ISO8601 タイムスタンプ (Linux/macOS 両対応)。
cf_iso_hours_ago() {
  local n="$1" epoch
  epoch=$(( $(date +%s) - n * 3600 ))
  case "$(uname -s)" in
    Darwin) date -u -r "$epoch" '+%Y-%m-%dT%H:%M:%SZ' ;;
    *) date -u -d "@$epoch" '+%Y-%m-%dT%H:%M:%SZ' ;;
  esac
}
