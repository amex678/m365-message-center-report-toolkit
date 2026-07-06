param(
    [switch]$RelevanceHighOnly,
    [switch]$UrgencyOnly,
    [int]$RecentDays = 0,
    [string]$OutputPath = ".\message-center-report-mcp.html"
)

$workspaceRoot = Resolve-Path (Join-Path $PSScriptRoot "..\..\..\..")
$mainScript = Join-Path $workspaceRoot "message-center-report-mcp\message-center-report-mcp.ps1"

if (-not (Test-Path $mainScript)) {
    throw "Main MCP report script not found: $mainScript"
}

$args = @(
    "-NoProfile",
    "-ExecutionPolicy", "Bypass",
    "-File", $mainScript,
    "-OutputPath", $OutputPath
)

if ($RelevanceHighOnly) { $args += "-RelevanceHighOnly" }
if ($UrgencyOnly) { $args += "-UrgencyOnly" }
if ($RecentDays -gt 0) { $args += @("-RecentDays", $RecentDays) }

& pwsh @args
