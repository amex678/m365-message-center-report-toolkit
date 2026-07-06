param(
    [switch]$RelevanceHighOnly,
    [switch]$UrgencyOnly,
    [int]$RecentDays = 0,
    [switch]$UseDeviceCode,
    [string]$OutputPath = ".\message-center-report-api.html"
)

$workspaceRoot = Resolve-Path (Join-Path $PSScriptRoot "..\..\..")
$mainScript = Join-Path $workspaceRoot "message-center-report-api\message-center-report-api.ps1"

if (-not (Test-Path $mainScript)) {
    throw "Main report script not found: $mainScript"
}

$args = @(
    "-NoProfile",
    "-ExecutionPolicy", "Bypass",
    "-File", $mainScript,
    "-OutputPath", $OutputPath
)

if ($RelevanceHighOnly) { $args += "-RelevanceHighOnly" }
if ($UrgencyOnly) { $args += "-UrgencyOnly" }
if ($UseDeviceCode) { $args += "-UseDeviceCode" }
if ($RecentDays -gt 0) {
    $args += @("-RecentDays", $RecentDays)
}

& pwsh @args
