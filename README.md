# Message Center Report Demo Workspace

Microsoft 365 Message Center の通知を HTML レポート化するためのデモ用ワークスペースです。
Graph API 版と MCP 版の2系統を同じリポジトリで管理しています。

## Scope

- API 版: Microsoft Graph 直接取得でレポート生成
- MCP 版: MCP Server for Enterprise 経由でレポート生成
- 比較実行: API/MCP を連続実行して出力有無とサイズを確認

## Directory Structure

```text
.
|-- .github/
|   |-- prompts/
|   |   |-- generate-message-center-report-api.prompt.md
|   |   |-- generate-message-center-report-mcp.prompt.md
|   |   `-- README.md
|   `-- skills/
|       |-- message-center-report/
|       |-- message-center-report-mcp/
|       `-- README.md
|-- message-center-report-api/
|   |-- message-center-report-api.ps1
|   |-- README.md
|   `-- message-center-report-api*.html
|-- message-center-report-mcp/
|   |-- message-center-report-mcp.ps1
|   |-- README.md
|   `-- message-center-report-mcp*.html
|-- run_compare_tests.ps1
|-- .gitignore
`-- README.md
```

## Directory Roles

- `.github/prompts/`
  - 単発ではなく繰り返し使う実行指示（prompt files）を配置
- `.github/skills/`
  - 手順・補助スクリプト・運用知見を再利用する skill 資産を配置
- `message-center-report-api/`
  - Graph API 直接取得でレポートを生成する実装とドキュメント
- `message-center-report-mcp/`
  - MCP 経由取得でレポートを生成する実装とドキュメント
- `run_compare_tests.ps1`
  - API 版/MCP 版を連続実行し、出力有無とサイズを比較
- `.gitignore`
  - 生成 HTML を Git 管理対象外にする

## Prerequisites

- PowerShell 7 (`pwsh`)
- Azure CLI (`az`)
- `az login` 済み
- 必要権限
  - Graph API permission: `ServiceMessage.Read.All`
  - Microsoft 365 管理ロール: `Message Center Reader` 以上

## Quick Start

### API 版

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\message-center-report-api\message-center-report-api.ps1
```

### MCP 版

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\message-center-report-mcp\message-center-report-mcp.ps1
```

### 比較実行

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\run_compare_tests.ps1
```

## Output Policy

- 既定ではタイムスタンプ付きの新規 HTML を出力します。
- 生成 HTML は `.gitignore` により push 対象から除外します。

## Security Notes

- アクセストークンや認証情報はファイルへ保存しない運用を前提としています。
- public へ push する場合は、機微情報とローカル設定の混入を必ず再確認してください。

## Related Docs

- `message-center-report-api/README.md`
- `message-center-report-mcp/README.md`
