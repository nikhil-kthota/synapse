# Puts the Synapse backend on this laptop online for the fixed site https://nikhil-kthota.github.io/synapse/
#
# The UI is static on GitHub Pages. This script opens a free Cloudflare quick tunnel to the backend
# (its address changes every run) and writes that address to api.json on the repo's `tunnel` branch,
# where the Pages UI looks it up. Needs: cloudflared, and the GitHub CLI logged in (gh auth login).
# Usage (from the repo root):  powershell -ExecutionPolicy Bypass -File .\tunnel.ps1
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot

function Test-Url($url) {
    try { Invoke-WebRequest $url -UseBasicParsing -TimeoutSec 5 | Out-Null; $true } catch { $false }
}

# True if a native command exits 0. (Windows PowerShell turns redirected stderr into errors under 'Stop'.)
function Test-Exit([scriptblock]$command) {
    $ErrorActionPreference = 'Continue'
    & $command *> $null
    $LASTEXITCODE -eq 0
}

# Calls the GitHub API with a JSON body sent from a file, which avoids PowerShell's quoting pitfalls.
function Invoke-GitHub($method, $path, $body) {
    $ErrorActionPreference = 'Continue'
    # .NET rather than New-TemporaryFile, which isn't always loadable when Windows PowerShell is
    # started from PowerShell 7.
    $file = [IO.Path]::GetTempFileName()
    try {
        # No byte-order mark: GitHub rejects JSON that starts with one (Set-Content -Encoding utf8 adds it on 5.1).
        [IO.File]::WriteAllText($file, ($body | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding $false))
        $out = gh api -X $method $path --input $file 2>&1
        if ($LASTEXITCODE -ne 0) { throw "GitHub API $method $path failed: $out" }
        ($out | Out-String) | ConvertFrom-Json
    } finally { Remove-Item $file -ErrorAction SilentlyContinue }
}

# Writes api.json on the `tunnel` branch, creating the branch (with no shared history) the first time.
function Publish-ApiUrl($repo, $apiUrl) {
    $ErrorActionPreference = 'Continue'
    $json = [ordered]@{ apiUrl = $apiUrl; updatedAt = (Get-Date).ToUniversalTime().ToString('o') } | ConvertTo-Json
    $existing = gh api "repos/$repo/contents/api.json?ref=tunnel" --jq .sha 2>$null
    if ($LASTEXITCODE -eq 0 -and $existing) {
        $message = if ($apiUrl) { "Tunnel online: $apiUrl" } else { 'Tunnel offline' }
        Invoke-GitHub PUT "repos/$repo/contents/api.json" @{
            message = $message; branch = 'tunnel'; sha = "$existing".Trim()
            content = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json))
        } | Out-Null
    } else {
        $tree = Invoke-GitHub POST "repos/$repo/git/trees" @{
            tree = @(@{ path = 'api.json'; mode = '100644'; type = 'blob'; content = $json })
        }
        $commit = Invoke-GitHub POST "repos/$repo/git/commits" @{
            message = 'Tunnel address for the GitHub Pages UI (written by tunnel.ps1)'; tree = $tree.sha; parents = @()
        }
        Invoke-GitHub POST "repos/$repo/git/refs" @{ ref = 'refs/heads/tunnel'; sha = $commit.sha } | Out-Null
    }
}

# --- Checks -----------------------------------------------------------------------------------
$cloudflared = (Get-Command cloudflared -ErrorAction SilentlyContinue).Source
if (-not $cloudflared) {
    $cloudflared = @("$env:ProgramFiles\cloudflared\cloudflared.exe", "${env:ProgramFiles(x86)}\cloudflared\cloudflared.exe") |
        Where-Object { Test-Path $_ } | Select-Object -First 1
}
if (-not $cloudflared) { throw 'cloudflared is not installed. Run:  winget install --id Cloudflare.cloudflared' }
if (-not (Get-Command gh -ErrorAction SilentlyContinue)) { throw 'GitHub CLI is not installed. Run:  winget install --id GitHub.cli' }
if (-not (Test-Exit { gh auth status })) { throw 'GitHub CLI is not logged in. Run:  gh auth login' }
if (-not (Test-Path .env)) { throw 'No .env yet. Run .\start.ps1 once first to create it.' }
$repo = gh repo view --json nameWithOwner --jq .nameWithOwner
$owner, $name = $repo -split '/'
$site = "https://$owner.github.io/$name/"

