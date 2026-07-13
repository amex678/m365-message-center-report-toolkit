param(
    [string]$OutputPath = "",
    [string]$InputPath = "",
    [string]$ServerUrl = "https://mcp.svc.cloud.microsoft/enterprise",
    [string]$ToolName = "",
    [string]$ToolArgumentsJson = "{}",
    [string]$AccessToken = "",
    [string]$TenantId = "organizations",
    [string]$ClientId = "aebc6443-996d-45c2-90f0-388ff96faa56",
    [string]$Scope = "api://e8c77dc2-69b3-43f4-bc51-3213c9d915b4/.default",
    [switch]$RelevanceHighOnly,
    [switch]$UrgencyOnly,
    [int]$RecentDays = 0,
    [int]$UrgentWindowDays = 14
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace($OutputPath)) {
    $ts = (Get-Date).ToString("yyyyMMdd-HHmmss")
    $OutputPath = Join-Path $PSScriptRoot ("message-center-report-mcp-" + $ts + ".html")
}

function Get-McpAccessToken {
    param(
        [string]$AccessToken,
        [string]$TenantId,
        [string]$ClientId,
        [string]$Scope
    )

    if (-not [string]::IsNullOrWhiteSpace($AccessToken)) {
        return $AccessToken.Trim()
    }

    try {
        $token = az account get-access-token --scope $Scope --query accessToken -o tsv 2>$null
        if (-not [string]::IsNullOrWhiteSpace($token)) {
            return $token.Trim()
        }
    }
    catch {
    }

    throw "Failed to acquire MCP access token via Azure CLI. Run 'az login' and verify consent for scope '$Scope'."
}

function Invoke-McpJsonRpc {
    param(
        [Parameter(Mandatory = $true)][string]$Url,
        [Parameter(Mandatory = $true)][string]$BearerToken,
        [Parameter(Mandatory = $true)][string]$Method,
        [object]$Parameters = $null,
        [int]$Id = 1
    )

    $body = @{ jsonrpc = "2.0"; id = $Id; method = $Method }
    if ($null -ne $Parameters) { $body.params = $Parameters }

    Invoke-RestMethod -Method Post -Uri $Url -Headers @{ Authorization = "Bearer $BearerToken"; Accept = "application/json, text/event-stream" } -ContentType "application/json" -Body ($body | ConvertTo-Json -Depth 20)
}

function Invoke-GraphMcpGet {
    param(
        [string]$Url,
        [string]$BearerToken,
        [string]$RelativeUrl
    )

    [void](Invoke-McpJsonRpc -Url $Url -BearerToken $BearerToken -Method "initialize" -Parameters @{ protocolVersion = "2024-11-05"; clientInfo = @{ name = "MessageCenterReportMcp"; version = "1.0.0" }; capabilities = @{} } -Id 1)
    $response = Invoke-McpJsonRpc -Url $Url -BearerToken $BearerToken -Method "tools/call" -Parameters @{ name = "microsoft_graph_get"; arguments = @{ relativeUrl = $RelativeUrl } } -Id 2

    if ($response -is [string]) {
        if ($response -match 'data:\s*(\{.*\})') {
            $response = $Matches[1] | ConvertFrom-Json -Depth 50
        }
        elseif ($response.TrimStart().StartsWith("{")) {
            $response = $response | ConvertFrom-Json -Depth 50
        }
    }

    if ($response.PSObject.Properties.Name -contains "result" -and $response.result.PSObject.Properties.Name -contains "content") {
        foreach ($segment in @($response.result.content | Where-Object { $_.text })) {
            try {
                $parsed = $segment.text | ConvertFrom-Json -Depth 50
                if ($parsed) { return $parsed }
            }
            catch {
            }
        }
    }

    if ($response.PSObject.Properties.Name -contains "content") {
        foreach ($segment in @($response.content | Where-Object { $_.text })) {
            try {
                $parsed = $segment.text | ConvertFrom-Json -Depth 50
                if ($parsed) { return $parsed }
            }
            catch {
            }
        }
    }

    throw "MCP Graph response could not be parsed."
}

function Convert-ToolResultToItems {
    param([object]$Response)

    if ($null -eq $Response) { return @() }

    if ($Response.PSObject.Properties.Name -contains "result") {
        $result = $Response.result

        if ($result.PSObject.Properties.Name -contains "structuredContent" -and $null -ne $result.structuredContent) {
            return @($result.structuredContent)
        }

        if ($result.PSObject.Properties.Name -contains "content") {
            foreach ($segment in @($result.content | Where-Object { $_.text })) {
                try {
                    $parsed = $segment.text | ConvertFrom-Json -Depth 50
                    if ($parsed) { return @($parsed) }
                }
                catch {
                }
            }
        }

        if ($result -is [System.Collections.IEnumerable] -and -not ($result -is [string])) {
            return @($result)
        }
    }

    if ($Response.PSObject.Properties.Name -contains "content") {
        foreach ($segment in @($Response.content | Where-Object { $_.text })) {
            try {
                $parsed = $segment.text | ConvertFrom-Json -Depth 50
                if ($parsed) { return @($parsed) }
            }
            catch {
            }
        }
    }

    return @()
}

