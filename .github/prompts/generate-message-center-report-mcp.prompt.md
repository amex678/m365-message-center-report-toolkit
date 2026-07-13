---
name: "Generate Message Center Report MCP"
description: "Refresh the Microsoft 365 Message Center HTML report in this workspace through Microsoft MCP Server for Enterprise. Use when you want the latest admin report, a relevance-high view, or an urgency-only view, with MCP-backed retrieval."
argument-hint: "Describe the mode: all items, relevance high only, urgency only, recent days, or device code auth if needed."
agent: "agent"
model: "GPT-5 (copilot)"
---

Refresh the Microsoft 365 Message Center MCP-backed report for this workspace.

Requirements:
- Use the existing workspace implementation in [message-center-report-mcp.ps1](../../message-center-report-mcp/message-center-report-mcp.ps1).
- Generate or update [message-center-report-mcp.html](../../message-center-report-mcp/message-center-report-mcp.html).
- Respect the requested mode:
  - default: all items
  - `-RelevanceHighOnly`
  - `-UrgencyOnly`
  - `-RecentDays <n>`
- If authentication is required, use device code sign-in.
- After generation, summarize the current counts and any important filter mode in short Japanese.
