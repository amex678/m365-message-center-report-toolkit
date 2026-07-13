param(
  [string]$OutputPath = "",
    [int]$UrgentWindowDays = 14,
    [int]$RecentDays = 0,
  [string]$AccessToken = "",
  [switch]$UseDeviceCode,
  [string]$TenantId = "organizations",
  [switch]$RelevanceHighOnly,
  [switch]$UrgencyOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace($OutputPath)) {
  $ts = (Get-Date).ToString("yyyyMMdd-HHmmss")
  $OutputPath = Join-Path $PSScriptRoot ("message-center-report-api-" + $ts + ".html")
}

function Initialize-GraphModule {
  if (-not (Get-Module -ListAvailable -Name Microsoft.Graph.Authentication)) {
    Write-Host "Installing Microsoft.Graph.Authentication ..."
    Install-Module Microsoft.Graph.Authentication -Scope CurrentUser -Force -AllowClobber
  }

  Import-Module Microsoft.Graph.Authentication -ErrorAction Stop
}

function Connect-GraphForMessageCenter {
  param(
    [string]$Tenant = "organizations",
    [switch]$UseDeviceCodeAuth
  )

  $ctx = Get-MgContext -ErrorAction SilentlyContinue
  if ($null -ne $ctx -and $ctx.Scopes -contains "ServiceMessage.Read.All") {
    return
  }

  $connectParams = @{
    Scopes    = "ServiceMessage.Read.All"
    NoWelcome = $true
  }

  if (-not [string]::IsNullOrWhiteSpace($Tenant)) {
    $connectParams["TenantId"] = $Tenant
  }

  if ($UseDeviceCodeAuth) {
    $connectParams["UseDeviceCode"] = $true
  }

  Connect-MgGraph @connectParams | Out-Null
}

function Get-GraphAccessTokenFromAz {
  try {
    $token = az account get-access-token --resource-type ms-graph --query accessToken -o tsv 2>$null
    if (-not [string]::IsNullOrWhiteSpace($token)) {
      return $token.Trim()
    }
  }
  catch {
    return $null
  }
  return $null
}

function Get-GraphAccessTokenWithDeviceCode {
  param(
    [string]$Tenant = "organizations"
  )

  # Public client used by Azure CLI app registration for device code auth.
  $clientId = "04b07795-8ddb-461a-bbee-02f9e1bf7b46"
  $authority = "https://login.microsoftonline.com/$Tenant/oauth2"
  $deviceCodeUri = "$authority/devicecode"
  $tokenUri = "$authority/token"

  try {
    $deviceResp = Invoke-RestMethod -Method POST -Uri $deviceCodeUri -ContentType "application/x-www-form-urlencoded" -Body @{
      client_id = $clientId
      resource  = "https://graph.microsoft.com"
    }
  }
  catch {
    throw "Failed to start device code sign-in. $($_.Exception.Message)"
  }

  if ($deviceResp.message) {
    Write-Host $deviceResp.message
  }
  else {
    Write-Host "Open $($deviceResp.verification_url) and enter code: $($deviceResp.user_code)"
  }

  $interval = 5
  if ($deviceResp.interval) {
    $interval = [int]$deviceResp.interval
  }

  $expireAt = (Get-Date).AddSeconds([int]$deviceResp.expires_in)

  while ((Get-Date) -lt $expireAt) {
    Start-Sleep -Seconds $interval
    try {
      $tokenResp = Invoke-RestMethod -Method POST -Uri $tokenUri -ContentType "application/x-www-form-urlencoded" -Body @{
        grant_type = "urn:ietf:params:oauth:grant-type:device_code"
        client_id  = $clientId
        code       = $deviceResp.device_code
        resource   = "https://graph.microsoft.com"
      }

      if (-not [string]::IsNullOrWhiteSpace($tokenResp.access_token)) {
        return $tokenResp.access_token.Trim()
      }
    }
    catch {
      $raw = $_.ErrorDetails.Message
      $errCode = $null
      if (-not [string]::IsNullOrWhiteSpace($raw)) {
        try {
          $json = $raw | ConvertFrom-Json
          $errCode = $json.error
        }
        catch {
          $errCode = $null
        }
      }

      switch ($errCode) {
        "authorization_pending" { continue }
        "slow_down" {
          $interval += 5
          continue
        }
        "authorization_declined" { throw "Device code sign-in was declined." }
        "expired_token" { throw "Device code expired before authentication completed." }
        default {
          if ($errCode) {
            throw "Device code sign-in failed: $errCode"
          }
          throw "Device code sign-in failed. $($_.Exception.Message)"
        }
      }
    }
  }

  throw "Device code sign-in timed out."
}

