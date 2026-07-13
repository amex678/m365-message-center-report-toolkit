$ts=(Get-Date).ToString('yyyyMMdd-HHmmss')
$apiOut=".\message-center-report-api\message-center-report-api-compare-$ts.html"
$mcpOut=".\message-center-report-mcp\message-center-report-mcp-compare-$ts.html"

Write-Host "Running API..."
pwsh -NoProfile -ExecutionPolicy Bypass -File .\message-center-report-api\message-center-report-api.ps1 -OutputPath $apiOut
$apiCode=$LASTEXITCODE

Write-Host "Running MCP..."
pwsh -NoProfile -ExecutionPolicy Bypass -File .\message-center-report-mcp\message-center-report-mcp.ps1 -OutputPath $mcpOut
$mcpCode=$LASTEXITCODE

$apiExists = Test-Path $apiOut
$mcpExists = Test-Path $mcpOut

$apiSize = if ($apiExists) { (Get-Item $apiOut).Length } else { 0 }
$mcpSize = if ($mcpExists) { (Get-Item $mcpOut).Length } else { 0 }

Write-Host "--- RESULTS ---"
Write-Host "API_OUT=$apiOut"
Write-Host "API_CODE=$apiCode"
Write-Host "API_EXISTS=$apiExists"
Write-Host "API_SIZE=$apiSize"

Write-Host "MCP_OUT=$mcpOut"
Write-Host "MCP_CODE=$mcpCode"
Write-Host "MCP_EXISTS=$mcpExists"
Write-Host "MCP_SIZE=$mcpSize"