function Get-ServiceMessagesFromJson {
    param([Parameter(Mandatory = $true)][string]$Path)

    if (-not (Test-Path $Path)) {
        throw "InputPath not found: $Path"
    }

    $raw = Get-Content -Path $Path -Raw -Encoding utf8 | ConvertFrom-Json -Depth 50
    if ($null -eq $raw) { return @() }
    if ($raw -is [System.Collections.IEnumerable] -and -not ($raw -is [string])) { return @($raw) }
    if ($raw.PSObject.Properties.Name -contains "items") { return @($raw.items) }
    if ($raw.PSObject.Properties.Name -contains "value") { return @($raw.value) }
    return @($raw)
}

function Convert-ToPlainText {
    param([string]$InputText)
    if ([string]::IsNullOrWhiteSpace($InputText)) { return "" }
    $decoded = [System.Net.WebUtility]::HtmlDecode($InputText)
    $plain = [regex]::Replace($decoded, "<[^>]+>", " ")
    return ([regex]::Replace($plain, "\s+", " ")).Trim()
}

function Get-MessageText {
    param([pscustomobject]$Message)

    if ($Message.PSObject.Properties.Name -contains "body" -and $Message.body -and $Message.body.content) {
        return Convert-ToPlainText -InputText $Message.body.content
    }

    if ($Message.PSObject.Properties.Name -contains "details" -and $Message.details) {
        if ($Message.details -is [string]) {
            return Convert-ToPlainText -InputText $Message.details
        }

        $detailText = @($Message.details | ForEach-Object {
            if ($null -eq $_) { return $null }

            if ($_.PSObject.Properties.Name -contains "name" -and $_.PSObject.Properties.Name -contains "value") {
                return ("{0}: {1}" -f [string]$_.name, [string]$_.value)
            }

            return [string]$_
        }) -join " "

        return Convert-ToPlainText -InputText $detailText
    }

    if ($Message.PSObject.Properties.Name -contains "summary" -and $Message.summary) {
        return Convert-ToPlainText -InputText ([string]$Message.summary)
    }

    return ""
}

function Get-MessageRelevance {
    param([pscustomobject]$Message)

    $raw = ""
    if ($Message.PSObject.Properties.Name -contains "relevance") { $raw = [string]$Message.relevance }
    elseif ($Message.PSObject.Properties.Name -contains "viewPoint") { $raw = [string]$Message.viewPoint }

    if (-not [string]::IsNullOrWhiteSpace($raw)) {
        $value = $raw.ToLowerInvariant()
        if ($value -match "high|important|actionrequired|critical") { return "High" }
        if ($value -match "medium|normal|default") { return "Medium" }
        if ($value -match "low") { return "Low" }
    }

    if ($Message.isMajorChange -eq $true -or $Message.severity -match "high|critical" -or $Message.category -match "preventOrFixIssue") {
        return "High"
    }

    if ($Message.category -match "planForChange") { return "Medium" }
    return "Low"
}

function Get-UrgencyScore {
    param([pscustomobject]$Message, [datetime]$Now, [int]$UrgentWindow)

    $score = 0
    if ($Message.severity -match "high|critical") { $score += 40 }
    if ($Message.isMajorChange -eq $true) { $score += 25 }
    if ($Message.category -match "preventOrFixIssue") { $score += 20 }
    if ($Message.category -match "planForChange") { $score += 10 }

    if ($Message.actionRequiredByDateTime) {
        $due = [datetime]$Message.actionRequiredByDateTime
        if ($due -le $Now.AddDays($UrgentWindow)) { $score += 40 }
        elseif ($due -le $Now.AddDays($UrgentWindow * 2)) { $score += 20 }
    }

    if ($score -gt 100) { return 100 }
    return $score
}

function Get-RecommendedActions {
    param([pscustomobject]$Message)

    $title = [string]$Message.title
    $bodyText = Get-MessageText -Message $Message
    $combined = ($title + " " + $bodyText).ToLowerInvariant()
    $actions = New-Object System.Collections.Generic.List[string]

    if ($Message.category -match "preventOrFixIssue") {
        $actions.Add("当日中に影響範囲を確認し、必要なら運用インシデントを起票")
    }
    if ($Message.category -match "planForChange") {
        $actions.Add("変更チケットを作成し、検証・切替・ロールバック条件を明記")
    }
    if ($combined -match "retire|retirement|deprecat|end of support|sunset") {
        $actions.Add("廃止対象の利用有無を棚卸しし、移行計画を作成")
    }
    if ($combined -match "dns|domain|tls|certificate|cert|auth|entra|oauth|token") {
        $actions.Add("認証・証明書・DNS は検証環境で事前確認")
    }
    if ($combined -match "cve|security|vulnerability|defender|secure boot") {
        $actions.Add("セキュリティ影響として監視条件と検知条件を更新")
    }
    if ($actions.Count -eq 0) {
        $actions.Add("影響有無を確認し、必要な担当者へ連携")
    }

    return @($actions | Select-Object -Unique)
}

