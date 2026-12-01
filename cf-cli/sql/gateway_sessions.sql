-- Cloudflare D1 初期スキーマ: Gateway L4 セッションログの長期蓄積用。
-- 実行は明示的なユーザー操作のみ。cloud-cli からは自動実行しない。
--
-- 適用手順 (既存の D1 database を使用。DB 作成は Terraform / dashboard で行う):
--   1. cft d1 list                              # データベース名・UUID 確認
--   2. cft d1 query logs-db "CREATE TABLE ..." --write   (下記 SQL を適用)
--      または d1 コンソール / wrangler d1 execute で実行
--   3. cft gateway sessions import --database logs-db
--
-- 保持方針:
--   - D1 は長期蓄積用。Log Explorer 側の保持期間は契約依存 (最大 2 年) のため、
--     これを超える分析には本テーブルを使う
--   - 削除は cft gateway sessions purge --database NAME --older-than-days N で行う
--     (既定 dry-run、--write で実行)。ingestion_state は削除しない

CREATE TABLE IF NOT EXISTS gateway_sessions (
  -- Log Explorer zero_trust_network_sessions の sessionid (安定キー。UPSERT 重複排除)
  sessionid TEXT PRIMARY KEY,
  sessionstarttime TEXT NOT NULL,
  email TEXT,
  devicename TEXT,
  sni TEXT,
  destinationip TEXT,
  destinationport TEXT,
  transport TEXT,
  connectionclosereason TEXT,          -- CLIENT_TLS_ERROR / IDLE_TIMEOUT / CLIENT_CLOSED 等
  clienttlsversion TEXT,
  origintlsversion TEXT,
  origintlscertificatevalidationresult TEXT,
  protocol TEXT,
  sourceip TEXT,
  sourceport TEXT,
  originip TEXT,
  ingresscoloname TEXT,
  egressrulename TEXT,
  bytessent TEXT,                      -- Log Explorer は文字列で返すため TEXT で保存
  bytesreceived TEXT,
  raw TEXT,                            -- SELECT * の生 payload JSON (将来のフィールド追加に備える)
  imported_at TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_gateway_sessions_time ON gateway_sessions (sessionstarttime);
CREATE INDEX IF NOT EXISTS idx_gateway_sessions_sni ON gateway_sessions (sni, sessionstarttime);

-- watermark 管理: 最終取得時刻 (import が overlap を巻き戻して再取得する基準)
CREATE TABLE IF NOT EXISTS ingestion_state (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

-- 必要権限 (D1 REST API 用 API token):
--   Account -> D1 -> Edit (query 実行を含む)
-- Log Explorer 取得用:
--   Logs Read + Zero Trust PII ロール (既存 cft logs sessions と同じ)
