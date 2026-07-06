param(
    [string]$OutputPath = ".\message-center-report-mcp.html",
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

function Initialize-MsalModule {
    if (-not (Get-Module -ListAvailable -Name MSAL.PS)) {
        Install-Module MSAL.PS -Scope CurrentUser -Force -AllowClobber
    }

    Import-Module MSAL.PS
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

    if ([string]::IsNullOrWhiteSpace($TenantId)) {
        throw "TenantId is required when AccessToken is not provided."
    }

    Initialize-MsalModule
    $token = Get-MsalToken -TenantId $TenantId -ClientId $ClientId -Scopes $Scope -DeviceCode
    if ($null -eq $token -or [string]::IsNullOrWhiteSpace($token.AccessToken)) {
        throw "Failed to acquire an access token for the MCP server."
    }

    return $token.AccessToken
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

$rows = ($rendered | ForEach-Object {
@"
    <tr>
      <td>$($_.UrgencyScore)</td>
      <td>$($_.Title)</td>
      <td>$($_.ActionRequiredByDate)</td>
      <td>$($_.Services)</td>
      <td>$($_.OwnerRoles)</td>
      <td>$($_.Relevance)</td>
      <td>$($_.RecommendedAction)</td>
    </tr>
"@
}) -join "`n"

$html = @"
<!doctype html>
<html lang="ja">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>Message Center Report - MCP</title>
  <style>
    body { font-family: Segoe UI, Yu Gothic UI, sans-serif; margin: 24px; color: #123; background: #f6f9fc; }
    h1 { margin: 0 0 8px; }
    .meta { color: #567; margin-bottom: 20px; }
    .card { background: #fff; border: 1px solid #d7e0ea; border-radius: 12px; padding: 16px; margin-bottom: 18px; }
    table { width: 100%; border-collapse: collapse; background: #fff; }
    th, td { border-bottom: 1px solid #e5ebf2; padding: 10px 12px; text-align: left; vertical-align: top; }
    th { background: #eef4fb; }
    .badge { display: inline-block; padding: 2px 8px; border-radius: 999px; background: #e8f2ff; margin-right: 6px; }
  </style>
</head>
<body>
  <h1>Message Center Report - MCP</h1>
  <div class="meta">Generated: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') | Total: $($allMessages.Count) | Visible: $($rendered.Count)</div>
  <div class="card">
    <span class="badge">P1: $(@($rendered | Where-Object { $_.UrgencyScore -ge 75 }).Count)</span>
    <span class="badge">P2: $(@($rendered | Where-Object { $_.UrgencyScore -ge 50 -and $_.UrgencyScore -lt 75 }).Count)</span>
    <span class="badge">High Relevance: $(@($rendered | Where-Object { $_.Relevance -eq 'High' }).Count)</span>
  </div>
  <table>
    <thead>
      <tr>
        <th>Score</th>
        <th>Title</th>
        <th>Due</th>
        <th>Service</th>
        <th>Owner Roles</th>
        <th>Relevance</th>
        <th>Recommended Action</th>
      </tr>
    </thead>
    <tbody>
$rows
    </tbody>
  </table>
</body>
</html>
"@

$html | Set-Content -Path $OutputPath -Encoding utf8
Write-Host "Wrote $OutputPath"
