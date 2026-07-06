# Microsoft 365 Message Center Report Asset - MCP Edition

MCP Server for Enterprise から Message Center を取得して、そのまま HTML レポートにする最小構成です。

## ファイル

- [message-center-report-mcp.ps1](message-center-report-mcp.ps1)
  - MCP 取得と HTML 生成を 1 本で実行
- [message-center-report-mcp.html](message-center-report-mcp.html)
  - 生成結果

## 実行

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\message-center-report-mcp.ps1 -TenantId <tenant-id>
```

必要なら以下を追加します。

```powershell
-RelevanceHighOnly
-UrgencyOnly
-RecentDays 30
```

## 前提

- Microsoft MCP Server for Enterprise がテナントで有効
- delegated permission: `MCP.ServiceMessage.Read.All`
- Microsoft 365 管理ロール: `Message Center Reader` 以上
