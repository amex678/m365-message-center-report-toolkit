---
name: message-center-report-mcp
description: 'Generate or refresh a Microsoft 365 Message Center report through Microsoft MCP Server for Enterprise. Use when you want to fetch Message Center items via MCP, produce an admin-friendly HTML report, filter by urgency or relevance, or reuse the MCP-backed reporting workflow in this workspace. Triggers: message center report mcp, MCP Server for Enterprise, serviceAnnouncement MCP, Graph MCP report, M365 admin MCP report, urgent report mcp, relevance high report mcp.'
argument-hint: 'Describe the desired mode such as all items, relevance high only, urgency only, or recent days.'
user-invocable: true
---

# Message Center Report MCP

## When To Use

- Microsoft 365 Message Center の告知を MCP 経由で取得したい
- 既存の MCP 版 HTML レポートを最新化したい
- `All Items` / `Relevance = High` / `UrgencyScore >= 50` を切り替えたい
- 期限や最終更新で絞れる管理者向けレポートを使いたい

## What This Skill Uses

- Workspace root script: [message-center-report-mcp.ps1](../../../message-center-report-mcp/message-center-report-mcp.ps1)
- Output HTML: [message-center-report-mcp.html](../../../message-center-report-mcp/message-center-report-mcp.html)
- MCP-backed report folder: [message-center-report-mcp](../../../message-center-report-mcp)

## Procedure

1. Confirm the user wants to refresh or generate the MCP-backed Message Center report.
2. Choose execution mode:
   - default: all items
   - `-RelevanceHighOnly`: relevance high only
   - `-UrgencyOnly`: urgency score >= 50 only
   - `-RecentDays <n>`: restrict analysis set by last modified date
3. Run [run-report.ps1](./scripts/run-report.ps1) with the appropriate switches.
4. If authentication is required, use device code sign-in and retry.
5. Confirm the generated HTML exists and summarize:
   - total items
   - visible mode
   - notable counts such as P1/P2/P3 or filtered count

## Output Expectations

- The HTML report should provide:
  - summary cards
  - admin overview
  - top actions
  - simple tabular output

## Notes

- This workflow assumes the Microsoft MCP Server for Enterprise and delegated access to the tenant.
- The script uses skip-based paging for stable full retrieval.
- The report is generated locally after MCP data is returned.