function Get-AllServiceMessages {
  param(
    [string]$AccessToken,
    [switch]$UseGraphModule
  )

    $top = 100
    $baseUrl = "https://graph.microsoft.com/beta/admin/serviceAnnouncement/messages"
    $all = @()
    $seen = @{}
    $skip = 0

    while ($true) {
    $pageUrl = "${baseUrl}?`$top=$top&`$skip=$skip"
    if (-not [string]::IsNullOrWhiteSpace($AccessToken)) {
      $headers = @{ Authorization = "Bearer $AccessToken" }
      try {
        $res = Invoke-RestMethod -Method GET -Uri $pageUrl -Headers $headers
      }
      catch {
        $statusCode = $null
        if ($_.Exception.Response -and $_.Exception.Response.StatusCode) {
          $statusCode = [int]$_.Exception.Response.StatusCode
        }
        throw "Graph API call failed (status: $statusCode). Verify Azure CLI login plus permissions: ServiceMessage.Read.All and Message Center Reader role."
      }
    }
    elseif ($UseGraphModule) {
      try {
        $res = Invoke-MgGraphRequest -Method GET -Uri $pageUrl -OutputType PSObject
      }
      catch {
        throw "Graph PowerShell call failed. Verify consent for ServiceMessage.Read.All and Message Center Reader role. $($_.Exception.Message)"
      }
    }
    else {
      throw "AccessToken is required. Sign in with Azure CLI and re-run."
    }

      $pageItems = $null

      if ($res -is [System.Collections.IDictionary]) {
        if ($res.Contains("value")) {
          $pageItems = $res["value"]
        }
      }
      else {
        if ($res.PSObject.Properties.Name -contains "value") {
          $pageItems = $res.value
        }
      }

      $items = @($pageItems)
      if ($items.Count -eq 0) {
        break
      }

      foreach ($item in $items) {
        $id = [string]$item.id
        if (-not [string]::IsNullOrWhiteSpace($id) -and -not $seen.ContainsKey($id)) {
          $seen[$id] = $true
          $all += $item
        }
      }

      if ($items.Count -lt $top) {
        break
      }

      $skip += $top
    }

    return $all
}

function Get-UrgencyScore {
    param(
        [Parameter(Mandatory = $true)]
        [pscustomobject]$Message,
        [datetime]$Now,
        [int]$UrgentWindow
    )

    $score = 0

    if ($Message.severity -match "high|critical") {
        $score += 40
    }

    if ($Message.isMajorChange -eq $true) {
        $score += 25
    }

    if ($null -ne $Message.actionRequiredByDateTime -and $Message.actionRequiredByDateTime -ne "") {
        $due = [datetime]$Message.actionRequiredByDateTime
        if ($due -le $Now.AddDays($UrgentWindow)) {
            $score += 40
        }
        elseif ($due -le $Now.AddDays($UrgentWindow * 2)) {
            $score += 20
        }
    }

    if ($Message.category -match "preventOrFixIssue") {
        $score += 20
    }

    if ($Message.category -match "planForChange") {
        $score += 10
    }

    if ($score -gt 100) {
        return 100
    }

    return $score
}

