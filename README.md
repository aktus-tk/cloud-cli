# cloud-cli

<!-- BEGIN: RHEMS AI Operations Stack -->
## RHEMS AI Operations Stack
RHEMS JapanのAIクラウド運用環境は、責務ごとに独立したリポジトリで構成されています。
```mermaid
flowchart TD
    O["AI Agent"] --> A["ai-ops<br>構成・手順・安全規則"]
    A --> C["cloud-cli<br>出力抽出・整形"]
    C --> N["Native CLI<br>aws / gcloud / tccli / kubectl"]
    W["cl-workspaces<br>profile・region・kubeconfig"] --> N
    T["tc-assume<br>Tencent一時認証"] --> N
    B["cli-toolbox<br>任意の導入・更新"] -.-> C
    B -.-> N
```

| Repository | Responsibility |
| --- | --- |
| [ai-ops](https://github.com/RHEMS-Japan/ai-ops) | AI Agent向けの顧客構成、調査手順、安全規則 |
| [cloud-cli](https://github.com/RHEMS-Japan/cloud-cli) | Native CLI出力の抽出・整形・入力トークン削減 |
| [cl-workspaces](https://github.com/RHEMS-Japan/cl-workspaces) | projectごとのprofile、region、kubeconfig管理 |
| [tc-assume](https://github.com/RHEMS-Japan/tc-assume) | Tencent CloudのSAML認証と一時credential管理 |
| [cli-toolbox](https://github.com/RHEMS-Japan/cli-toolbox) | CLIごとに異なる導入・更新方法を吸収する任意の環境構築ツール |

各リポジトリは独立して管理されます。cli-toolboxは必須ではなく、各CLIを公式手順で導入した環境でも利用できます。

<!-- END: RHEMS AI Operations Stack -->

クラウドの公式 CLI を、AI Agent と人間が効率よく利用するための薄いラッパー集です。

## 目的

1. AI Agent が必要とする入力コンテキストと出力トークンを削減し、skill から利用しやすい安定したコマンド体系を提供する
2. 人間がよく使う CLI 操作とオプションを短いコマンドにまとめ、必要な情報だけを見やすく整形して出力する
3. 実運用で見つかった頻出操作を継続的に取り込み、人間と AI が共同で育てる運用インターフェースとする

公式 CLI の全機能の再実装や、AWS・GCP・Tencent Cloud の差異を完全に抽象化することは目的としません。定型的で利用頻度が高く、入出力の削減・整形に効く操作だけを提供し、それ以外は `aws` / `gcloud` / `tccli` を直接使います。

実運用を通じてコマンドを増やし skill から再利用するリポジトリです。コマンド追加の判断基準・実行ポリシーの詳細・コード変更時の Agent 向け規則は [AGENTS.md](AGENTS.md) を参照してください。

## 設計方針

skill や人間は短く安定したコマンドを呼び出し、cloud-cli が公式 CLI の複雑なオプションと巨大な生出力を肩代わりし、必要最小限に整形して返します。

```
skill / 人間 → cloud-cli → aws / gcloud / tccli → cloud-cli → 整形済み出力
```

- **入力圧縮**: 長い CLI とオプションを毎回プロンプトに書かせない
- **出力圧縮**: 巨大な JSON を Agent に渡さない
- **知識固定**: よく使う情報取得を skill とコマンドに定着させる

認証や AssumeRole は主目的ではなく、この形で使うための基盤です。

| ツール | 公式 CLI | 主な用途 |
|--------|----------|----------|
| `awst` | `aws` | AWS リソースの一覧・詳細・一部変更 |
| `gcloudt` | `gcloud` / `gsutil` | GCP リソースの一覧・詳細・一部変更 |
| `tcclit` | `tccli` | Tencent Cloud リソースの一覧・詳細・一部変更 |
| `slackt` | Slack Web API (Go 実装) | Slack のチャンネル・ユーザー・メッセージ・App Manifest 管理 |

## インストール

### 1. リポジトリのクローン

GitHub の clone 先にそのまま置きます（例: `~/github/RHEMS-Japan/cloud-cli`）:

```bash
mkdir -p ~/github/RHEMS-Japan
git clone <repository-url> ~/github/RHEMS-Japan/cloud-cli
cd ~/github/RHEMS-Japan/cloud-cli
```

### 2. `install.sh` の実行

リポジトリ直下の `install.sh` が、`awst` / `gcloudt` / `tcclit` を `~/.local/bin` にシンボリックリンクします（clone 先のパスはスクリプトが自動で解決します。`git pull` で更新がそのまま反映されます）。`slackt` は Go 実装のため、`install.sh` がソースからビルドして `~/.local/bin` にコピーします（Go ツールチェーンが必要）。

```bash
chmod +x install.sh
./install.sh
```

確認:

```bash
command -v awst
command -v gcloudt
command -v tcclit
ls -l ~/.local/bin/awst ~/.local/bin/gcloudt ~/.local/bin/tcclit
```

### 3. PATH の設定

`~/.local/bin` が PATH に含まれていることを確認します。含まれていない場合は、`~/.bashrc` または `~/.zshrc` に追加:

```bash
export PATH="$HOME/.local/bin:$PATH"
```

`install.sh` 実行時にも PATH 未設定の場合は警告が表示されます。

## 前提条件

各クラウドプロバイダーの CLI ツールがインストール・認証済みである必要があります:

- **AWS**: `aws` CLI ([インストールガイド](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html))
- **GCP**: `gcloud` CLI ([インストールガイド](https://cloud.google.com/sdk/docs/install))
- **Tencent Cloud**: `tccli` ([インストールガイド](https://cloud.tencent.com/document/product/440/34011))
- **Cloudflare**: `cf` CLI (v1.0.0-rc.4, 公式 Cloudflare CLI)
- **Slack**: `slackt` のビルドに Go 1.22 以降 (`slackt` 自体は Slack Web API を直接呼び出すため、公式 CLI は不要)

認証の詳細:

- **AWS コンソール (Granted)**: [README_granted.md](docs/granted.md)
- **Tencent Cloud (`tccli` / `tc-assume`)**: [README_tccli.md](docs/tccli.md)
- **セキュリティ・認証情報の扱い**: [SECURITY.md](docs/SECURITY.md)（本ツールは認証情報を保存しません）

## 共通実行ポリシー

`awst` / `gcloudt` / `tcclit` 共通です。

- **Read-only** 操作と**通常の変更**操作は、ネイティブ CLI を直接実行する
- **破壊的・高リスク**な操作は実行せず、**実行予定コマンドのみ表示（実行しない）**
- **`--debug`** では操作を実行せず、実行予定コマンドのみ表示する（SQL 実行系はそのまま貼り付けて実行できる curl + heredoc 形式。トークンは `${CLOUDFLARE_API_TOKEN}` 参照のまま）
- 分類の詳細（データ損失、不可逆性、秘密情報の露出など）は [AGENTS.md](AGENTS.md) を参照

## 使い方

### AWS CLI (`awst`)

#### 認証

```bash
awst login                  # saml2aws login --skip-prompt
awst login --aws-browsh     # tc-assume login --aws-browsh（端末内ブラウザ・profile rhems）
```

`--aws-browsh` では `rhems` の組み込み SAML URL を使えるため `~/.aws/credentials` に `aws_login_url` が無くてもよい（tc-assume 側の既定）。profile 引数は付けません。

#### AWS コンソール (Granted)

```bash
awst open .                        # デフォルトコンソール（要 AWS_PROFILE）
awst open s3                       # S3 コンソール
awst open acm --region us-east-1   # ACM コンソール（リージョン指定）
awst open s3 --print-url           # ブラウザを開かずログイン URL を stdout に出力
awst open alb --print-url           # granted 未対応の別名（alb/elb）は EC2 Load Balancers 画面へマップ
awst open --servicemap             # 利用可能なサービス一覧
```

Granted のセットアップと WSL でのブラウザ起動は [README_granted.md](docs/granted.md) を参照。

#### EC2 インスタンス操作

```bash
awst ec2 ls              # インスタンス一覧
awst ec2 ls --csv        # CSV 形式で出力
awst ec2 show INSTANCE_ID  # インスタンス詳細（UserData をデコードして表示）
awst ec2 regions         # 有効な EC2 リージョン一覧
awst ec2 regions --csv
awst ec2 start NAME      # インスタンスを起動
awst ec2 stop NAME       # 実行予定コマンドのみ表示（実行しない）
awst ec2 sg_rules NAME   # セキュリティグループルール表示
```

#### EBS ボリューム

```bash
awst ec2 ebs ls                       # EBS ボリューム一覧（デバイス名付き）
awst ec2 ebs ls --state available     # 未アタッチ（available）のみ
awst ec2 ebs ls --state in-use        # アタッチ済みのみ
awst ec2 ebs ls --csv                 # CSV 形式
awst ec2 ebs ls --json                # JSON 形式
awst ec2 ebs show vol-xxxxxxxx        # ボリューム詳細
awst ec2 ebs show vol-xxxxxxxx --json # JSON 形式
awst ec2 ebs summary                  # State / VolumeType / AZ 別の台数と合計容量
awst ec2 ebs summary --csv            # CSV 形式
```

#### EC2 起動テンプレート (Launch Template)

```bash
awst ec2 launch-template ls                 # 起動テンプレート一覧
awst ec2 launch-template ls --csv           # CSV 形式
awst ec2 launch-template show web-lt        # 最新バージョンの主要設定（AMI / InstanceType / SG / UserData / MetadataOptions など）
awst ec2 launch-template show web-lt --version 3   # バージョン指定（latest / default も可）
awst ec2 launch-template show lt-0123456789abcdef0 --json  # ID 指定・JSON 形式
awst ec2 launch-template versions web-lt    # 全バージョン一覧
```

`lt` は `launch-template` のエイリアス（例: `awst ec2 lt show web-lt`）。

#### DLM (Data Lifecycle Manager)

```bash
awst ec2 dlm ls                  # ライフサイクルポリシー一覧
awst ec2 dlm ls --csv            # CSV 形式
awst ec2 dlm ls --json           # JSON 形式
awst ec2 dlm show policy-xxxx    # ポリシー詳細（スケジュール・保持期間・タグなど）
awst ec2 dlm show policy-xxxx --json  # JSON 形式
```

`awst dlm ...` でも同じ（`ec2 dlm` のエイリアス）。

#### EBS スナップショット

```bash
awst ec2 ebs snapshot ls                        # 自アカウントのスナップショット一覧（VolumeId / StartTime 順）
awst ec2 ebs snapshot ls --volume vol-xxxxxxxx  # 特定ボリュームのスナップショットのみ
awst ec2 ebs snapshot ls --csv                  # CSV 形式
awst ec2 ebs snapshot ls --json                 # JSON 形式
```

`awst snapshot ls ...` も同じ（エイリアス）。

#### Auto Scaling Group

```bash
awst autoscaling group ls                        # ASG 一覧
awst autoscaling group ls --csv                  # CSV 形式
awst autoscaling group show my-asg               # 設定・インスタンス・ポリシー・refresh・activity
awst autoscaling group show my-asg --json        # JSON 形式
awst autoscaling group instances my-asg          # ASG に属するインスタンス一覧
awst autoscaling group activity my-asg --max 10  # スケーリングアクティビティ
awst autoscaling launch-configuration ls         # 起動設定（LaunchConfiguration）一覧
awst autoscaling launch-configuration show my-lc # 起動設定の詳細（UserData をデコードして表示）
```

`as` は `autoscaling`、`lc` は `launch-configuration` のエイリアス（例: `awst as group show my-asg` / `awst as lc show my-lc`）。

#### Resource Explorer

Resource Explorer 2 が有効なアカウント向け。`list-resources` / `search` の薄いラッパー。

```bash
awst resources ls                              # リソース一覧（default view）
awst resources ls --filter 'service:ec2' --csv
awst resources search --type ec2:security-group # リソース検索（最大 1,000 件）
awst resources regions sg                      # SG があるリージョンと件数
awst resources regions --service ec2           # EC2 リソースがあるリージョン
```

#### Application Load Balancer (ALB)

```bash
awst alb ls              # ALB 一覧（Security Groups 含む）
awst alb listener NAME   # リスナー情報（ルールの Conditions / Actions 詳細を含む）
awst alb tg NAME         # ターゲットグループ一覧
awst alb health TG_NAME  # ヘルスチェック結果
awst alb rule LISTENER_ARN  # リスナールール詳細
```

#### IAM

```bash
# ポリシー
awst iam policy ls       # Customer Managed Policies 一覧
awst iam policy show NAME/ARN  # ポリシー詳細
awst iam policy create NAME <file|--document JSON>  # ポリシー作成

# ロール
awst iam role ls         # ロール一覧
awst iam role show NAME  # ロール詳細
awst iam role policies NAME  # アタッチ済みポリシー

# ユーザー
awst iam user ls         # ユーザー一覧
awst iam user show NAME  # ユーザー詳細
awst iam user create NAME [--policy ARN|NAME]...  # ユーザー作成
awst iam user attach-policy NAME POLICY  # ポリシーアタッチ
awst iam user policies NAME  # アタッチ済みポリシー

# アクセスキー
awst iam access-key show NAME    # アクセスキー一覧
awst iam access-key create NAME  # アクセスキー作成
```

#### Secrets Manager

```bash
awst secrets ls                      # シークレット一覧
awst secrets ls --csv                # CSV 形式
awst secrets show NAME               # シークレットメタデータ詳細
awst secrets get NAME                # シークレット値取得
awst secrets get NAME --json         # JSON形式で取得

# シークレット作成（直接実行）
awst secrets create my-api-key --string "abc123xyz"
awst secrets create my-db-creds --json '{"username":"admin","password":"pass"}'
awst secrets create my-cert --file cert.pem --description "SSL certificate"

# シークレット更新（直接実行）
awst secrets update my-api-key --string "new-value"
awst secrets update my-db-creds --json '{"username":"admin","password":"newpass"}'

# シークレット削除（実行予定コマンドのみ表示・実行しない）
awst secrets delete NAME             # 30日間の復旧期間付き削除
awst secrets delete NAME --force     # 即時削除（不可逆）
awst secrets restore NAME            # 削除したシークレットを復元（直接実行）
```

#### CloudFront

```bash
awst cf ls               # ディストリビューション一覧
awst cf domain ID        # 代替ドメイン名（CNAME）
awst cf origin ID        # オリジン一覧
awst cf behavior ID      # キャッシュビヘイビア（TTL、ポリシー含む）
```

#### Route 53

```bash
awst r53 ls              # ホストゾーン一覧
awst r53 records ZONE    # レコード一覧
```

#### EKS

```bash
awst eks list-clusters              # クラスター一覧
awst eks list-clusters --csv        # CSV 形式
awst eks update-kubeconfig NAME     # kubeconfig を更新
awst eks update-kubeconfig NAME --dry-run  # kubeconfig を標準出力に表示
```

#### ECS

```bash
awst ecs cluster ls                            # ECS クラスタ一覧
awst ecs cluster ls --csv                      # CSV 形式
awst ecs cluster show RHEMS-FileStorage-Cluster  # クラスタ詳細
awst ecs service ls RHEMS-FileStorage-Cluster  # サービス一覧（launchType / capacityProviders 含む）
awst ecs service ls RHEMS-FileStorage-Cluster --csv
awst ecs service show RHEMS-FileStorage-Cluster my-service  # サービス詳細（deployments / LB / events）
awst ecs service show RHEMS-FileStorage-Cluster my-service --json
awst ecs task-definition ls                    # タスク定義一覧（family:revision）
awst ecs task-definition ls --family web --status ACTIVE
awst ecs task-definition show web:12           # タスク定義詳細（コンテナ定義 / env / secrets / log 設定）
awst ecs task-definition show web:12 --json
awst ecs container-instance ls RHEMS-FileStorage-Cluster  # EC2 起動タイプのコンテナインスタンス一覧
awst ecs container-instance ls RHEMS-FileStorage-Cluster --csv
awst ecs container-instance show RHEMS-FileStorage-Cluster i-0598e29e871a813bd  # エージェント接続 / リソース / 属性
awst ecs container-instance show RHEMS-FileStorage-Cluster i-0598e29e871a813bd --json
awst ecs task ls RHEMS-FileStorage-Cluster     # クラスタ内のタスク一覧（既定は実行中）
awst ecs task ls RHEMS-FileStorage-Cluster --service web   # サービスのタスクのみ
awst ecs task ls RHEMS-FileStorage-Cluster --status STOPPED  # 停止済みタスク
awst ecs task ls RHEMS-FileStorage-Cluster --family web --csv
```

`td` は `task-definition`、`ci` は `container-instance` のエイリアス（例: `awst ecs td ls` / `awst ecs ci ls my-cluster`）。

#### S3

```bash
awst s3 ls                      # バケット一覧
awst s3 ls --csv                # CSV 形式
awst s3 policy BUCKET           # バケットポリシー（読みやすい形式）
awst s3 policy BUCKET --json    # バケットポリシー（JSON 全文）
```

`policy` はポリシー未設定の場合 `No bucket policy: BUCKET` を表示します。

#### CloudWatch

```bash
awst cw logs                            # ロググループ一覧
awst cw logs --prefix /aws/lambda/      # プレフィックス絞り込み
awst cw logs --csv

awst cw tail /aws/lambda/my-fn                    # 最新ログ（既定 10m）
awst cw tail /aws/lambda/my-fn --since 1h         # 1時間分
awst cw tail /aws/lambda/my-fn --follow           # follow（tail -f 相当）
awst cw tail /aws/lambda/my-fn --pattern ERROR    # フィルタ
awst cw tail /aws/lambda/my-fn --format short

awst cw query /aws/lambda/my-fn -q 'fields @timestamp, @message | limit 20'
awst cw query /aws/lambda/my-fn -q 'stats count()' --since 24h
awst cw query /aws/lambda/my-fn -q '...' --since 2026-10-01T00:00:00 --to 2026-10-02T00:00:00
awst cw query /aws/lambda/my-fn -q '...' --json     # 生 JSON（statistics 込み）
awst cw query /aws/lambda/my-fn -q '...' --timeout 120

awst cw metrics                          # メトリクス一覧
awst cw metrics --namespace AWS/EC2      # namespace 絞り込み
awst cw metrics --csv / --json

awst cw stat AWS/ApplicationELB RequestCount \
  --dim LoadBalancer=app/my-alb/abc123 --start 14d --period 86400 --stat Sum
awst cw stat AWS/EC2 CPUUtilization --dim InstanceId=i-xxx --stat Average --csv
awst cw stat AWS/ApplicationELB RequestCount \
  --dim LoadBalancer=app/my-alb/abc123 --stat Sum --json

awst cw alarms                           # アラーム一覧
awst cw alarms --state ALARM             # 状態で絞り込み
awst cw alarms --csv
awst cw alarm my-alarm                   # アラーム詳細
awst cw alarm my-alarm --json
```

補足:

- `logs` / `alarms` は `log ls` / `alarm ls` の省略形（`alarm <name>` は `alarm show <name>` と同等）
- `--since` / `--to` は `10m` `2h` `1d`（相対）、epoch、ISO8601 を受け付ける（`--to` の相対値は現在時刻からの時刻とみなす）
- `query` は Logs Insights を非同期実行し完了を待つ（タイムアウト既定 60 秒、超過時は `stop-query` でキャンセルして終了）
- `stream ls <log-group>` でログストリーム一覧も取得可能
- `stat` は `aws cloudwatch get-metric-statistics` の wrapper（`--dim` は複数回指定可、`--stat` は `Sum,Average` のようにカンマ区切りで複数指定可、既定 `--start 1h` `--period 300` `--stat Average`）

#### その他

```bash
awst lightsail ls        # Lightsail インスタンス一覧
awst waf webacl ls       # Web ACL 一覧
awst waf webacl show my-waf          # Web ACL 詳細表示（名前 / Id / ARN いずれか）
awst waf ipset ls        # IP set 一覧（既定 scope CLOUDFRONT, us-east-1）
awst waf ipset show my-ipset         # IP set 詳細表示（IP アドレス一覧）
awst waf ipset ls --scope REGIONAL   # リージョナル IP set 一覧（現在のリージョン）
awst waf rulegroup ls    # Rule group 一覧
awst waf rulegroup show my-rule-group # Rule group 詳細表示
awst sg ls               # セキュリティグループ一覧（Region 列付き）
awst sg ls --all-regions # 全リージョンの SG 一覧（ヘッダ1回）
awst sg ls --all-regions --csv
awst sg ls --region ap-northeast-1
awst acm ls              # 証明書一覧
```

### GCP CLI (`gcloudt`)

#### Compute Engine (GCE)

```bash
gcloudt gce ls                      # インスタンス一覧
gcloudt gce ls --csv                # CSV 形式
gcloudt gce show INSTANCE_NAME      # インスタンス詳細
gcloudt gce images                  # イメージ一覧
gcloudt gce templates               # インスタンステンプレート
gcloudt gce groups                  # インスタンスグループ
gcloudt gce group-instances GROUP # グループのメンバー一覧
```

#### VPC Firewall

```bash
gcloudt firewall ls                 # ファイアウォールルール一覧
gcloudt firewall ls --csv           # CSV 形式
gcloudt firewall show RULE_NAME     # ルール詳細
```

#### Service Account

```bash
gcloudt sa ls                       # Service Account 一覧
gcloudt sa ls --csv                 # CSV 形式
gcloudt sa show EMAIL               # 詳細情報
```

#### Cloud Storage (GCS)

```bash
gcloudt gcs ls                              # バケット一覧
gcloudt gcs ls BUCKET_NAME                  # オブジェクト一覧
gcloudt gcs ls --csv                        # CSV 形式

gcloudt gcs cp gs://BUCKET/OBJECT LOCAL     # ダウンロード
gcloudt gcs cp LOCAL gs://BUCKET/OBJECT     # アップロード

gcloudt gcs rm gs://BUCKET/OBJECT           # オブジェクト削除
gcloudt gcs rm gs://BUCKET/PREFIX/ -r       # 再帰削除
```

#### Cloud Load Balancer

```bash
gcloudt clb ls                      # ロードバランサー一覧
gcloudt clb info NAME               # 詳細情報
gcloudt clb certs                   # SSL 証明書一覧（状態: OK / EXPIRING / EXPIRED）
gcloudt clb certs --csv             # SSL 証明書一覧（CSV）
gcloudt clb proxy-certs             # target-https-proxy ごとの証明書紐付けと状態
gcloudt clb proxy-certs --csv       # 同上（CSV）
gcloudt clb addresses               # 予約済み Global/Regional IP 一覧
gcloudt clb ssl-certs               # SSL 証明書（compute、旧方式）
gcloudt clb certificates          # Certificate Manager 証明書一覧
gcloudt clb backend-services        # Backend Service 一覧
gcloudt clb target-proxies          # HTTP/HTTPS Target Proxy 一覧
gcloudt clb cert-maps               # Certificate Manager maps 一覧
gcloudt clb cert-map-entries MAP    # Certificate Manager map のエントリ一覧
```

`certs` / `proxy-certs` の STATUS は証明書の有効期限 (`expireTime`) に基づき、
30 日以内に期限切れのものを `EXPIRING`、期限切れ済みのものを `EXPIRED` と表示する。

#### プロジェクト・ネットワーク・DNS

```bash
gcloudt project describe [PROJECT]  # プロジェクト情報
gcloudt project list                # プロジェクト一覧
gcloudt network ls                  # VPC ネットワーク一覧
gcloudt network subnets             # サブネット一覧
gcloudt network routes              # ルート一覧（簡略化）
gcloudt network routers             # Cloud Router 一覧
gcloudt network nat [ROUTER]        # Cloud NAT 設定
gcloudt dns zones                   # Cloud DNS マネージドゾーン一覧
gcloudt dns records ZONE            # ゾーン内のレコードセット一覧
```

### Tencent Cloud CLI (`tcclit`)

`tccli` ラッパーと `tc-assume` による AssumeRole 認証については [README_tccli.md](docs/tccli.md) を参照。

#### 認証 (tc-assume)

```bash
tcclit login                    # tc-assume login（rhems）
tcclit login --browsh           # tc-assume login --browsh
tcclit open .                   # デフォルトコンソール（要 TENCENTCLOUD_PROFILE）
tcclit open cvm                 # CVM コンソール
tcclit open tke --print-url     # ブラウザを起動せずログイン URL を出力（リモートからローカルブラウザで開く場合等）
tcclit open --servicemap        # 利用可能なサービス一覧
```

#### CAM（認証・権限の確認）

```bash
tcclit cam me          # 現在の caller とロール/ポリシー
tcclit cam account     # アカウントサマリ + AppId
tcclit cam policy ls   # カスタムポリシー一覧
tcclit cam policy show 123456        # ポリシー詳細（ID 指定）
tcclit cam policy show RHEMS-WORKER  # ポリシー詳細（名前指定）
tcclit cam user ls     # サブユーザー一覧
```

`cam me` はロール認証（`CAMRole`）のときロール情報と `ListAttachedRolePolicies` を表示します。

#### Cloud Virtual Machine (CVM)

```bash
tcclit cvm ls           # インスタンス一覧
tcclit cvm ls --csv     # CSV 形式
tcclit cvm types        # 使用可能なインスタンスタイプ一覧
tcclit cvm regions      # 利用可能なリージョン ID 一覧
tcclit cvm start NAME   # インスタンスを起動
tcclit cvm stop NAME    # 実行予定コマンドのみ表示（実行しない）
```

#### Tencent Kubernetes Engine (TKE)

```bash
tcclit tke ls               # クラスター一覧
tcclit tke ls --csv         # CSV 形式
tcclit tke show CLUSTER_ID  # クラスター詳細
tcclit tke nodes CLUSTER_ID # クラスターのノード一覧
tcclit tke nodepools CLUSTER_ID [--csv] # ノードプール一覧
tcclit tke os-images [--csv] # 利用可能な OS イメージ一覧
tcclit tke nodepool-detail CLUSTER_ID NODE_POOL_ID # ノードプール詳細
```

#### Tencent EdgeOne (TEO)

```bash
tcclit teo zones                              # EdgeOne ゾーン一覧
tcclit teo acceleration-domains ZONE_ID       # 加速ドメイン一覧
tcclit teo describe-rules ZONE_ID             # ルールエンジン
```

#### CDN

```bash
tcclit cdn ls                    # CDN ドメイン一覧
tcclit cdn config DOMAIN         # ドメイン設定 (HTTPS 証明書等)
```

#### SSL Certificate

```bash
tcclit ssl search QUERY          # 証明書検索 (ドメイン名・ID)
tcclit ssl show CERT_ID          # 証明書詳細
```

#### Load Balancer (CLB)

```bash
tcclit lb ls                     # ロードバランサー一覧
tcclit lb listeners NAME|ID      # リスナー一覧
tcclit lb rules NAME|ID          # SNI ルール一覧 (ドメイン・証明書 ID)
tcclit lb targets NAME|ID        # バックエンド一覧
```

#### VPC

```bash
tcclit vpc ls                              # VPC 一覧 (vpc-id, name, cidr, default)
tcclit vpc subnet ls                       # サブネット一覧 (subnet-id, vpc-id, name, cidr, zone)
tcclit vpc route ls                       # ルートテーブルのルート一覧 (route-table-id, vpc-id, name, destination, gateway, type, enabled, description)
tcclit vpc sg ls                           # セキュリティグループ一覧 (sg-id, sg-name)
tcclit vpc sg ls --detail                  # 全 SG の Ingress/Egress ルール（awst sg ls --detail と同じブロック形式）
tcclit vpc sg ls --detail --cidr 18.180.232.11         # 指定 CIDR を含むルールのみ
tcclit vpc sg ls --detail --cidr 18.180.232.11 --ingress-only
tcclit vpc sg show SG_ID_OR_NAME           # 1 つの SG のルール（表形式）
```

### Cloudflare CLI (`cft`)

Cloudflare API の読み取り調査用 CLI。公式 `cf` CLI (v1.0.0-rc.4) の薄いラッパーに加え、
Tunnel / Zero Trust (Gateway rules, デバイス, ユーザー) / Log Explorer / D1 / R2 / Logpush /
Workers の API を短いコマンドで照会する。設定変更は原則行わない（Terraform 等で管理）。

`cft` は Cloudflare API の**実行可能なリファレンス実装**としても位置づける。通常実行で API の
動作を確認し、同じコマンドの `--debug` で method / 解決済み URL / query / Content-Type / body を
取得できる。本番コード（Worker / Terraform）は検証済み API または Native Binding を直接使い、
`cft` への実行時依存を持たない。設計仕様と受入基準は [cf-cli/README.md](cf-cli/README.md) を参照。

`--debug` はグローバルオプションで、コマンドの前後・階層途中のどこに指定しても有効
（例: `cft logs datasets show gateway_dns --debug`）。実行予定のリクエスト（method / URL / query /
`Content-Type` / body）を `curl` 形式で stderr に出力し、対象 API を実行しない（dry-run）。
Account ID やリソース名の解決に必要な読み取りだけは実行し、URL には解決済みの値を表示する。
Authorization 等の秘密情報は表示せず、stdout / `--json` の出力を汚染しない。
サブコマンドを持つグループ（`cft logs datasets` 等）は省略時にその階層の help を表示する
（一覧は明示的に `cft logs datasets list` を実行）。

#### 認証

`cft` は認証情報を保存しない。公式 `cf` CLI に委譲する:

- `CLOUDFLARE_API_TOKEN` 環境変数、または `cf auth login`（OAuth）
- アカウントスコープは `CLOUDFLARE_ACCOUNT_ID` 等の環境変数と `cf auth` プロファイルに従う

#### Tunnel

```bash
cft tunnel list                  # トンネル一覧 (name, id, status, type, connections)
cft tunnel show NAME             # 詳細＋コネクション（名前または UUID。曖昧な名前はエラー）
cft tunnel status NAME           # 稼働状態とコネクション
cft tunnel list --json           # cf の JSON をそのまま出力
```

#### Route（Tunnel のプライベートネットワーク経路）

```bash
cft route list                   # tunnel route 一覧 (network, tunnel_id, comment)
```

#### Zero Trust Gateway rules

```bash
cft gateway list                 # Gateway rules 一覧 (precedence, name, action, enabled, traffic, filters, id)
cft gateway list dns             # dns / http / network で絞り込み
cft gateway list http --json
cft gateway dns list             # dns ルール詳細一覧（security category 名称付き、identity 付き）
```

`cft gateway dns list` は `dns.security_category` の数値 ID をカテゴリ名称付きで表示する。
名称は `GET /accounts/{account_id}/gateway/categories`（Zero Trust Read 権限、
CLOUDFLARE_API_TOKEN 使用）から取得し、`~/.cache/cft/`（`CFT_CACHE_DIR` で変更可）にキャッシュする。
API 取得失敗時は [公式ドキュメントのカテゴリ ID 表](https://developers.cloudflare.com/cloudflare-one/traffic-controls/domain-categories/)
由来の静的 fallback を使用し（API 値を優先してマージ）、辞書に無い ID は `Unknown` と表示する。
表示はポリシー単位の複数行形式で、Scope（identity 条件が空なら All users）、
Security Categories（ID + 名称）、Traffic、Filters、ID を含む。

`cft gateway logs <http|dns|network>` は旧互換コマンド（GraphQL 集計。新体系は `cft analytics gateway` /
`cft logs gateway`。http / dns / network の指定は必須）。`cft gateway sessions` は `cft logs sessions` に委譲し、
`cft gateway tls-errors` は TLS 関連の切断理由（接続切断理由に TLS を含む:
CLIENT_TLS_ERROR 等）のみに絞り込む。`cft gateway dns` 一覧は `list` / `ls` を明示する
（暗黙の一覧表示は廃止）。

#### Zero Trust デバイス・ユーザー

```bash
cft device list                  # 登録デバイス一覧 (name, email, model, os, status)
cft user list                    # Access ユーザー一覧 (name, email, status)
```

#### Log Explorer (`cft logs`)

Log Explorer (SQL API) によるログ照会。読み取り専用（設定変更は Terraform で管理）。

```bash
cft logs datasets list              # 有効化済みデータセット一覧 (dataset_id / enabled 付き)
cft logs datasets available         # 利用可能データセット一覧 (設定済み / 利用可能 / 未対応 / 未有効化を区別)
cft logs datasets show DATASET      # データセットの設定詳細
cft logs fields DATASET             # Log Explorer の実フィールド一覧 (Logpush 仕様とは異なる場合あり)
cft logs query DATASET              # 有効化済みデータセットの汎用検索 (SELECT * 相当)
cft logs gateway dns|http|network   # Gateway 判定ログ (SQL)
cft logs sessions                   # WARP ネットワークセッション (TLS error 切断理由の確認など)
cft logs access                     # Access 認可リクエスト
cft logs device posture             # デバイスポスチャ判定
cft logs warp toggle|config         # WARP 切替 / 設定変更イベント
cft logs dex device|application     # DEX デバイス状態 / アプリテスト
cft logs audit                      # 監査ログ (audit_logs_v2 既定。--legacy で旧形式)
```

共通オプション: `--hours N` (既定 24) / `--limit N` (既定 50) / `--json` (SELECT * 相当の全フィールド) /
`--csv` / `--detail` (詳細列) / `--filter FIELD=VALUE` / `--debug` (実行予定 API 呼び出しのみ表示)。

`cft logs sessions` の専用オプション:

```bash
cft logs sessions --tls-errors                      # 切断理由に TLS を含むセッションのみ (CLIENT_TLS_ERROR 等)
cft logs sessions --summary                         # 端末 x SNI 別の総セッション数 / TLS error 数 / 率 / 初回・最終時刻
cft logs sessions --summary --min-error-rate 20     # エラー率 20% 以上のみ
cft logs sessions --user EMAIL --device NAME --sni NAME --close-reason REASON
```

`--summary` は `--limit` を無視し、SQL GROUP BY によるサーバ側集計で算出する
（エラー絞り込み前の全セッションが母数。取得件数上限の影響を受けない）。
`--tls-errors` は SQL 側で `connectionclosereason LIKE '%TLS%'` により LIMIT 前に絞り込む。

対象データセットの構成 (有効化 21 件 / entitlement 外 7 件) は
RHEMS-Zero-Trust リポジトリの `log_explorer.tf` と `docs/observability.md` を参照。
API token には `Logs Read` (+ Zero Trust PII / Audit Logs Viewer ロール) が必要。
API エラー (権限 / entitlement) と空結果 (0 件) は区別して表示する。

#### Analytics (`cft analytics`)

GraphQL Analytics API による Gateway 判定ログの集計照会 (アダプティブグループ、count 付き)。
生ログは `cft logs gateway ...` を使う。

```bash
cft analytics gateway http          # L7 HTTP リクエスト判定
cft analytics gateway dns           # DNS リゾルバ判定 (Decision は数値コード)
cft analytics gateway network       # L4 ネットワーク判定
cft analytics gateway http --action block --hours 48 --limit 100
```

`dns` は resolverDecision を数値コードのまま表示する (block への対応は未検証のため
`--action` での絞り込みは非対応)。block 判定は Log Explorer の実際の判定フィールド
(SQL `resolverdecision` 文字列) を優先する。API token に Account Analytics Read
権限が必要 (Log Explorer 契約は不要)。

#### 再利用可能なコンポーネント (`cft reuse`)

Zero Trust Lists（`cloudflare_zero_trust_list` が管理する reusable components）と
WAF Rules Lists の調査、Zero Trust List の項目置換。REST API 直接照会のため
`CLOUDFLARE_API_TOKEN` が必要。既定は Zero Trust Lists（`--type gateway`）。

```bash
cft reuse lists                          # リスト一覧 (name, type, count, id, description)
cft reuse lists --name tls_dni_dynamic   # リスト名で完全一致フィルタ
cft reuse lists --type waf               # WAF Rules Lists (GET /rules/lists)
cft reuse get tls_dni_dynamic            # リスト詳細
cft reuse items tls_dni_dynamic          # 項目一覧 (value, created_at)
cft reuse update tls_dni_dynamic --item api.example.com --item cdn.example.com
                                         # PUT リクエスト表示のみ (項目を全体置換)
cft reuse update tls_dni_dynamic --item a.example.com --write   # 実際に PUT (不可逆)
cft reuse get tls_dni_dynamic --debug    # 実行予定リクエストのみ表示
```

`update` の body は Worker の `putList` と同じ `{name, description, items:[{value}]}`。
name / description は現在値を保持する。Worker は D1 の desired state を正本として PUT するため、
`cft` から `--write` で置換すると Worker の次回 resync で戻る場合がある。

#### R2 (`cft r2`)

R2 バケットと object の棚卸し（読み取り専用。object の中身は取得しない）。

```bash
cft r2 buckets                                       # バケット一覧
cft r2 bucket tls-dni-logs                           # バケット詳細
cft r2 objects tls-dni-logs --prefix 20261202/ --limit 50
cft r2 objects tls-dni-logs --cursor '<result_info.cursor>'   # 次ページ
cft r2 objects tls-dni-logs --json                   # result / result_info を JSON で出力
```

`result_info.is_truncated=true` の場合は `next_cursor` を stderr に表示する。
object の読み書き・削除は R2 の S3 API または Worker の R2 binding を使う。

#### Logpush (`cft logpush`)

Logpush ジョブの調査（読み取り専用）。

```bash
cft logpush jobs                                 # ジョブ一覧
cft logpush jobs --dataset zero_trust_network_sessions   # クライアント側で絞り込み
cft logpush job 2063950                          # ジョブ詳細
```

`--dataset` は API が `?dataset=` を解釈しないためクライアント側で絞り込む。
`destination_conf` に含まれる `access-key-id` / `secret-access-key` は常にマスクする。

#### Workers (`cft workers`)

Worker の設定・cron・デプロイ履歴・実行ログ・呼び出し集計の調査（読み取り専用）。

```bash
cft workers list                              # script 一覧
cft workers get tls-dni-worker                # 設定と bindings (D1 / R2 / KV / secret)
cft workers cron tls-dni-worker               # Cron Trigger
cft workers deployments tls-dni-worker        # デプロイ履歴
cft workers versions tls-dni-worker           # version 一覧
cft workers logs tls-dni-worker --hours 6 --level error   # Observability telemetry
cft workers metrics tls-dni-worker --hours 24             # GraphQL workersInvocationsAdaptive
```

`workers get` は `secret_text` binding の値を表示しない（`--json` も同様）。
`workers logs` は console ログ等の実行イベントを照会し、`workers metrics` は
リクエスト数 / エラー数 / subrequest 数を集計する。必要権限:
Workers Scripts Read / Workers Observability Read / Account Analytics Read。
デプロイ・bindings・cron の変更は Terraform または `wrangler` で行う。

#### D1 (`cft d1`)

Cloudflare D1 REST API の薄いラッパー。list / info / tables / schema は読み取り専用。
SQL 実行 (`query`) は明示的なユーザー操作。書き込み系 SQL (INSERT / UPDATE / DELETE / CREATE
...) は `--write` フラグが必須 (無い場合はエラー)。

必要権限: API token に `Account -> D1 -> Edit` (query 実行を含む)。
データベース選択の優先順位: 引数 NAME (名前または UUID) → `CFT_D1_DATABASE` (名前) →
`CFT_D1_DATABASE_ID` (UUID)。ソースへの ID ハードコードはしない。

```bash
cft d1 list                              # データベース一覧
cft d1 info logs-db                      # データベース詳細
cft d1 tables logs-db                    # テーブル一覧
cft d1 schema logs-db gateway_sessions   # カラム定義
cft d1 query logs-db "SELECT count(*) FROM gateway_sessions"
cft d1 query logs-db "DELETE FROM gateway_sessions WHERE ..." --write   # 書き込みは --write 必須
cft d1 query logs-db "SELECT 1" --debug  # 実行予定の API 呼び出しのみ表示（実行しない）
```

#### Gateway セッションログの長期蓄積 (`cft gateway sessions` / `tls-errors --db`)

Log Explorer (`zero_trust_network_sessions`) の保持期間は契約依存 (最大 2 年) のため、
長期分析用に D1 へ退避できる。データフロー:

```text
Log Explorer (保持: 契約依存)
  └─ cft gateway sessions export   … rows を JSON 取得
  └─ cft gateway sessions import   … D1 gateway_sessions へ UPSERT
      (sessionid 主キーで重複排除 / watermark + overlap で欠損・再取得に強い)
  └─ cft gateway tls-errors --db … … D1 蓄積ログの CLIENT_TLS_ERROR 集計
```

初期スキーマは [`cf-cli/sql/gateway_sessions.sql`](cf-cli/sql/gateway_sessions.sql)
(gateway_sessions / ingestion_state)。実行は明示的なユーザー操作のみ
(`cft d1 query --write`、D1 コンソール、wrangler 等)。

必要権限: Log Explorer 取得は `Logs Read` + Zero Trust PII (既存と同じ)。
D1 は上記 `D1 -> Edit`。

```bash
cft gateway sessions export --hours 24                  # Log Explorer から JSON 取得
cft gateway sessions import --database logs-db          # D1 へ UPSERT (watermark 管理)
cft gateway tls-errors --db logs-db                     # device / user / SNI 別の TLS エラー集計
cft gateway tls-errors --db logs-db --summary --hours 720  # 日次 time window 付き集計
cft gateway sessions purge --database logs-db --older-than-days 90   # DELETE 文表示 (dry-run)
cft gateway sessions purge --database logs-db --older-than-days 90 --write  # 実行 (不可逆)
```

保持方針:

- D1 は長期蓄積用。生 payload (`raw` 列) を含むが無期限に重複保存はしない
  (sessionid 主キーの UPSERT で重複排除、import は watermark 差分のみ取得)
- 保持期間は運用ポリシーで決定する。`purge --older-than-days N` で明示的に削除する
  (既定 dry-run。`--write` で実行。不可逆操作のため必ず dry-run で SQL を確認する)
- `ingestion_state` テーブルで watermark (最終取得時刻) を管理。
  再取得時は watermark から既定 1 時間 (`--overlap-hours`) 巻き戻して取り直すため
  取り込みの欠損に強い。UPSERT は冪等なので重複は発生しない

既知の制限:

- Log Explorer SQL API にカーソル pagination は無い (LIMIT のみ)。
  取得件数が `--limit` ちょうどの場合は残りがある可能性があるため、
  export / import は stderr に警告を出す。import は再度実行すれば watermark から続きを取得できる
- `cft gateway tls-errors` (「--db」なし) は従来どおり Log Explorer を直照会する

#### 認証コンテキスト (`cft whoami`)

現在の認証コンテキストと接続先 Account の確認（読み取り専用）。

```bash
cft whoami                  # Auth Method / Account ID (解決元) / Account Name /
                            # Token 検証結果 (GET /accounts/{id}/tokens/verify または
                            # GET /user/tokens/verify) / 認証主体
cft whoami --json
```

- Token 検証は公式仕様どおりトークン種別ごとの verify endpoint を使用する
  （アカウントトークン → `/accounts/{account_id}/tokens/verify`、
  ユーザートークン → `/user/tokens/verify`）
- 権限不足 (code=9109 等) は「無効トークン」と区別して表示する
- `CLOUDFLARE_ACCOUNT_ID` と GET /accounts の解決結果の不一致や、
  Account ID 形式 (32 hex) の異常は警告表示する
- API token の実値・Authorization ヘッダは出力しない（`--json` も同様）
- `CLOUDFLARE_API_TOKEN` 未設定時は `cf auth whoami` (OAuth プロファイル) に委譲する

#### API Token 棚卸し (`cft tokens`)

Cloudflare API Token の一覧・詳細照会（読み取り専用。作成・更新・削除・ロールアウトは行わない）。
REST API 直接照会のため `CLOUDFLARE_API_TOKEN` が必要。表形式は
Name / ID / Status / Permissions / LastUsed / Created / Expires（API が返さない項目は `-`）。
秘密値 (token value) は API 応答自体に含まれず、本コマンドでも出力しない。

```bash
cft tokens list                 # アカウントスコープのトークン一覧 (GET /accounts/{account_id}/tokens)
cft tokens list --csv
cft tokens get <token-id>       # 詳細 (Permissions の scopes / Policies 含む)
cft tokens list --user          # ユーザートークン (GET /user/tokens。User API Tokens Read 権限が必要)
cft tokens list --json
```

アカウントスコープの照会には token に API Tokens Read 権限が必要。`--user` は
アカウントスコープの API token では権限不足 (API エラー) になる場合がある
（その場合はエラーメッセージを表示する）。権限不足 / 空結果は区別して表示する。

#### その他

```bash
cft --debug tunnel list          # 実行予定の cf コマンドのみ表示（実行しない）
cft raw tunnels list             # 公式 cf CLI にそのまま委譲
cft api accounts/$ACCOUNT_ID/gateway/categories   # REST API を直接呼び出し（CLOUDFLARE_API_TOKEN 使用）
cft api -X POST accounts/$ACCOUNT_ID/logs/explorer/query/sql \
    --type text/plain --body @query.sql           # Logs Explorer SQL 照会
```

### Slack CLI (`slackt`)

Slack Web API の薄いラッパー (Go 実装)。公式 CLI (`slack`) や Bot/User token の管理は行わず、
認証は環境変数・`--token`・Config Token ストアに委ねます。

#### トークン

| 種別 | 前缀 | 指定方法 |
|---|---|---|
| Bot token | `xoxb-` | `SLACK_BOT_TOKEN` または `--token` |
| User token | `xoxp-` | `SLACK_USER_TOKEN` + `--token-type user` |
| App Configuration Token | `xoxe.xoxp-` | `~/.config/slackt/config-token.json` (0600, 自動 rotate) または `SLACK_CONFIG_TOKEN` + `SLACK_CONFIG_REFRESH` |

Config Token (App Manifest API 専用) は **12 時間で失効**します。`slackt` は有効期限の
5 分前に `tooling.tokens.rotate` で自動更新し、`token` / `refresh_token` の対を
0600 のファイルへ atomic (temp + rename) に保存します。並行実行時の二重 rotate は
flock (ロックファイル) で防止します。手動更新は `slackt auth refresh`。
トークン実値はどの出力にも表示されません。

```bash
export SLACK_BOT_TOKEN=xoxb-...   # 実値は .envrc (direnv) で管理
```

#### 認証・ユーザー・チャンネル

```bash
slackt auth test                        # トークン検証 (team_id, user_id 等を表示)
slackt channels list --csv              # チャンネル一覧 (pagination 自動)
slackt channels create ops-alerts --private
slackt channels members #ops-alerts     # チャンネル名から ID へ自動解決
slackt users list
slackt users get takeshita
```

#### メッセージ

```bash
slackt messages send --channel C012345 --text "hello"
slackt messages send --channel ops-alerts --text "hello" --thread-ts 1710000000.000100
slackt messages update --channel C012345 --ts 1710000000.000100 --text "updated"
```

#### App Manifest (Config Token 必須)

```bash
slackt apps export  --app-id A012345
slackt apps validate --manifest manifest.json --app-id A012345
slackt apps create  --manifest manifest.json   # oauth_authorize_url の承認は人間がブラウザで行う
slackt apps update  --manifest manifest.json --app-id A012345
```

- `manifest` は JSON のみ対応 (YAML は事前に `yq -o=json` 等で変換)
- `apps update` の前に `apps export` で差分を確認すること (slack-api Skill のルール)
- 削除系 (`apps.manifest.delete` 等) は破壊的操作のため提供しない

#### 汎用 API 呼び出し

```bash
slackt api conversations.info channel=C012345 include_num_members=true
slackt api chat.postMessage --data-json '{"channel":"C012345","text":"hi"}'
```

#### 挙動

- `--json`: 生レスポンス JSON をそのまま出力。既定では主要フィールドのみ表示
- pagination は cursor を自動追跡 (`-n` で最大件数指定可)
- HTTP 429 は `Retry-After` に従って最大 3 回リトライ
- `ok:false` は exit code 1 で終了し、エラー名を stderr に出力
- exit code: `0` 成功 / `1` API エラー / `2` 使い方・設定エラー / `3` トランスポートエラー (ネットワーク・タイムアウト)。トランスポート層の復旧は行わない

## プロジェクト構造

各ツールは `bin/<name>` が第1引数で `commands/` 以下の実行可能スクリプトを呼び出します。サブコマンドの一覧は各スクリプトの `help` でも確認できます。

```
cloud-cli/
├── aws-cli/
│   ├── bin/awst
│   ├── commands/     # ec2, eks, iam, secrets, resources, alb, r53, billing, …
│   └── skills/       # ドメイン別 Skill（例: billing）
├── g-cli/
│   ├── bin/gcloudt
│   └── commands/     # gce, firewall, sa, gcs, clb, project, network, dns, …
├── tc-cli/
│   ├── bin/          # tcclit, tccli（tc-assume 連携）
│   └── commands/     # cam, cvm, vpc, teo, cdn, ssl, lb
├── cf-cli/
    ├── bin/cft
    ├── commands/     # tunnel, route, gateway, logs, analytics, device, user
    └── tests/        # fixture テスト (run_tests.sh)
└── slack-cli/        # Go 実装 (Go 1.22+)
    ├── bin/slackt    # launcher (ソース更新時に自動再ビルド)
    ├── main.go 等    # サブコマンド実装
    └── internal/slackapi/  # Web API クライアント・Config Token ストア (単体テスト付き)
```

Agent がコードを変更する際の規則とディレクトリの詳細は [AGENTS.md](AGENTS.md) を参照してください。

## セキュリティ

セキュリティに関するベストプラクティスや脆弱性の報告方法については、[SECURITY.md](docs/SECURITY.md) を参照してください。

**重要**: このツールは認証情報を保存・管理しません。認証は各クラウドプロバイダーの CLI ツール（`aws`, `gcloud`, `tccli`）および Tencent Cloud の場合は `tc-assume` によって処理されます。

## ライセンス

MIT License - 詳細は [LICENSE](LICENSE) ファイルを参照してください。

