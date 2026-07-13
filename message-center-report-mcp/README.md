# Microsoft 365 Message Center Report Asset - MCP Edition

MCP Server for Enterprise から Message Center を取得して、そのまま HTML レポートにする最小構成です。

## ファイル

- [message-center-report-mcp.ps1](message-center-report-mcp.ps1)
  - MCP 取得と HTML 生成を 1 本で実行
- [message-center-report-mcp.html](message-center-report-mcp.html)
  - 生成結果

## 実行

既定動作:

- `-OutputPath` 未指定時は、毎回タイムスタンプ付きの新規HTMLを作成します（上書きしません）。
- 固定ファイルを更新したい場合のみ `-OutputPath` を明示指定してください。

直接実行（推奨）:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\message-center-report-mcp\message-center-report-mcp.ps1
```

固定ファイル名で出力する場合:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\message-center-report-mcp\message-center-report-mcp.ps1 -OutputPath .\message-center-report-mcp\message-center-report-mcp.html
```

必要に応じて、Azure CLI から取得したトークンを明示指定できます。

```powershell
$token = az account get-access-token --scope api://e8c77dc2-69b3-43f4-bc51-3213c9d915b4/.default --query accessToken -o tsv
pwsh -NoProfile -ExecutionPolicy Bypass -File .\message-center-report-mcp\message-center-report-mcp.ps1 -OutputPath .\message-center-report-mcp\message-center-report-mcp.html -AccessToken $token
```

必要なら以下を追加します。

```powershell
-RelevanceHighOnly
-UrgencyOnly
-RecentDays 30
```

## 前提

- Azure CLI (`az`) がインストールされ、`az login` 済み
- Microsoft MCP Server for Enterprise がテナントで有効
- delegated permission: `MCP.ServiceMessage.Read.All`
- Microsoft 365 管理ロール: `Message Center Reader` 以上