function Get-RecommendedActions {
    param(
        [Parameter(Mandatory = $true)]
        [pscustomobject]$Message
    )

    $actions = New-Object System.Collections.Generic.List[string]

    $title = [string]$Message.title
    $bodyText = ""
    if ($Message.body -and $Message.body.content) {
      $bodyText = Convert-ToPlainText -InputText $Message.body.content
    }
    $combined = ($title + " " + $bodyText).ToLowerInvariant()

    $dueDays = $null
    if ($null -ne $Message.actionRequiredByDateTime -and $Message.actionRequiredByDateTime -ne "") {
        $dueDays = [int][math]::Floor((([datetime]$Message.actionRequiredByDateTime) - (Get-Date)).TotalDays)
    }

    if ($Message.category -match "preventOrFixIssue") {
      $actions.Add("当日中に運用インシデントを起票し、影響ユーザー数・影響機能・暫定回避策・恒久対策を4項目で記録")
    }

    if ($Message.category -match "planForChange") {
      $actions.Add("CAB向け変更チケットを作成し、実施ウィンドウ・検証結果・ロールバック条件(30分以内復旧)を明記")
    }

    if ($null -ne $dueDays) {
      if ($dueDays -lt 0) {
        $over = [math]::Abs($dueDays)
        $actions.Add("期限超過 $over 日: 直ちにエスカレーションし、本日中に是正計画と暫定回避策を提示")
      }
      elseif ($dueDays -le 7) {
        $actions.Add("期限まで $dueDays 日: P1として本日中に担当者確定、48時間以内に検証完了、週次ではなく日次で進捗確認")
      }
      elseif ($dueDays -le 30) {
        $actions.Add("期限まで $dueDays 日: 今週中に検証環境で再現確認し、来週の本番展開枠を確保")
      }
    }

    if ($combined -match "retire|retirement|deprecat|end of support|sunset") {
      $actions.Add("廃止対象機能の利用棚卸しを実施し、代替機能への移行計画(対象/手順/期限/責任者)をRunbook化")
    }

    if ($combined -match "action required|required update|must|take action") {
      $actions.Add("必須対応としてチェックリスト化し、未完了項目はAzure DevOps/Jiraで期限アラート付きタスク管理")
    }

    if ($combined -match "dns|domain|tls|certificate|cert|auth|entra|oauth|token") {
      $actions.Add("認証・証明書・DNS変更は検証テナントで事前テストし、切替後30分はAzure Monitorで認証失敗率を監視")
    }

    if ($combined -match "cve|security|vulnerability|defender|secure boot") {
      $actions.Add("脆弱性対応としてDefender/Sentinelアラート条件を追加し、適用後は再検知ゼロを完了基準に設定")
    }

    if ($combined -match "powershell|graph api|script|cmdlet") {
      $actions.Add("依存スクリプトを棚卸しし、Graph/PowerShellの非互換変更を先に修正してステージングで回帰テストを実施")
    }

    if ($Message.services -and $Message.services.Count -gt 0) {
      $svc = ($Message.services -join ", ")
      if ($svc -match "Microsoft Teams") {
        $actions.Add("Teams管理センターで Meeting/Calling/App policy を確認し、パイロット(5%)→段階展開(25%/100%)で適用")
      }
      if ($svc -match "Exchange Online") {
        $actions.Add("Exchange Onlineのメールフロー/トランスポートルール依存を確認し、運用ジョブ・監視クエリを同時更新")
      }
      if ($svc -match "SharePoint Online|OneDrive") {
        $actions.Add("SharePoint/OneDrive の共有・保持・外部共有設定を点検し、影響サイトで先行検証後に全体展開")
      }
      if ($svc -match "Intune") {
        $actions.Add("Intuneでは対象デバイスを動的グループで分割し、準拠ポリシー/構成ポリシーを段階展開して失敗率を監視")
      }
      if ($svc -match "Copilot") {
        $actions.Add("CopilotはPurviewのDLP/保持/感度ラベル整合を確認し、対象部門のプロンプト運用ガイドを更新")
      }
      $actions.Add("関連サービス ($svc) の変更内容をRunbookへ追記し、監視項目(KPI/アラート閾値)を同時更新")
    }

    if ($Message.isMajorChange -eq $true) {
      $actions.Add("主要変更として業務影響レビューを実施し、FAQ・周知テンプレート・問い合わせ一次対応手順を事前配布")
    }

    if ($null -ne $Message.actionRequiredByDateTime -and $Message.actionRequiredByDateTime -ne "") {
      $due = ([datetime]$Message.actionRequiredByDateTime).ToString("yyyy-MM-dd")
      $actions.Add("期限 ($due) から逆算して担当者・中間マイルストーン・完了条件(検証証跡URL付き)を明文化")
    }

    if ($actions.Count -eq 0) {
      $actions.Add("対象機能の利用有無を確認し、影響なし/ありの判定根拠を記録して通常変更プロセスへ連携")
    }

    $result = @($actions | Select-Object -Unique)
    if ($result.Count -gt 7) {
        return $result[0..6]
    }
    return $result
}

  function Get-OwnerRoles {
    param(
      [Parameter(Mandatory = $true)]
      [pscustomobject]$Message
    )

    $roles = New-Object System.Collections.Generic.List[string]

    $title = [string]$Message.title
    $bodyText = ""
    if ($Message.body -and $Message.body.content) {
      $bodyText = Convert-ToPlainText -InputText $Message.body.content
    }
    $combined = ($title + " " + $bodyText).ToLowerInvariant()

    $roles.Add("M365 サービス管理者")

    if ($Message.services -and $Message.services.Count -gt 0) {
      $svc = ($Message.services -join ", ")
      if ($svc -match "Microsoft Teams") { $roles.Add("Teams 管理者") }
      if ($svc -match "Exchange Online") { $roles.Add("Exchange 管理者") }
      if ($svc -match "SharePoint Online|OneDrive") { $roles.Add("SharePoint 管理者") }
      if ($svc -match "Intune") { $roles.Add("Intune 管理者") }
      if ($svc -match "Copilot|Purview") { $roles.Add("情報保護/コンプライアンス管理者") }
      if ($svc -match "Defender|Sentinel|Windows") { $roles.Add("セキュリティ運用担当") }
    }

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

function Convert-ToPlainText {
    param([string]$InputText)
    if ([string]::IsNullOrWhiteSpace($InputText)) {
        return ""
    }

    $decoded = [System.Net.WebUtility]::HtmlDecode($InputText)
    $plain = [regex]::Replace($decoded, "<[^>]+>", " ")
    $plain = [regex]::Replace($plain, "\s+", " ").Trim()
    return $plain
}

function Get-PreviewText {
    param([pscustomobject]$Message)

    if ($Message.body -and $Message.body.content) {
        return (Convert-ToPlainText -InputText $Message.body.content)
    }

    if ($Message.summary -and $Message.summary.value) {
        return (Convert-ToPlainText -InputText $Message.summary.value)
    }

    if ($Message.viewPoint -and $Message.viewPoint -is [string]) {
        return (Convert-ToPlainText -InputText $Message.viewPoint)
    }

    return ""
}

function Get-StatusColor {
    param([int]$Score)

    if ($Score -ge 75) { return "critical" }
    if ($Score -ge 50) { return "high" }
    if ($Score -ge 30) { return "medium" }
    return "low"
}

  function Get-MessageRelevance {
    param([pscustomobject]$Message)

    $raw = $null
    if ($Message.PSObject.Properties.Name -contains "relevance") {
      $raw = [string]$Message.relevance
    }
    elseif ($Message.PSObject.Properties.Name -contains "viewPoint") {
      $raw = [string]$Message.viewPoint
    }

    if (-not [string]::IsNullOrWhiteSpace($raw)) {
      $v = $raw.Trim().ToLowerInvariant()
      if ($v -match "high|important|actionrequired|critical") {
        return [pscustomobject]@{ Level = "High"; Source = "API" }
      }
      if ($v -match "medium|normal|default") {
        return [pscustomobject]@{ Level = "Medium"; Source = "API" }
      }
      if ($v -match "low") {
        return [pscustomobject]@{ Level = "Low"; Source = "API" }
      }
    }

    # Fallback relevance estimation when API does not expose an explicit relevance field.
    if (
      $Message.isMajorChange -eq $true -or
      ($Message.severity -match "high|critical") -or
      ($Message.category -match "preventOrFixIssue")
    ) {
      return [pscustomobject]@{ Level = "High"; Source = "Derived" }
    }

    if ($Message.category -match "planForChange") {
      return [pscustomobject]@{ Level = "Medium"; Source = "Derived" }
    }

    return [pscustomobject]@{ Level = "Low"; Source = "Derived" }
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

$accessToken = $AccessToken
$useGraphModule = $false

if ([string]::IsNullOrWhiteSpace($accessToken)) {
  try {
    Initialize-GraphModule
    Connect-GraphForMessageCenter -Tenant $TenantId -UseDeviceCodeAuth:$UseDeviceCode
    $useGraphModule = $true
    Write-Host "Auth mode: Microsoft Graph PowerShell"
  }
  catch {
    if ($UseDeviceCode) {
      $accessToken = Get-GraphAccessTokenWithDeviceCode -Tenant $TenantId
    }
    else {
      $accessToken = Get-GraphAccessTokenFromAz
    }

    if ([string]::IsNullOrWhiteSpace($accessToken)) {
      throw "Failed to authenticate with both Graph PowerShell and Azure CLI token. Required permission/role: ServiceMessage.Read.All and Message Center Reader. GraphAuthError: $($_.Exception.Message)"
    }

    Write-Host "Auth mode: Azure CLI token fallback"
  }
}

$now = Get-Date
try {
  if ($useGraphModule) {
    $allMessages = Get-AllServiceMessages -UseGraphModule
  }
  else {
    $allMessages = Get-AllServiceMessages -AccessToken $accessToken
  }
}
catch {
  if ($useGraphModule) {
    throw "Failed to retrieve Message Center items via Graph PowerShell auth. $($_.Exception.Message)"
  }

  try {
    Initialize-GraphModule
    Connect-GraphForMessageCenter -Tenant $TenantId -UseDeviceCodeAuth:$UseDeviceCode
    $allMessages = Get-AllServiceMessages -UseGraphModule
    Write-Host "Data path switched to Microsoft Graph PowerShell after token path failure"
  }
  catch {
    throw "Failed to retrieve Message Center items. Token path error: $($_.Exception.Message)"
  }
}

$recentCutoff = $null
if ($RecentDays -gt 0) {
  $recentCutoff = $now.AddDays(-1 * $RecentDays)
}

$ranked = @($allMessages |
    Where-Object {
    if ($null -eq $recentCutoff) {
      return $true
    }

    $modifiedOk = $false
    if ($_.lastModifiedDateTime) {
      $modifiedOk = ([datetime]$_.lastModifiedDateTime) -ge $recentCutoff
        }
        $modifiedOk
    } |
    ForEach-Object {
        $score = Get-UrgencyScore -Message $_ -Now $now -UrgentWindow $UrgentWindowDays
        $actions = Get-RecommendedActions -Message $_
        $ownerRoles = Get-OwnerRoles -Message $_
        $preview = Get-PreviewText -Message $_
        $relevance = Get-MessageRelevance -Message $_
        $priority = Get-AdminPriority -Message $_ -Now $now
        [pscustomobject]@{
            Id                      = $_.id
            Title                   = $_.title
            Category                = $_.category
            Severity                = $_.severity
            IsMajorChange           = $_.isMajorChange
            ActionRequiredByDate    = if ($_.actionRequiredByDateTime) { ([datetime]$_.actionRequiredByDateTime).ToString("yyyy-MM-dd") } else { "-" }
            LastModifiedDate        = if ($_.lastModifiedDateTime) { ([datetime]$_.lastModifiedDateTime).ToString("yyyy-MM-dd") } else { "-" }
            Services                = if ($_.services) { ($_.services -join ", ") } else { "-" }
            UrgencyScore            = $score
            UrgencyLevel            = Get-StatusColor -Score $score
            Relevance               = $relevance.Level
            RelevanceSource         = $relevance.Source
            OwnerRoles              = $ownerRoles
            PriorityTier            = $priority.Tier
            PriorityNote            = $priority.Note
            PriorityWeight          = Get-PrioritySortWeight -Tier $priority.Tier
            RecommendedActions      = $actions
            Preview                 = if ($preview.Length -gt 250) { $preview.Substring(0, 250) + "..." } else { $preview }
        }
    } |
      Sort-Object -Property PriorityWeight, UrgencyScore, ActionRequiredByDate -Descending)

      $filtered = $null
      if ($RelevanceHighOnly) {
        $filtered = @($ranked | Where-Object { $_.Relevance -eq "High" })
      }
      elseif ($UrgencyOnly) {
        $filtered = @($ranked | Where-Object { $_.UrgencyScore -ge 50 })
      }
      else {
        $filtered = @($ranked)
      }

$rowsHtml = ""
      foreach ($m in $filtered) {
    $actionItems = @($m.RecommendedActions)
    $actionList = ($actionItems | ForEach-Object { "<li>$($_)</li>" }) -join ""
    $initialAction = if ($actionItems.Count -gt 0) { $actionItems[0] } else { "本文確認" }
    $rowsHtml += @"
    <tr class='$($m.UrgencyLevel)' data-due='$($m.ActionRequiredByDate)' data-modified='$($m.LastModifiedDate)'>
      <td>$($m.PriorityTier)</td>
      <td>$($m.UrgencyScore)</td>
      <td><span class="compact-title">$($m.Title)</span></td>
      <td>$($m.ActionRequiredByDate)</td>
      <td>$($m.Services)</td>
      <td>$($m.OwnerRoles)</td>
      <td>
        <details class="row-details">
          <summary>$initialAction</summary>
          <div class="details-meta">Category: $($m.Category) / Severity: $($m.Severity) / Relevance: $($m.Relevance) ($($m.RelevanceSource)) / 最終更新: $($m.LastModifiedDate)</div>
          <ul>$actionList</ul>
        </details>
      </td>
    </tr>
"@
}

$generatedAt = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
$totalCount = $allMessages.Count
$rankedCount = $ranked.Count
$filteredCount = $filtered.Count
$analysisScopeLabel = if ($RecentDays -gt 0) { "分析対象件数(直近 $RecentDays 日)" } else { "分析対象件数(全量)" }
$scopeDescription = if ($RecentDays -gt 0) { "分析対象は直近 $RecentDays 日で絞り込み" } else { "分析対象は全量" }
$modeLabel = if ($RelevanceHighOnly) { "Relevance = High" } elseif ($UrgencyOnly) { "UrgencyScore >= 50" } else { "All Items" }
$countLabel = if ($RelevanceHighOnly) { "High Relevance件数" } elseif ($UrgencyOnly) { "緊急対応件数" } else { "表示件数(全件)" }

$allP1Count = @($ranked | Where-Object { $_.PriorityTier -eq "P1" }).Count
$allP2Count = @($ranked | Where-Object { $_.PriorityTier -eq "P2" }).Count
$allP3Count = @($ranked | Where-Object { $_.PriorityTier -eq "P3" }).Count
$p1Count = @($filtered | Where-Object { $_.PriorityTier -eq "P1" }).Count
$p2Count = @($filtered | Where-Object { $_.PriorityTier -eq "P2" }).Count
$p3Count = @($filtered | Where-Object { $_.PriorityTier -eq "P3" }).Count
$due7Count = @($filtered | Where-Object {
  $_.ActionRequiredByDate -ne "-" -and ([datetime]$_.ActionRequiredByDate) -le $now.AddDays(7)
}).Count
$majorCount = @($filtered | Where-Object { $_.IsMajorChange -eq $true }).Count

$top10 = @($filtered | Select-Object -First 10)
$top10Rows = ""
foreach ($m in $top10) {
  $topActions = @($m.RecommendedActions)
  $initialAction = if ($topActions.Count -gt 0) { $topActions[0] } else { "本文確認" }
  $ownerRole = if ([string]::IsNullOrWhiteSpace($m.OwnerRoles)) { "M365 サービス管理者" } else { $m.OwnerRoles }
  $top10Rows += @"
    <tr>
    <td>$($m.PriorityTier)</td>
    <td>$($m.Title)</td>
    <td>$($m.ActionRequiredByDate)</td>
    <td>$($m.Services)</td>
    <td>$ownerRole</td>
    <td>$initialAction</td>
    </tr>
"@
}

$serviceCounter = @{}
foreach ($m in $filtered) {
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
  $serviceRows += "<tr><td>$svcRank</td><td>$($entry.Key)</td><td>$($entry.Value)</td></tr>"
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
      <div class="meta">生成日時: $generatedAt / API: Microsoft Graph beta / 判定: $modeLabel</div>
    </div>

    <section class="summary">
      <div class="box">
        <div class="label">取得件数 (API全量)</div>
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
          <span class="badge">全量 Tier合計: $($allP1Count + $allP2Count + $allP3Count) 件</span>
          <span class="badge p1">全量 P1: $allP1Count 件</span>
          <span class="badge p2">全量 P2: $allP2Count 件</span>
          <span class="badge p3">全量 P3: $allP3Count 件</span>
        </div>
        <div class="badge-row">
          <span class="badge">抽出 Tier合計: $($p1Count + $p2Count + $p3Count) 件</span>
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
      備考: 全量は API 取得件数、現在表示件数はタブ内フィルター適用後の件数です。推奨アクションはサービス種別と告知内容のキーワードを基に具体化しています。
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

$target = Resolve-Path -LiteralPath $outputDirectory -ErrorAction SilentlyContinue
if (-not $target) {
  New-Item -Path $outputDirectory -ItemType Directory -Force | Out-Null
}

Set-Content -Path $OutputPath -Value $html -Encoding UTF8

Write-Host "Report generated: $OutputPath"
