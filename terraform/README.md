# sample-spa: Terraform

## 初期設定・各種コマンド
git clone後以下を実行。
```bash
$ pwd
<work directory>\sample-spa\terraform\env\dev

$ terraform init
```

## Terraform設計方針

### Terraform Module設計
- `terraform/env/<環境>` をroot moduleとする。dev環境しかないけどええねん。
- 複数のリソースや環境から一貫した設定で参照されるリソースのみmoduleとして実装し、カプセル化する。
  これらは`terraform/modules`に分離する。
  それ以外はモジュール化せず、rootで管理する。
  - 例: VPC、Subnet、IAM、Security Group
  - module化するとterraformに明るくない人間が変数をいじるだけで運用・保守できるというメリットはあるが、一方で詳細設定が複数ファイルに分散するため追いかけるのが辛くなる。
  個人開発なので極力moduleは使わない。
- AI が勝手にAWS触れてしまうのでローカル環境にはaws credentialsを配置しない。
  - AWSへのdeployはCICDパイプラインで実行する。

### Terraformディレクトリ構成
```text
.
└── terraform/
    ├── env/
    │   └── dev/
    │       └── templates/ # json形式のポリシーを格納
    │       └── .terraform.lock.hcl
    │       └── 00_backend.tf
    │       └── 01_call_modules.tf # モジュール呼び出し
    │       └── 01_variables.auto.tfvars # モジュール呼び出し時のパラメータ設定
    │       └── 01_variables.tf # モジュール呼び出し時の変数定義
    │       └── 02_api.tf # ECS関連の実装
    │       └── 02_database.tf # RDS関連の実装
    │       └── 02_frontend.tf # Frontend用S3関連の実装
    │       └── 02_variables.auto.tfvars # root moduleのパラメータ設定
    │       └── 02_variables.tf # root moduleの変数定義
    └── modules/
        ├── iam/ # IAM関連の共通化
        ├── self_signed_cert/ # 自己署名証明書の作成
        ├── sg/ # Security Group関連の共通化
        └── vpc/ # VPC, Subnet関連の共通化
```

### Terraformセキュリティ方針
- 秘匿情報はHCP TerraformにSecretとして持たせる。ハードコーディングはNG。
- Slack署名シークレットとGitLabトリガートークンは、HCP Terraformの`dev` workspaceにそれぞれ別のSensitiveなTerraform変数として設定する。
  - `resource_manage_slack_signing_secret`
  - `resource_manage_gitlab_trigger_token`
- HCP Terraform API tokenもSensitiveなTerraform変数`resource_manage_hcp_token`として設定する。Lambdaが`okamura/dev`のTerraform変数を読み書きできる権限を付与する。
- HCP Terraformのorganization名とworkspace名は`01_variables.auto.tfvars`の`common`で設定する。

## AWSリソース設計方針

### Frontend配信
- ALB→VPC Endpoint→S3の構成をとる。CloudFrontはリッチすぎるので利用しないがちょっと興味あり。
- 接続先FQDNにはALBのデフォルトDNS名を使う。TerraformのTLS Providerで自己署名証明書を作成し、ACMにインポートしてALBのHTTPSリスナーに設定する（ブラウザーでは証明書の警告が表示される）。
  - 最も費用を抑えられる構成。
    独自のドメイン発行をする場合名前の維持、DNS Host Zoneの利用料金にコストがかかる。
  - HTTPアクセスはALBでHTTPSへリダイレクトする。
- S3のフロントエンドはhost headerで宛先バケットを判断しているので、listener ruleでhost headerがバケット名を含むように書き換える。
- ヘルスチェックはlisterner ruleを介さないのでhost headerの書き換えが適用されない。
  よってS3は300, 400台の応答を返すので、2xx～4xxを正常応答として扱う。
- フロントエンド配信ALBでは認証を行わない。サインインはSPAがMicrosoft Entra IDで行う。

### API提供
- API Gateway HTTP API→VPC Link→内部ALB→ECSの構成をとる。
- API Gateway JWT AuthorizerでMicrosoft Entra IDアクセストークンの署名、issuer、audience、有効期限を検証する。すべてのAPIルートに`auth_entra_conf.api_scope`のスコープを要求する。
- `auth_entra_conf.api_audience`にはEntra IDでAPIとして公開したアプリケーションのaudienceを、`api_scope`にはトークンの`scp`クレームに含まれるスコープ名を設定する。SPAにはAPI用アクセストークンを`Authorization: Bearer`で送信させる。
- API GatewayのCORSはフロントエンドALBのHTTPSオリジンだけを許可する。
- API Gatewayとフロントエンドの実リソースを使う場合は`resource_flag_api_stack_enabled`と`resource_flag_frontend_edge_enabled`を有効化する。API Gateway/VPC Link/ALBには利用料金が発生するため、停止用フラグは有効化しない設定のままとする。
- コンテナイメージには`amazoncorretto:21-alpine`を採用する。
  - SpringBoot開発におけるデファクトスタンダード。軽量。
  - AWSによる無償LTSサポートあり。
  - より軽量なdistrolessも興味はあるが運用性が落ちるため優先度を下げた。

### Database
- RDS Aurora PostgreSQLを採用。

