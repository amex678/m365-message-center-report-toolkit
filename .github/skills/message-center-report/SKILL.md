---
name: message-center-report
description: 'Generate or refresh a Microsoft 365 Message Center report from Microsoft Graph. Use when you need to fetch Message Center items, produce an admin-friendly HTML report, filter by urgency or relevance, or reuse the existing reporting workflow in this workspace. Triggers: message center report, serviceAnnouncement, Graph report, M365 admin report, urgent report, relevance high report.'
argument-hint: 'Describe the desired mode such as all items, relevance high only, urgency only, or recent days.'
user-invocable: true
---

# Message Center Report

## When To Use

- Microsoft 365 Message Center の告知を API で取得したい
- 既存の HTML レポートを最新化したい
- `All Items` / `Relevance = High` / `UrgencyScore >= 50` を切り替えたい
- 期限や最終更新で絞れる管理者向けレポートを使いたい

## What This Skill Uses

- Workspace root script: [run-report.ps1](./scripts/run-report.ps1)
- Main implementation: `message-center-report-api/message-center-report-api.ps1`
- Output HTML: `message-center-report-api/message-center-report-api.html`

## Procedure

1. Confirm the user wants to refresh or generate the Message Center report.
2. Choose execution mode:
   - default: all items
   - `-RelevanceHighOnly`: relevance high only
   - `-UrgencyOnly`: urgency score >= 50 only
   - `-RecentDays <n>`: restrict analysis set by last modified date
3. Run [run-report.ps1](./scripts/run-report.ps1) with the appropriate switches.
4. If authentication is required, rerun with `-UseDeviceCode` and ask the user to complete the device code sign-in.
5. Confirm the generated HTML exists and summarize:
   - total items
   - visible mode
   - notable counts such as P1/P2/P3 or filtered count

## Output Expectations

- The HTML report should provide:
  - summary cards
  - admin overview
  - top actions
  - collapsible detail rows
  - sorting and period filtering

## Notes

- This workflow assumes Graph permission `ServiceMessage.Read.All` and Message Center Reader or higher.
- The script uses `?$top=100&$skip=n` paging for stable full retrieval.