# --- Local services ---------------------------------------------------------------------------
Write-Host '[1/4] Starting PostgreSQL (Docker)...'
if (-not (Test-Exit { docker info })) {
    Start-Process "$env:ProgramFiles\Docker\Docker\Docker Desktop.exe"
    for ($i = 0; $i -lt 60 -and -not (Test-Exit { docker info }); $i++) { Start-Sleep 3 }
}
docker compose up -d | Out-Null

Write-Host '[2/4] Checking the AI model (Ollama)...'
if (-not (Test-Url 'http://localhost:11434')) {
    if (Get-Command ollama -ErrorAction SilentlyContinue) { Start-Process ollama -ArgumentList 'serve' -WindowStyle Hidden }
    else { Write-Warning 'Ollama is not installed: analyses will run without AI documentation.' }
}

Write-Host '[3/4] Starting the backend (new window)...'
if (-not (Test-Url 'http://localhost:8080/actuator/health')) {
    Start-Process powershell -ArgumentList '-NoExit', '-Command', "Set-Location '$PSScriptRoot\backend'; .\mvnw.cmd spring-boot:run"
    Write-Host '      Waiting for it to come up (first start can take a few minutes)...'
    for ($i = 0; $i -lt 200 -and -not (Test-Url 'http://localhost:8080/actuator/health'); $i++) { Start-Sleep 3 }
    if (-not (Test-Url 'http://localhost:8080/actuator/health')) { throw 'Backend did not start: check its window for errors.' }
}

# --- Tunnel -----------------------------------------------------------------------------------
Write-Host '[4/4] Opening the tunnel and publishing its address...'
$log = Join-Path ([IO.Path]::GetTempPath()) 'synapse-cloudflared.log'
Remove-Item $log -ErrorAction SilentlyContinue
$tunnel = Start-Process $cloudflared -ArgumentList 'tunnel', '--no-autoupdate', '--url', 'http://localhost:8080' `
    -RedirectStandardError $log -WindowStyle Hidden -PassThru
try {
    $apiUrl = $null
    for ($i = 0; $i -lt 60 -and -not $apiUrl; $i++) {
        Start-Sleep 1
        $m = Select-String -Path $log -Pattern 'https://[a-z0-9-]+\.trycloudflare\.com' -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($m) { $apiUrl = $m.Matches[0].Value }
        if ($tunnel.HasExited) { throw "cloudflared exited. See $log" }
    }
    if (-not $apiUrl) { throw "No tunnel address after 60 s. See $log" }
    # New quick-tunnel hostnames take a few seconds to resolve.
    for ($i = 0; $i -lt 30 -and -not (Test-Url "$apiUrl/actuator/health"); $i++) { Start-Sleep 2 }

    Publish-ApiUrl $repo $apiUrl
    Write-Host ''
    Write-Host "  Synapse is online at:  $site" -ForegroundColor Green
    Write-Host "  (backend tunnel: $apiUrl)"
    Write-Host '  Keep this window open. Press Ctrl+C to take it offline.'
    while (-not $tunnel.HasExited) { Start-Sleep 2 }
    Write-Warning 'cloudflared stopped unexpectedly.'
} finally {
    Write-Host 'Taking the site offline...'
    if (-not $tunnel.HasExited) { Stop-Process -Id $tunnel.Id -ErrorAction SilentlyContinue }
    try { Publish-ApiUrl $repo $null; Write-Host 'Done: the site now shows the server as offline.' }
    catch { Write-Warning "Could not mark the site offline: $_" }
}