### Microsoft Entra ID設定
- Entra IDにAPIアプリ登録を作成して、アクセストークン用のscope（例: `access_as_user`）を公開する。APIの`aud`に一致する値をTerraformの`auth_entra_conf.api_audience`に設定する。
- SPAアプリ登録にはSPA platformと開発/本番のリダイレクトURIを登録し、`.env`にテナントID、SPAのクライアントID、公開したAPI scopeを設定する。SPAにclient secretは持たせない。
- Terraform適用後に出力されるAPI URLを`NUXT_PUBLIC_API_BASE_URL`に設定してフロントエンドをビルドする。ALBのDNS名を使う構成では、そのURLをEntra IDのリダイレクトURIおよびCORS originとして登録・確認する。
- 旧CognitoリソースがTerraform stateに存在する場合、この構成への適用でUser Poolも削除される。既存ユーザーが必要なら、移行・保全を確認するまでapplyしない。


## AWSリソース停止・削除方針
- 利用しない期間は、個別のstring変数でrunning costが発生するリソースを削除する。
- 各フラグはHCP Terraformの`dev` workspaceで、`"true"`または`"false"`のstring値を持つ個別のTerraform変数として管理する。以前の`resource_flags` object変数は削除する。
- リポジトリの`02_variables.auto.tfvars`にはフラグの値を持たせず、HCP Terraformのworkspaceで値を管理する。
- Slack操作ではLambdaがHCP Terraform APIでworkspace変数を更新してから、GitLab Pipelineを起動する。Pipelineは更新済みのworkspace変数でplan/applyする。
- `/show-flags`は5つのフラグをSlackに表示する。`/set <resource_flag_name> <true|false>`は指定したフラグを更新してPipelineを起動する。
- `/delete-all`は5つすべてを`"false"`にしてPipelineを起動する。Auroraの最終スナップショットは現在の設定でスキップされ、S3バケットも削除対象になるため、データは失われる。
- Slack Appの`/delete-all`、`/show-flags`、`/set`のRequest URLは、API Gatewayの`POST /save-resource-cost` endpointに設定する。

### 各フラグ変数

| 変数 | 説明 | 備考 |
| --- | --- | --- |
| `resource_flag_api_tasks_enabled` | ECS Serviceを作成・削除するstringフラグ | `"true"`または`"false"`。RDSが有効な場合にのみServiceを作成する |
| `resource_flag_api_stack_enabled` | API Gateway、JWT Authorizer、VPC Link、API用ALBと関連リソースを作成・削除するstringフラグ | `"true"`の場合は`resource_flag_frontend_edge_enabled`も`"true"`にする |
| `resource_flag_frontend_edge_enabled` | Frontend用ALB、S3 VPC Endpoint、ACM証明書と関連リソースを作成・削除するstringフラグ | `"true"`の場合は`resource_flag_s3_enabled`も`"true"`にする |
| `resource_flag_s3_enabled` | Frontend用S3バケットとバケット設定を作成・削除するstringフラグ | 削除時はバケット内オブジェクトも失うため、原則`"true"`を維持する |
| `resource_flag_rds_enabled` | Aurora cluster、instance、DB subnet groupと、必要に応じてECS Task Definition / Serviceを作成・削除するstringフラグ | ステートフルリソース。削除前にバックアップと復元手順を確認する |

### 通常の停止・起動で使うフラグの組み合わせ

通常の停止では不要な課金リソースを削除し、既存S3バケットを保持する。Slackの`/delete-all`はこの例とは異なり、すべてのフラグを`"false"`にしてS3も削除対象にする。

```hcl
resource_flag_api_tasks_enabled     = "false"
resource_flag_api_stack_enabled     = "false"
resource_flag_frontend_edge_enabled = "false"
resource_flag_s3_enabled            = "true"
resource_flag_rds_enabled           = "false"
```

起動時は通常稼働する構成へ戻す。

```hcl
resource_flag_api_tasks_enabled     = "true"
resource_flag_api_stack_enabled     = "true"
resource_flag_frontend_edge_enabled = "true"
resource_flag_s3_enabled            = "true"
resource_flag_rds_enabled           = "false"
```

この起動例では、ECS APIとFrontend、API Gateway、ALBは稼働するが、RDSはデータ未投入のため現在の設定のまま無効とする。

### 変数間の依存関係

- `resource_flag_api_tasks_enabled="true"`かつ`resource_flag_rds_enabled="false"`の場合、ECS Serviceは作成されない。
- `resource_flag_rds_enabled="false"`の場合、DB接続情報を含むECS Task Definitionも削除される。
- `resource_flag_api_stack_enabled="true"`の場合、FrontendのCORS設定にFrontend ALBが必要なため`resource_flag_frontend_edge_enabled="true"`が必要。
- `resource_flag_frontend_edge_enabled="true"`の場合、FrontendがS3からコンテンツを配信するため`resource_flag_s3_enabled="true"`が必要。
- `resource_flag_s3_enabled="false"`は、バケットが空であってもバージョンやオブジェクトの設定によって削除に失敗する可能性がある。既存バケットを残す場合は常に`resource_flag_s3_enabled="true"`とする。
