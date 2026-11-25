# One-click Xiaomi Band / Apple Watch Health Webhook Test (PowerShell)
param(
  [string]$GatewayUrl = "https://chat.your-domain.com",
  [string]$Token = "REPLACE_WITH_YOUR_RANDOM_ACCESS_TOKEN"
)

$uri = "$($GatewayUrl.TrimEnd('/'))/api/v1/health/webhook"
$headers = @{
  "Authorization" = "Bearer $Token"
  "Content-Type"  = "application/json; charset=utf-8"
}
$payload = Get-Content -Raw -Encoding UTF8 (Join-Path $PSScriptRoot "xiaomi_band_webhook_payload.json")

Write-Host "POST $uri ..."
$res = Invoke-RestMethod -Method Post -Uri $uri -Headers $headers -Body $payload -TimeoutSec 15
$res | ConvertTo-Json -Depth 6