function Get-OwnerRoles {
    param([pscustomobject]$Message)

    $roles = New-Object System.Collections.Generic.List[string]
    $roles.Add("M365 サービス管理者")

    $svc = if ($Message.PSObject.Properties.Name -contains "services" -and $Message.services) { ($Message.services -join ", ") } else { "" }
    $combined = (([string]$Message.title) + " " + (Get-MessageText -Message $Message)).ToLowerInvariant()

    if ($svc -match "Microsoft Teams") { $roles.Add("Teams 管理者") }
    if ($svc -match "Exchange Online") { $roles.Add("Exchange 管理者") }
    if ($svc -match "SharePoint Online|OneDrive") { $roles.Add("SharePoint 管理者") }
    if ($svc -match "Intune") { $roles.Add("Intune 管理者") }
    if ($svc -match "Copilot|Purview") { $roles.Add("情報保護/コンプライアンス管理者") }

    if ($combined -match "dns|domain|tls|certificate|cert|auth|entra|oauth|token") {
        $roles.Add("ID/認証基盤担当")
        $roles.Add("ネットワーク担当")
    }
    if ($combined -match "cve|security|vulnerability|defender|secure boot") {
        $roles.Add("SOC/CSIRT")
    }
    if ($combined -match "powershell|script|graph api|cmdlet") {
        $roles.Add("運用自動化担当")
    }

    return (@($roles | Select-Object -Unique) -join " / ")
}

function Get-RenderedMessages {
    param([object[]]$Messages, [datetime]$Now, [int]$UrgentWindow)

    @($Messages | ForEach-Object {
        $score = Get-UrgencyScore -Message $_ -Now $Now -UrgentWindow $UrgentWindow
        $relevance = Get-MessageRelevance -Message $_
        [pscustomobject]@{
            Id                   = $_.id
            Title                = $_.title
            Category             = $_.category
            Severity             = $_.severity
            IsMajorChange        = $_.isMajorChange
            ActionRequiredByDate = if ($_.actionRequiredByDateTime) { ([datetime]$_.actionRequiredByDateTime).ToString("yyyy-MM-dd") } else { "-" }
            LastModifiedDate     = if ($_.lastModifiedDateTime) { ([datetime]$_.lastModifiedDateTime).ToString("yyyy-MM-dd") } else { "-" }
            Services             = if ($_.services) { ($_.services -join ", ") } else { "-" }
            UrgencyScore         = $score
            Relevance            = $relevance
            OwnerRoles           = Get-OwnerRoles -Message $_
            RecommendedAction    = (Get-RecommendedActions -Message $_ | Select-Object -First 1)
        }
    }) | Sort-Object -Property @{ Expression = "UrgencyScore"; Descending = $true }, @{ Expression = "ActionRequiredByDate"; Descending = $false }
}

function Get-StatusColor {
    param([int]$Score)

    if ($Score -ge 75) { return "critical" }
    if ($Score -ge 50) { return "high" }
    if ($Score -ge 30) { return "medium" }
    return "low"
}

function Get-AdminPriority {
    param(
        [pscustomobject]$Message,
        [datetime]$Now
    )

    $dueInDays = $null
    if ($Message.actionRequiredByDateTime) {
        $due = [datetime]$Message.actionRequiredByDateTime
        $dueInDays = [int][math]::Floor(($due - $Now).TotalDays)
    }

    if (
        ($Message.category -match "preventOrFixIssue") -or
        ($Message.severity -match "high|critical") -or
        ($null -ne $dueInDays -and $dueInDays -le 7)
    ) {
        return [pscustomobject]@{ Tier = "P1"; Note = "即時対応" }
    }

    if (
        ($Message.isMajorChange -eq $true) -or
        ($null -ne $dueInDays -and $dueInDays -le 30)
    ) {
        return [pscustomobject]@{ Tier = "P2"; Note = "今月内対応" }
    }

    return [pscustomobject]@{ Tier = "P3"; Note = "計画対応" }
}

function Get-PrioritySortWeight {
    param([string]$Tier)

    switch ($Tier) {
        "P1" { return 3 }
        "P2" { return 2 }
        default { return 1 }
    }
}

function Convert-ToHtmlSafe {
    param([string]$InputText)

    if ($null -eq $InputText) { return "" }
    return [System.Net.WebUtility]::HtmlEncode([string]$InputText)
}

$allMessages = if (-not [string]::IsNullOrWhiteSpace($InputPath)) {
    Get-ServiceMessagesFromJson -Path $InputPath
}
else {
    $token = Get-McpAccessToken -AccessToken $AccessToken -TenantId $TenantId -ClientId $ClientId -Scope $Scope
    $pageSize = 100
    $skip = 0
    $all = New-Object System.Collections.Generic.List[object]
    $seen = @{}

    while ($true) {
        $relativeUrl = "/v1.0/admin/serviceAnnouncement/messages?`$count=true&`$select=id,title,body,details,severity,services,category,startDateTime,lastModifiedDateTime,actionRequiredByDateTime,isMajorChange&`$orderby=lastModifiedDateTime desc&`$top=$pageSize&`$skip=$skip"
        $graphResponse = Invoke-GraphMcpGet -Url $ServerUrl -BearerToken $token -RelativeUrl $relativeUrl
        $pageItems = @($graphResponse.value)

        if ($pageItems.Count -eq 0) {
            break
        }

        foreach ($item in $pageItems) {
            $id = [string]$item.id
            if (-not [string]::IsNullOrWhiteSpace($id) -and -not $seen.ContainsKey($id)) {
                $seen[$id] = $true
                [void]$all.Add($item)
            }
        }

        if ($pageItems.Count -lt $pageSize) {
            break
        }

        $skip += $pageSize
    }

    @($all.ToArray())
}

$now = Get-Date
$recentCutoff = if ($RecentDays -gt 0) { $now.AddDays(-1 * $RecentDays) } else { $null }

