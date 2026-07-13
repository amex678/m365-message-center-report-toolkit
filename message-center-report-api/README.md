# Microsoft 365 Message Center Report Asset

このフォルダは、Microsoft 365 Message Center の告知を Microsoft Graph から取得し、管理者向け HTML レポートとして出力する運用資産です。

## 目的

- Message Center の全量アイテムを API で取得する
- 重要度、期限、サービス、管理ロール候補を含めて可視化する
- 管理者がそのまま初動判断できるレポートを生成する

## 含まれる資産

- [message-center-report-api.ps1](message-center-report-api.ps1)
  - Microsoft Graph からデータ取得
  - 優先度、Relevance、担当ロール候補、推奨アクションを付与
  - タブ、ソート、期間フィルター付き HTML を生成
- [message-center-report-api.html](message-center-report-api.html)
  - 最新の生成結果

## 前提条件

- Windows PowerShell または PowerShell 7
- Azure CLI (`az`)
- Microsoft Graph PowerShell (`Microsoft.Graph.Authentication`) ※未導入時はスクリプトが自動インストールを試行
- `az login` 済みであること
- 実行ユーザーに以下が必要
  - Graph API permission: `ServiceMessage.Read.All`
  - Microsoft 365 管理ロール: `Message Center Reader` 以上

## 認証方式

- 既定は Microsoft Graph PowerShell 認証 (`Connect-MgGraph`) を使用します。
- 既定認証に失敗した場合は Azure CLI トークン方式へ自動フォールバックします。
- `-AccessToken` を指定した場合はトークン方式を優先します。

## 実行方法

既定動作:

- `-OutputPath` 未指定時は、毎回タイムスタンプ付きの新規HTMLを作成します（上書きしません）。
- 固定ファイルを更新したい場合のみ `-OutputPath` を明示指定してください。

直接実行（推奨）:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\message-center-report-api\message-center-report-api.ps1
```

固定ファイル名で出力する場合:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\message-center-report-api\message-center-report-api.ps1 -OutputPath .\message-center-report-api\message-center-report-api.html
```

### 全件表示レポートを生成

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\message-center-report-api.ps1
```

### Relevance = High のみで生成

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\message-center-report-api.ps1 -RelevanceHighOnly
```

### UrgencyScore >= 50 のみで生成

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\message-center-report-api.ps1 -UrgencyOnly
```

### 直近更新 N 日に絞って生成

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\message-center-report-api.ps1 -RecentDays 30
```

### 明示的にアクセストークンを渡す場合

```powershell
$token = az account get-access-token --resource-type ms-graph --query accessToken -o tsv
pwsh -NoProfile -ExecutionPolicy Bypass -File .\message-center-report-api\message-center-report-api.ps1 -OutputPath .\message-center-report-api\message-center-report-api.html -AccessToken $token
```

## API 方式の権限チェック (短縮版)

1. Azure CLI ログイン確認

```powershell
az account show --query "{tenantId:tenantId, user:user.name}" -o table
```

2. Graph トークン取得確認

```powershell
az account get-access-token --resource-type ms-graph --query accessToken -o tsv | Measure-Object -Character
```

3. Message Center API 到達確認 (`403` の場合は権限不足)

```powershell
$token = az account get-access-token --resource-type ms-graph --query accessToken -o tsv
Invoke-RestMethod -Uri "https://graph.microsoft.com/v1.0/admin/serviceAnnouncement/messages?$top=1" -Headers @{ Authorization = "Bearer $token" }
```

4. 必要権限
- Graph API permission: `ServiceMessage.Read.All`
- Microsoft 365 管理ロール: `Message Center Reader` 以上

## 現在のレポート仕様

### 取得

- Graph beta endpoint を使用
- `?$top=100&$skip=n` でページングして全量取得
- 重複 ID は除外

### HTML レポート

- 概要 / 優先対応 / 明細 のタブ切替
- テーブルヘッダーのクリックソート
- 明細タブで以下の期間フィルター
  - 期限 / 最終更新日
  - From / To
  - 7日 / 30日 / 90日 / 全期間
- 明細は折りたたみ形式
  - 初期表示は短いサマリー
  - 開くと詳細アクション、Category、Severity、Relevance、最終更新日を表示

### 分析列

- Priority: `P1 / P2 / P3`
- UrgencyScore
- Relevance
- Service
- 担当ロール候補
- 推奨アクション

## 推奨アクションの考え方

推奨アクションは固定文ではなく、以下を組み合わせて生成しています。

- Category
  - `planForChange`
  - `preventOrFixIssue`
- 期限までの日数 / 期限超過
- タイトル・本文キーワード
  - `retirement`, `action required`, `dns`, `tls`, `token`, `cve`, `graph api`, `powershell` など
- サービス種別
  - Teams, Exchange Online, SharePoint Online, OneDrive, Intune, Copilot, Purview など

そのため、運用寄りの具体アクションが出る設計です。

例:

- CAB 向け変更チケット化
- 検証テナントでの事前確認
- Azure Monitor での切替後監視
- Defender / Sentinel での検知条件追加
- Runbook 更新
- 段階展開 (`5% -> 25% -> 100%`)

## 担当ロール候補の考え方

以下をベースに自動付与しています。

- M365 サービス管理者
- Teams 管理者
- Exchange 管理者
- SharePoint 管理者
- Intune 管理者
- 情報保護 / コンプライアンス管理者
- ID / 認証基盤担当
- ネットワーク担当
- SOC / CSIRT
- 運用自動化担当

## 既知の注意点

- Azure CLI でサインインしていない場合は実行に失敗する
- 一部テナントでは Graph beta の応答内容が変わる可能性がある
- Relevance は API の明示値がない場合、派生ロジックで補完している

## 今後の拡張候補

- 担当ロール別フィルター
- P1/P2/P3 クイックフィルター
- CSV / Excel 出力
- 特定サービス別の個別レポート生成
- Teams / Outlook 共有向け要約ページ生成
