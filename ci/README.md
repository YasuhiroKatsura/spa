# sample-spa: CI/CD

## 全体方針

### 実行環境
| Phase | 実行環境 | 用途 | トリガ |
|---|---|---|---|
| pre-commit | Local端末 | Localでのlint、検証、テスト | git commit |
| CI | Gitlab | lint、検証、テスト | git push / MR |

### 基本的な考え方
- pushやMRのタイミングでこけまくると開発スピードが落ちるので、pre-commitを導入し、コードの不備を極力Local環境で検知できるように設計する（Shift Left）。
- CIはGitlab-CIを採用する。
  CDはfrontend/backend/infraそれぞれに適した実行環境を採用する。
- pre-commit段階でlint、検証、テストを行っているが、マージ直前にも改めて確認する。
  このため、MRのタイミングでも同様の処理をCIパイプラインにて実行する。

## 初期設定・各種コマンド
pre-commitを有効化するために、git clone後以下を実行。
```bash
$ pwd
<work directory>\sample-spa

$ git config --local --unset-all core.hooksPath # リポジトリのGit Hooks保存先パス設定を削除

$ pre-commit install # リポジトリのGit Hooks保存先パス設定を初期化

$ pre-commit install-hooks # hook用のライブラリダウンロード
```

動作確認時には以下のコマンドを実行。
```bash
$ pre-commit run # Stageファイルのみを対象に実行

$ pre-commit run --all-files # 全ファイルを対象に実行
```

### CI/CDディレクトリ構成
```text
.
├── ci/
│   └── scripts/ # jobの中で呼び出される処理スクリプト
│   └── backend-ci.yaml # backend関連のCI実装
│   └── frontend-ci.yaml # frontend関連のCI実装
│   └── infra-ci.yaml # terraform/ansible関連のCI実装
├── .gitlab-ci.yaml # gitlab ciのメインファイル
└── .pre-commit-config.yaml # pre-commitのメインファイル
```

## Terraform CI/CD設計方針

### 実行環境

| Phase | 実行環境 | 用途 | トリガ |
|---|---|---|---|
| CI | GitLab Managed Runner | gitleaks、tflint、terraform fmt、terraform validate | MR |
| CI (dev) | GitLab Managed Runner | dev環境のplan | Terraform変更を含むmain以外へのpush |
| CD (dev/prd) | GitLab Managed Runner | 変更環境のplan | mainへのpush |
| CD (dev) | GitLab Managed Runner | dev環境のapply | dev関連の変更後、plan成功時 |
| State (dev/prd) | HCP Terraform | workspaceごとのstate管理 | Terraform CLIから利用 |

### 基本的な考え方
- mainへのpush後、変更された環境だけplanを実行する。共通moduleの変更時はroot moduleを持つ全環境をplanする。devに変更があればplan成功後にdevへ自動applyする。
  - main以外のブランチへTerraform変更をpushした場合は、dev環境のplanだけを実行する。applyは実行しない。
  - `terraform/env/dev`applyは手動承認なしで実行する。`ci/scripts/tf_ci.sh apply`の`terraform apply -auto-approve`が承認プロンプトを省略する。
  - `terraform/env/prd`はplanのみで、applyは自動実行しない。
- devのapplyはGitLab Runnerを唯一の起動元とする。二重実行を防ぐため、HCP Terraformのdev workspaceではVCS連携を解除し、古いWebhook/API起動も無効化する。
- HCP TerraformのworkspaceはCLI-driven workflowにし、Execution ModeをRemoteにする。GitLab RunnerからTerraform CLIでrunを開始し、Terraformの実処理とAWSへの変更はHCP Terraform側で行い、HCP Terraformがstateを管理する。
  - Terraformの`cloud`設定とworkspaceは維持する。HCP TerraformへのtokenはGitLab CI変数として渡す。
  - AWS認証情報やTerraform変数はHCP workspaceまたはVariable Setに設定し、RunnerへAWS認証情報を直接持たせない。
- Slackのリソース管理LambdaはHCP Terraform APIでdev workspaceのresource flagを更新した後、GitLab Pipelineをtriggerする。trigger pipelineはworkspaceの値でplan/applyを実行する。
- mainを保護し、MR pipelineが成功した変更だけをマージできるようにする。mainへ直接pushできる設定の場合、MRのCI成功をデプロイ条件として保証できない。
- HCP Terraformのworkspaceは環境ごとに分ける。

### Stage設計
| Phase | Stage | 実行処理 | トリガ |
|---|---|---|---|
| pre-commit | - | gitleaks, tflint・terraform validate（変更環境。共通module変更時は全環境）, terraform fmt | git commit |
| CI | lint | gitleaks, tflint（全環境）, terraform fmt, terraform validate（全環境） | MR |
| CI (dev) | plan | terraform plan | Terraform変更を含むmain以外へのpush |
| CD (dev/prd) | plan | terraform plan | mainへのpush（変更環境または共通moduleの変更） |
| CD (dev) | apply | terraform apply -auto-approve | devまたは共通moduleの変更後、dev plan成功時 |


## Frontend CI/CD設計方針

### 実行環境

| Phase | 実行環境 | 用途 | トリガ |
|---|---|---|---|
| CD |  | AWS環境へのdeploy | git merge |

### 基本的な考え方
-

### Stage設計
| Phase | Stage | 実行処理 | トリガ |
|---|---|---|---|
|  |  |  |  |

## Backend CI/CD設計方針

### 実行環境

| Phase | 実行環境 | 用途 | トリガ |
|---|---|---|---|
| CD |  | AWS環境へのdeploy | git merge |

### 基本的な考え方
-

### Stage設計
| Phase | Stage | 実行処理 | トリガ |
|---|---|---|---|
|  |  |  |  |

## Tips
### pre-commitが動かない場合
- VS CodeのCommitボタンを押してもpre-commitがhookされない場合がある。
  コマンドで`git commit`を実行すると普通にhookされる。
  - 原因: pre-commitが裏で実行しているSQLite接続時にクラッシュしている。
    - pre-commitを実行するとPythonが`sqlite3.dll`というDLLを呼ぶ仕様になっている。
    AnacondaとAWS CLI両方に同名のDLLが含まれているため、PATHでの探索の結果AWS CLIのディレクトリを先に読むと、互換性のないDLLを呼んでしまいエラーとなる。

    PATH上でAWS CLIのsqlite3.dllがAnacondaのDLLより先に読み込まれているとそうなる。
  - 対策: PythonにAnacondaのDLLをAWS CLIより先に読ませる。具体的な設定は以下の通り。
    1. 以下を実行する。
      ```bash
      $ pre-commit install --overwrite
      ```
    2. Windowsで環境変数を編集し、`C:\Users\<User>\anaconda3\Library\bin`を`C:\Program Files\Amazon\AWSCLIV2\`より先に設定する。
      システム環境変数→ユーザ環境変数の順で呼ばれるので注意。