$messages = @($allMessages | Where-Object {
    if ($null -eq $recentCutoff) { return $true }
    if ($_.lastModifiedDateTime) { return ([datetime]$_.lastModifiedDateTime) -ge $recentCutoff }
    return $false
})

$rendered = Get-RenderedMessages -Messages $messages -Now $now -UrgentWindow $UrgentWindowDays

if ($RelevanceHighOnly) {
    $rendered = @($rendered | Where-Object { $_.Relevance -eq "High" })
}
elseif ($UrgencyOnly) {
    $rendered = @($rendered | Where-Object { $_.UrgencyScore -ge 50 })
}

$ranked = @($messages |
    ForEach-Object {
                $score = Get-UrgencyScore -Message $_ -Now $now -UrgentWindow $UrgentWindowDays
        $actions = @(Get-RecommendedActions -Message $_)
                $priority = Get-AdminPriority -Message $_ -Now $now
                $relevance = Get-MessageRelevance -Message $_

                [pscustomobject]@{
                        Id                   = $_.id
                        Title                = $_.title
                        Category             = $_.category
                        Severity             = $_.severity
                        IsMajorChange        = $_.isMajorChange
                        ActionRequiredByDate = if ($_.actionRequiredByDateTime) { ([datetime]$_.actionRequiredByDateTime).ToString("yyyy-MM-dd") } else { "-" }
                        LastModifiedDate     = if ($_.lastModifiedDateTime) { ([datetime]$_.lastModifiedDateTime).ToString("yyyy-MM-dd") } else { "-" }
                        Services             = if ($_.services) { ($_.services -join ", ") } else { "-" }
                        UrgencyScore         = $score
                        UrgencyLevel         = Get-StatusColor -Score $score
                        Relevance            = $relevance
                        OwnerRoles           = Get-OwnerRoles -Message $_
                        PriorityTier         = $priority.Tier
                        PriorityNote         = $priority.Note
                        PriorityWeight       = Get-PrioritySortWeight -Tier $priority.Tier
                        RecommendedActions   = $actions
                        RecommendedAction    = if ($actions.Count -gt 0) { $actions[0] } else { "影響有無を確認し、必要な担当者へ連携" }
                        Preview              = (Get-MessageText -Message $_)
                }
        } |
        Sort-Object -Property PriorityWeight, UrgencyScore, ActionRequiredByDate -Descending)

if ($RelevanceHighOnly) {
        $rendered = @($ranked | Where-Object { $_.Relevance -eq "High" })
}
elseif ($UrgencyOnly) {
        $rendered = @($ranked | Where-Object { $_.UrgencyScore -ge 50 })
}
else {
        $rendered = @($ranked)
}

$rowsHtml = ""
foreach ($m in $rendered) {
        $actionItems = @($m.RecommendedActions)
        $actionList = ($actionItems | ForEach-Object { "<li>$(Convert-ToHtmlSafe $_)</li>" }) -join ""
        $initialAction = if ($actionItems.Count -gt 0) { $actionItems[0] } else { "本文確認" }

        $rowsHtml += @"
        <tr class='$(Convert-ToHtmlSafe $m.UrgencyLevel)' data-due='$(Convert-ToHtmlSafe $m.ActionRequiredByDate)' data-modified='$(Convert-ToHtmlSafe $m.LastModifiedDate)'>
            <td>$(Convert-ToHtmlSafe $m.PriorityTier)</td>
            <td>$(Convert-ToHtmlSafe $m.UrgencyScore)</td>
            <td><span class="compact-title">$(Convert-ToHtmlSafe $m.Title)</span></td>
            <td>$(Convert-ToHtmlSafe $m.ActionRequiredByDate)</td>
            <td>$(Convert-ToHtmlSafe $m.Services)</td>
            <td>$(Convert-ToHtmlSafe $m.OwnerRoles)</td>
            <td>
                <details class="row-details">
                    <summary>$(Convert-ToHtmlSafe $initialAction)</summary>
                    <div class="details-meta">Category: $(Convert-ToHtmlSafe $m.Category) / Severity: $(Convert-ToHtmlSafe $m.Severity) / Relevance: $(Convert-ToHtmlSafe $m.Relevance) / 最終更新: $(Convert-ToHtmlSafe $m.LastModifiedDate)</div>
                    <ul>$actionList</ul>
                </details>
            </td>
        </tr>
"@
}

$generatedAt = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
$totalCount = $allMessages.Count
$rankedCount = $ranked.Count
$filteredCount = $rendered.Count
$modeLabel = if ($RelevanceHighOnly) { "Relevance = High" } elseif ($UrgencyOnly) { "UrgencyScore >= 50" } else { "All Items" }

$allP1Count = @($ranked | Where-Object { $_.PriorityTier -eq "P1" }).Count
$allP2Count = @($ranked | Where-Object { $_.PriorityTier -eq "P2" }).Count
$allP3Count = @($ranked | Where-Object { $_.PriorityTier -eq "P3" }).Count
$p1Count = @($rendered | Where-Object { $_.PriorityTier -eq "P1" }).Count
$p2Count = @($rendered | Where-Object { $_.PriorityTier -eq "P2" }).Count
$p3Count = @($rendered | Where-Object { $_.PriorityTier -eq "P3" }).Count
$due7Count = @($rendered | Where-Object {
    $_.ActionRequiredByDate -ne "-" -and ([datetime]$_.ActionRequiredByDate) -le $now.AddDays(7)
}).Count
$majorCount = @($rendered | Where-Object { $_.IsMajorChange -eq $true }).Count

