# Hosts Synapse from this laptop on a public HTTPS link via a free Cloudflare quick tunnel.
# No Cloudflare account needed. The link changes every run and works while this window stays open.
# Usage (from the repo root):  powershell -ExecutionPolicy Bypass -File .\tunnel.ps1
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot

function Test-Url($url) {
    try { Invoke-WebRequest $url -UseBasicParsing -TimeoutSec 3 | Out-Null; $true } catch { $false }
}

$cloudflared = (Get-Command cloudflared -ErrorAction SilentlyContinue).Source
if (-not $cloudflared) {
    $cloudflared = @("$env:ProgramFiles\cloudflared\cloudflared.exe", "${env:ProgramFiles(x86)}\cloudflared\cloudflared.exe") |
        Where-Object { Test-Path $_ } | Select-Object -First 1
}
if (-not $cloudflared) { throw 'cloudflared is not installed. Run:  winget install --id Cloudflare.cloudflared' }
if (-not (Test-Path .env)) { throw 'No .env yet. Run .\start.ps1 once first to create it.' }

Write-Host '[1/5] Starting PostgreSQL (Docker)...'
docker info *> $null
if ($LASTEXITCODE -ne 0) {
    Start-Process "$env:ProgramFiles\Docker\Docker\Docker Desktop.exe"
    for ($i = 0; $i -lt 60; $i++) { Start-Sleep 3; docker info *> $null; if ($LASTEXITCODE -eq 0) { break } }
}
docker compose up -d | Out-Null

Write-Host '[2/5] Checking the AI model (Ollama)...'
if (-not (Test-Url 'http://localhost:11434')) {
    if (Get-Command ollama -ErrorAction SilentlyContinue) { Start-Process ollama -ArgumentList 'serve' -WindowStyle Hidden }
    else { Write-Warning 'Ollama is not installed: analyses will run without AI documentation.' }
}

Write-Host '[3/5] Starting the backend (new window)...'
if (-not (Test-Url 'http://localhost:8080/actuator/health')) {
    Start-Process powershell -ArgumentList '-NoExit', '-Command', "Set-Location '$PSScriptRoot\backend'; .\mvnw.cmd spring-boot:run"
    Write-Host '      Waiting for it to come up (first start can take a few minutes)...'
    for ($i = 0; $i -lt 200 -and -not (Test-Url 'http://localhost:8080/actuator/health'); $i++) { Start-Sleep 3 }
    if (-not (Test-Url 'http://localhost:8080/actuator/health')) { throw 'Backend did not start: check its window for errors.' }
}

Write-Host '[4/5] Building the UI and serving it on http://localhost:4173/synapse/ (new window)...'
if (-not (Test-Path node_modules)) { npm install }
npx vite build --mode tunnel --outDir dist-tunnel --logLevel warn
if (-not (Test-Url 'http://localhost:4173/synapse/')) {
    Start-Process powershell -ArgumentList '-NoExit', '-Command', "Set-Location '$PSScriptRoot'; npx vite preview --outDir dist-tunnel"
    for ($i = 0; $i -lt 30 -and -not (Test-Url 'http://localhost:4173/synapse/'); $i++) { Start-Sleep 1 }
}

Write-Host '[5/5] Opening the public tunnel...'
Write-Host '      Your public link is the https://....trycloudflare.com address printed below; add /synapse/ to it.'
Write-Host '      Keep this window open. Press Ctrl+C to take the site offline.'
& $cloudflared tunnel --no-autoupdate --url http://localhost:4173