$top10 = @($rendered | Select-Object -First 10)
$top10Rows = ""
foreach ($m in $top10) {
        $ownerRole = if ([string]::IsNullOrWhiteSpace($m.OwnerRoles)) { "M365 サービス管理者" } else { $m.OwnerRoles }
        $top10Rows += @"
        <tr>
        <td>$(Convert-ToHtmlSafe $m.PriorityTier)</td>
        <td>$(Convert-ToHtmlSafe $m.Title)</td>
        <td>$(Convert-ToHtmlSafe $m.ActionRequiredByDate)</td>
        <td>$(Convert-ToHtmlSafe $m.Services)</td>
        <td>$(Convert-ToHtmlSafe $ownerRole)</td>
        <td>$(Convert-ToHtmlSafe $m.RecommendedAction)</td>
        </tr>
"@
}

$serviceCounter = @{}
foreach ($m in $rendered) {
        if ($m.Services -eq "-" -or [string]::IsNullOrWhiteSpace($m.Services)) {
                continue
        }
        $parts = $m.Services -split ",\s*"
        foreach ($svc in $parts) {
                $name = $svc.Trim()
                if ([string]::IsNullOrWhiteSpace($name)) { continue }
                if ($serviceCounter.ContainsKey($name)) {
                        $serviceCounter[$name] += 1
                }
                else {
                        $serviceCounter[$name] = 1
                }
        }
}

$serviceRows = ""
$svcRank = 0
foreach ($entry in ($serviceCounter.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 10)) {
        $svcRank += 1
        $serviceRows += "<tr><td>$svcRank</td><td>$(Convert-ToHtmlSafe $entry.Key)</td><td>$($entry.Value)</td></tr>"
}

$html = @"
<!doctype html>
<html lang="ja">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
    <title>Message Center 緊急対応レポート</title>
  <style>
        :root {
            --bg: #f4f8ff;
            --card: #ffffff;
            --text: #112033;
            --sub: #48607a;
            --border: #cfdbeb;
            --critical: #b00020;
            --high: #d35400;
            --medium: #9a7a00;
            --low: #2e7d32;
            --accent: #005fb8;
            --accent2: #0096c7;
        }
        * { box-sizing: border-box; }
        body {
            margin: 0;
            background:
                radial-gradient(1200px 500px at 0% -10%, #e7f2ff 0%, transparent 60%),
                radial-gradient(900px 420px at 100% -20%, #daf5ff 0%, transparent 55%),
                var(--bg);
            color: var(--text);
            font-family: "Segoe UI", "Yu Gothic UI", sans-serif;
            line-height: 1.55;
        }
        .container {
            max-width: 1280px;
            margin: 0 auto;
            padding: 24px;
        }
        .header {
            background: linear-gradient(120deg, #005fb8, #0078d4 55%, #0096c7);
            color: #fff;
            border-radius: 14px;
            padding: 24px;
            box-shadow: 0 14px 34px rgba(0, 95, 184, 0.22);
        }
        .header h1 {
            margin: 0 0 8px;
            font-size: 1.7rem;
            letter-spacing: 0.02em;
        }
        .meta {
            color: #e4eefb;
            font-size: 0.95rem;
        }
        .summary {
            margin-top: 18px;
            display: grid;
            grid-template-columns: repeat(auto-fit, minmax(180px, 1fr));
            gap: 12px;
        }
        .box {
            background: var(--card);
            border: 1px solid var(--border);
            border-radius: 12px;
            padding: 14px;
            box-shadow: 0 4px 14px rgba(0, 40, 90, 0.06);
        }
        .box .label {
            color: var(--sub);
            font-size: 0.9rem;
        }
        .box .value {
            font-size: 1.4rem;
            font-weight: 700;
            margin-top: 2px;
        }
        .table-wrap {
            margin-top: 18px;
            background: var(--card);
            border: 1px solid var(--border);
            border-radius: 12px;
            overflow: auto;
        }
        .tabs {
            margin-top: 18px;
            display: flex;
            gap: 8px;
            flex-wrap: wrap;
        }
        .tab-btn {
            border: 1px solid var(--border);
            background: #fff;
            color: #1f2c3a;
            border-radius: 10px;
            padding: 8px 12px;
            cursor: pointer;
            font-size: 0.92rem;
        }
        .tab-btn.active {
            background: #e9f3ff;
            border-color: #9fc6ef;
            color: #004a91;
            font-weight: 600;
            box-shadow: 0 2px 8px rgba(0, 95, 184, 0.15);
        }
        .tab-pane { display: none; }
        .tab-pane.active { display: block; }
        .grid-2 {
            margin-top: 18px;
            display: grid;
            grid-template-columns: repeat(auto-fit, minmax(360px, 1fr));
            gap: 12px;
        }
        .panel {
            background: var(--card);
            border: 1px solid var(--border);
            border-radius: 12px;
            padding: 12px;
        }
        .panel h2 {
            margin: 4px 0 10px;
            font-size: 1rem;
            color: #123;
        }
        .filter-toolbar {
            margin-top: 14px;
            display: grid;
            grid-template-columns: 1fr;
            gap: 10px;
        }
        .filter-row {
            display: flex;
            gap: 8px;
            flex-wrap: wrap;
            align-items: center;
        }
        .filter-row label {
            font-size: 0.86rem;
            color: #32475b;
        }
        .filter-row input,
        .filter-row select,
        .filter-row button {
            border: 1px solid var(--border);
            border-radius: 8px;
            padding: 6px 10px;
            background: #fff;
            font-size: 0.9rem;
        }
        .filter-row button {
            cursor: pointer;
            background: #f7fbff;
        }
        .range-btn.active {
            background: #dceeff;
            border-color: #90bdf0;
            color: #014d9a;
            font-weight: 600;
        }
        .filter-meta {
            color: #5a6a7d;
            font-size: 0.86rem;
        }
        .kpi-emphasis {
            color: #004a91;
            font-weight: 700;
        }
        .badge-row {
            display: flex;
            flex-wrap: wrap;
            gap: 8px;
            margin-top: 10px;
        }
        .badge {
            border-radius: 999px;
            padding: 6px 10px;
            font-size: 0.85rem;
            border: 1px solid var(--border);
            background: #f8fbff;
            color: #2a3b4f;
        }
        .badge.p1 { background: #ffe9ec; border-color: #ffc7cf; color: #8a1c30; }
        .badge.p2 { background: #fff2e6; border-color: #ffd8b3; color: #8f4a00; }
        .badge.p3 { background: #edf7ed; border-color: #cdeacc; color: #256a2a; }
        table {
            width: 100%;
            border-collapse: collapse;
            min-width: 980px;
        }
        th, td {
            padding: 12px 10px;
            border-bottom: 1px solid var(--border);
            vertical-align: top;
            font-size: 0.93rem;
        }
        th {
            text-align: left;
            color: var(--sub);
            background: #f8fbff;
            position: sticky;
            top: 0;
            z-index: 2;
        }
        th.sortable {
            cursor: pointer;
            user-select: none;
        }
        th.sortable::after {
            content: "  <>";
            color: #7f8fa3;
            font-size: 0.8em;
        }
        th.sortable.asc::after { content: "  ^"; }
        th.sortable.desc::after { content: "  v"; }
        table.detail-table tr.critical td:nth-child(2) { color: var(--critical); font-weight: 700; }
        table.detail-table tr.high td:nth-child(2) { color: var(--high); font-weight: 700; }
        table.detail-table tr.medium td:nth-child(2) { color: var(--medium); font-weight: 700; }
        table.detail-table tr.low td:nth-child(2) { color: var(--low); font-weight: 700; }
        .compact-title {
            display: -webkit-box;
            -webkit-line-clamp: 2;
            -webkit-box-orient: vertical;
            overflow: hidden;
            max-width: 480px;
            font-weight: 600;
        }
        .row-details summary {
            cursor: pointer;
            color: #0a4f96;
            font-weight: 600;
        }
        .row-details .details-meta {
            margin-top: 6px;
            font-size: 0.84rem;
            color: #4f6278;
        }
        .row-details ul {
            margin-top: 8px;
            padding-left: 1rem;
        }
        ul {
            margin: 0;
            padding-left: 1.15rem;
        }
        .note {
            margin-top: 14px;
            color: var(--sub);
            font-size: 0.9rem;
        }
        .empty {
            margin-top: 18px;
            padding: 22px;
            border-radius: 12px;
            border: 1px dashed var(--border);
            background: #fbfdff;
            color: var(--sub);
        }
  </style>
</head>
<body>
    <div class="container">
        <div class="header">
            <h1>Microsoft 365 Message Center 緊急対応レポート</h1>
            <div class="meta">生成日時: $generatedAt / API: MCP Server for Enterprise / 判定: $modeLabel</div>
        </div>

        <section class="summary">
            <div class="box">
                <div class="label">取得件数 (MCP全量)</div>
                <div class="value">$totalCount</div>
            </div>
            <div class="box">
                <div class="label">現在表示件数</div>
                <div id="currentVisibleCount" class="value kpi-emphasis">$filteredCount</div>
            </div>
            <div class="box">
                <div class="label">表示モード</div>
                <div class="value">$modeLabel</div>
            </div>
            <div class="box">
                <div class="label">現在の期間フィルター</div>
                <div id="currentFilterLabel" class="value">全期間</div>
            </div>
        </section>

        <section class="tabs" role="tablist" aria-label="レポート表示切替">
            <button class="tab-btn active" data-tab="tab-overview" type="button">概要</button>
            <button class="tab-btn" data-tab="tab-actions" type="button">優先対応</button>
            <button class="tab-btn" data-tab="tab-detail" type="button">明細</button>
        </section>

        <section id="tab-overview" class="tab-pane active">
        <section class="grid-2">
            <div class="panel">
                <h2>管理者向けサマリー</h2>
                <div class="badge-row">
                    <span class="badge">全量 Tier合計: $(($allP1Count + $allP2Count + $allP3Count)) 件</span>
                    <span class="badge p1">全量 P1: $allP1Count 件</span>
                    <span class="badge p2">全量 P2: $allP2Count 件</span>
                    <span class="badge p3">全量 P3: $allP3Count 件</span>
                </div>
                <div class="badge-row">
                    <span class="badge">抽出 Tier合計: $(($p1Count + $p2Count + $p3Count)) 件</span>
                    <span class="badge p1">P1: $p1Count 件</span>
                    <span class="badge p2">P2: $p2Count 件</span>
                    <span class="badge p3">P3: $p3Count 件</span>
                    <span class="badge">7日以内期限: $due7Count 件</span>
                    <span class="badge">Major Change: $majorCount 件</span>
                </div>
            </div>
            <div class="panel">
                <h2>推奨オペレーション</h2>
                <ol>
                    <li>P1項目を当日中に担当割当し、完了条件を明文化</li>
                    <li>P2項目は週次CABに載せ、影響部門と周知計画を確定</li>
                    <li>サービス別上位項目は設定変更の横展開を実施</li>
                </ol>
            </div>
        </section>
        </section>

        <section id="tab-actions" class="tab-pane">
        <section class="grid-2">
            <div class="panel table-wrap">
                <h2>直近対応 上位10件</h2>
                <table class="sortable-table">
                    <thead>
                        <tr><th>優先度</th><th>タイトル</th><th>期限</th><th>サービス</th><th>担当ロール候補</th><th>初動アクション</th></tr>
                    </thead>
                    <tbody>
                        $top10Rows
                    </tbody>
                </table>
            </div>
            <div class="panel table-wrap">
                <h2>サービス別 件数 TOP10</h2>
                <table class="sortable-table">
                    <thead>
                        <tr><th>#</th><th>サービス</th><th>件数</th></tr>
                    </thead>
                    <tbody>
                        $serviceRows
                    </tbody>
                </table>
            </div>
        </section>
        </section>

        __CONTENT__

        <div class="note">
            備考: 全量は MCP 取得件数、現在表示件数はタブ内フィルター適用後の件数です。推奨アクションはサービス種別と告知内容のキーワードを基に具体化しています。
        </div>
    </div>
    <script>
        (function () {
            const buttons = Array.from(document.querySelectorAll('.tab-btn'));
            const panes = Array.from(document.querySelectorAll('.tab-pane'));

            function activate(tabId) {
                buttons.forEach(btn => btn.classList.toggle('active', btn.dataset.tab === tabId));
                panes.forEach(p => p.classList.toggle('active', p.id === tabId));
            }

            buttons.forEach(btn => {
                btn.addEventListener('click', () => activate(btn.dataset.tab));
            });

            const collator = new Intl.Collator('ja', { numeric: true, sensitivity: 'base' });

            function parseValue(text) {
                const t = (text || '').trim();
                if (t === '-' || t === '') return { type: 'empty', value: '' };
                if (/^\d{4}-\d{2}-\d{2}$/.test(t)) return { type: 'date', value: Date.parse(t) || 0 };
                if (/^-?\d+(\.\d+)?$/.test(t)) return { type: 'number', value: parseFloat(t) };
                return { type: 'text', value: t };
            }

            document.querySelectorAll('table.sortable-table').forEach(table => {
                const ths = Array.from(table.querySelectorAll('thead th'));
                const tbody = table.querySelector('tbody');
                if (!tbody) return;

                ths.forEach((th, index) => {
                    th.classList.add('sortable');
                    th.addEventListener('click', () => {
                        const current = th.dataset.order === 'asc' ? 'asc' : (th.dataset.order === 'desc' ? 'desc' : 'none');
                        const next = current === 'asc' ? 'desc' : 'asc';

                        ths.forEach(h => { h.dataset.order = 'none'; h.classList.remove('asc', 'desc'); });
                        th.dataset.order = next;
                        th.classList.add(next);

                        const rows = Array.from(tbody.querySelectorAll('tr'));
                        rows.sort((a, b) => {
                            const aText = (a.children[index] ? a.children[index].innerText : '').trim();
                            const bText = (b.children[index] ? b.children[index].innerText : '').trim();
                            const av = parseValue(aText);
                            const bv = parseValue(bText);

                            let cmp = 0;
                            if (av.type === 'number' && bv.type === 'number') {
                                cmp = av.value - bv.value;
                            } else if (av.type === 'date' && bv.type === 'date') {
                                cmp = av.value - bv.value;
                            } else {
                                cmp = collator.compare(String(av.value), String(bv.value));
                            }
                            return next === 'asc' ? cmp : -cmp;
                        });

                        rows.forEach(r => tbody.appendChild(r));
                    });
                });
            });

            function parseDateOnly(v) {
                if (!v || v === '-') return null;
                const t = Date.parse(v);
                if (Number.isNaN(t)) return null;
                const d = new Date(t);
                d.setHours(0, 0, 0, 0);
                return d;
            }

            const detailTable = document.querySelector('table.detail-table');
            if (detailTable) {
                const detailBody = detailTable.querySelector('tbody');
                const rows = Array.from(detailBody.querySelectorAll('tr'));
                const fieldSelect = document.getElementById('periodField');
                const fromInput = document.getElementById('periodFrom');
                const toInput = document.getElementById('periodTo');
                const applyBtn = document.getElementById('applyPeriodFilter');
                const resetBtn = document.getElementById('resetPeriodFilter');
                const quickBtns = Array.from(document.querySelectorAll('.range-btn'));
                const countEl = document.getElementById('detailFilteredCount');
                const kpiVisibleEl = document.getElementById('currentVisibleCount');
                const kpiFilterEl = document.getElementById('currentFilterLabel');

                function applyFilter() {
                    const field = fieldSelect ? fieldSelect.value : 'due';
                    const from = parseDateOnly(fromInput ? fromInput.value : '');
                    const to = parseDateOnly(toInput ? toInput.value : '');

                    let visible = 0;
                    rows.forEach(row => {
                        const raw = field === 'modified' ? row.dataset.modified : row.dataset.due;
                        const d = parseDateOnly(raw);

                        let ok = true;
                        if (from && (!d || d < from)) ok = false;
                        if (to && (!d || d > to)) ok = false;

                        row.style.display = ok ? '' : 'none';
                        if (ok) visible += 1;
                    });

                    if (countEl) {
                        countEl.textContent = visible.toString();
                    }
                    if (kpiVisibleEl) {
                        kpiVisibleEl.textContent = visible.toString();
                    }
                }

                function clearQuick() {
                    quickBtns.forEach(b => b.classList.remove('active'));
                }

                quickBtns.forEach(btn => {
                    btn.addEventListener('click', () => {
                        clearQuick();
                        btn.classList.add('active');

                        const days = parseInt(btn.dataset.days || '0', 10);
                        if (fieldSelect) fieldSelect.value = 'due';

                        if (days <= 0) {
                            if (fromInput) fromInput.value = '';
                            if (toInput) toInput.value = '';
                            if (kpiFilterEl) kpiFilterEl.textContent = '全期間';
                        } else {
                            const now = new Date();
                            now.setHours(0, 0, 0, 0);
                            const to = new Date(now);
                            to.setDate(to.getDate() + days);
                            if (fromInput) fromInput.value = '';
                            if (toInput) toInput.value = to.toISOString().slice(0, 10);
                            if (kpiFilterEl) kpiFilterEl.textContent = '期限 ' + days + ' 日以内';
                        }
                        applyFilter();
                    });
                });

                if (applyBtn) {
                    applyBtn.addEventListener('click', () => {
                        clearQuick();
                        const field = fieldSelect ? fieldSelect.value : 'due';
                        const fromV = fromInput ? fromInput.value : '';
                        const toV = toInput ? toInput.value : '';
                        if (kpiFilterEl) {
                            const fieldLabel = field === 'modified' ? '最終更新' : '期限';
                            if (!fromV && !toV) {
                                kpiFilterEl.textContent = '全期間';
                            } else {
                                kpiFilterEl.textContent = fieldLabel + ' ' + (fromV || '...') + ' - ' + (toV || '...');
                            }
                        }
                        applyFilter();
                    });
                }
                if (resetBtn) {
                    resetBtn.addEventListener('click', () => {
                        clearQuick();
                        if (fieldSelect) fieldSelect.value = 'due';
                        if (fromInput) fromInput.value = '';
                        if (toInput) toInput.value = '';
                        if (kpiFilterEl) kpiFilterEl.textContent = '全期間';
                        applyFilter();
                    });
                }

                if (kpiFilterEl) kpiFilterEl.textContent = '全期間';
                applyFilter();
            }
        })();
    </script>
</body>
</html>
"@

if ($filteredCount -gt 0) {
        $table = @"
        <section id="tab-detail" class="tab-pane">
        <div class="panel filter-toolbar">
            <div class="filter-row">
                <label>期間基準
                    <select id="periodField">
                        <option value="due">期限</option>
                        <option value="modified">最終更新日</option>
                    </select>
                </label>
                <label>From <input type="date" id="periodFrom" /></label>
                <label>To <input type="date" id="periodTo" /></label>
                <button id="applyPeriodFilter" type="button">適用</button>
                <button id="resetPeriodFilter" type="button">クリア</button>
            </div>
            <div class="filter-row">
                <button class="range-btn" type="button" data-days="7">期限 7日以内</button>
                <button class="range-btn" type="button" data-days="30">期限 30日以内</button>
                <button class="range-btn" type="button" data-days="90">期限 90日以内</button>
                <button class="range-btn active" type="button" data-days="0">全期間</button>
                <span class="filter-meta">表示件数: <strong id="detailFilteredCount">$filteredCount</strong> / $filteredCount</span>
            </div>
        </div>
        <div class="table-wrap">
            <table class="sortable-table detail-table">
                <thead>
                    <tr>
                        <th>Priority</th>
                        <th>Urgency</th>
                        <th>Title</th>
                        <th>期限</th>
                        <th>Service</th>
                        <th>担当ロール候補</th>
                        <th>詳細</th>
                    </tr>
                </thead>
                <tbody>
                    $rowsHtml
                </tbody>
            </table>
        </div>
        </section>
"@
        $html = $html.Replace("__CONTENT__", $table)
}
else {
        $emptyLabel = if ($RelevanceHighOnly) { "Relevance = High" } elseif ($UrgencyOnly) { "UrgencyScore >= 50" } else { "All Items" }
        $empty = @"
        <section id="tab-detail" class="tab-pane">
            <div class="empty">
                抽出条件 ($emptyLabel) に該当する項目はありませんでした。
            </div>
        </section>
"@
        $html = $html.Replace("__CONTENT__", $empty)
}

$outputDirectory = Split-Path -Parent $OutputPath
if ([string]::IsNullOrWhiteSpace($outputDirectory)) {
    $outputDirectory = "."
}

if (-not (Test-Path -LiteralPath $outputDirectory)) {
    New-Item -Path $outputDirectory -ItemType Directory -Force | Out-Null
}

$html | Set-Content -Path $OutputPath -Encoding utf8
Write-Host "Wrote $OutputPath"
