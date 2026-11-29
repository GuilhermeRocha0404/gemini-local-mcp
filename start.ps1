[CmdletBinding()]
param(
    [switch]$FollowLogs,
    [switch]$Rebuild,
    [int]$DockerTimeoutSeconds = 300
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
Set-Location $PSScriptRoot

function Write-Step([int]$pct, [string]$msg) {
    Write-Host "[PROGRESS:$pct] $msg" -ForegroundColor Cyan
}
function Write-Info([string]$msg) { Write-Host "[INFO] $msg" -ForegroundColor Cyan }
function Write-Ok([string]$msg)   { Write-Host "[OK]   $msg" -ForegroundColor Green }
function Write-Warn([string]$msg) { Write-Host "[WARN] $msg" -ForegroundColor Yellow }
function Write-Fail([string]$msg) { Write-Host "[ERROR] $msg" -ForegroundColor Red; exit 1 }

# Ensure default Docker and Tailscale paths are available in the current session PATH
foreach ($extraPath in @("$env:ProgramFiles\Docker\Docker\resources\bin", "$env:ProgramFiles\Tailscale")) {
    if ((Test-Path -LiteralPath $extraPath) -and ($env:PATH -notlike "*$extraPath*")) {
        $env:PATH = "$extraPath;$env:PATH"
    }
}

Write-Step 5 "Validating security settings (.env)..."

# 1. Load .env
$envFile = Join-Path $PSScriptRoot ".env"
if (-not (Test-Path -LiteralPath $envFile)) {
    Write-Fail "File .env not found. Copy .env.example to .env and fill in your settings."
}

$envMap = @{}
foreach ($line in Get-Content -LiteralPath $envFile) {
    $trimmed = $line.Trim()
    if (-not $trimmed -or $trimmed.StartsWith("#")) { continue }
    $idx = $trimmed.IndexOf("=")
    if ($idx -gt 0) {
        $key = $trimmed.Substring(0, $idx).Trim()
        $val = $trimmed.Substring($idx + 1).Trim().Trim('"').Trim("'")
        $envMap[$key] = $val
    }
}

$projectDir  = $envMap["PROJECT_DIR"]
$mcpPort     = if ($envMap["MCP_PORT"]) { $envMap["MCP_PORT"] } else { "8080" }
$externalUrl = $envMap["EXTERNAL_URL"]
$password    = $envMap["PASSWORD"]

# 2. Mandatory security checks
if (-not $projectDir) { Write-Fail "PROJECT_DIR is not set in .env." }
if (-not (Test-Path -LiteralPath $projectDir -PathType Container)) {
    Write-Fail "PROJECT_DIR folder does not exist: $projectDir"
}

$resolvedProject = (Resolve-Path -LiteralPath $projectDir).Path.TrimEnd("\")
$resolvedHome    = (Resolve-Path -LiteralPath $env:USERPROFILE).Path.TrimEnd("\")
$resolvedRepo    = (Resolve-Path -LiteralPath $PSScriptRoot).Path.TrimEnd("\")

if ($resolvedProject -match "^[A-Za-z]:$" -or $resolvedProject.Equals($resolvedHome, [System.StringComparison]::OrdinalIgnoreCase)) {
    Write-Fail "For security, PROJECT_DIR cannot be a drive root or your entire user profile folder ($resolvedProject)."
}

if ($resolvedProject.Equals($resolvedRepo, [System.StringComparison]::OrdinalIgnoreCase) -or
    $resolvedRepo.StartsWith("$resolvedProject\", [System.StringComparison]::OrdinalIgnoreCase)) {
    Write-Fail "For security, PROJECT_DIR cannot be this MCP repository folder or a parent folder containing it ($resolvedProject)."
}

$blockedSystemRoots = @($env:WINDIR, $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:APPDATA, $env:LOCALAPPDATA) | Where-Object { $_ }
foreach ($sysRoot in $blockedSystemRoots) {
    $normSys = $sysRoot.TrimEnd("\")
    if ($resolvedProject.Equals($normSys, [System.StringComparison]::OrdinalIgnoreCase) -or
        $resolvedProject.StartsWith("$normSys\", [System.StringComparison]::OrdinalIgnoreCase)) {
        Write-Fail "For security, PROJECT_DIR cannot point to a protected Windows system/app-data directory ($resolvedProject)."
    }
}

$pathSegments = $resolvedProject.Split("\") | ForEach-Object { $_.ToLowerInvariant() }
foreach ($seg in @(".ssh", ".aws", ".gnupg", ".kube", ".docker")) {
    if ($pathSegments -contains $seg) {
        Write-Fail "For security, PROJECT_DIR cannot point to a credential directory ($resolvedProject)."
    }
}

$placeholderPasswords = @("CHANGE_ME_TO_A_STRONG_PASSWORD", "TROQUE_POR_UMA_SENHA_FORTE_AQUI")
if (-not $password -or ($placeholderPasswords -contains $password) -or $password.Length -lt 16) {
    Write-Fail "Set a strong password (at least 16 characters) in PASSWORD inside .env."
}
if ($password -match '\$') {
    Write-Fail "PASSWORD in .env must not contain the '$' character (Docker Compose interpolates '$' and would silently truncate your password)."
}

if ($externalUrl -and $externalUrl -notlike "*YOUR-PC.YOUR-TAILNET*" -and $externalUrl -notlike "*SEU-PC.SUA-TAILNET*" -and $externalUrl -notmatch "^https://") {
    Write-Fail "EXTERNAL_URL must start with https:// (got: $externalUrl)."
}

if ($mcpPort -notmatch "^\d+$" -or [int]$mcpPort -lt 1024 -or [int]$mcpPort -gt 65535) {
    Write-Fail "Invalid MCP_PORT in .env: $mcpPort"
}

# 3. Start and connect Tailscale if closed or disconnected
if (-not (Get-Command tailscale -ErrorAction SilentlyContinue)) {
    Write-Fail "Tailscale CLI not found. Please install Tailscale first."
}

Write-Step 15 "Checking and starting Tailscale..."
$tsGuiExe = "$env:ProgramFiles\Tailscale\tailscale-ipn.exe"
if ((Test-Path -LiteralPath $tsGuiExe) -and (-not (Get-Process -Name "tailscale-ipn" -ErrorAction SilentlyContinue))) {
    Write-Info "Launching Tailscale app..."
    Start-Process -FilePath $tsGuiExe
    Start-Sleep -Seconds 2
}

function Get-TailscaleStatusSafe {
    try {
        $raw = tailscale status --json 2>$null
        if ($LASTEXITCODE -eq 0 -and $raw) {
            return ($raw | ConvertFrom-Json)
        }
    } catch {}
    return $null
}

$tsStatus = Get-TailscaleStatusSafe
if (-not $tsStatus -or $tsStatus.BackendState -ne "Running") {
    Write-Step 20 "Connecting Tailscale (tailscale up)..."
    $null = tailscale up --timeout=30s 2>&1
    $tsReady = $false
    for ($i = 0; $i -lt 30; $i++) {
        Start-Sleep -Seconds 2
        $tsStatus = Get-TailscaleStatusSafe
        if ($tsStatus -and $tsStatus.BackendState -eq "Running" -and $tsStatus.Self.DNSName) {
            $tsReady = $true
            break
        }
        Write-Step 22 "Waiting for Tailscale to connect ($($i * 2)s)..."
    }
    if (-not $tsReady) {
        Write-Fail "Tailscale did not become ready in time. Make sure you are signed in to Tailscale."
    }
}

$dnsName = ($tsStatus.Self.DNSName).TrimEnd(".")
if (-not $dnsName) {
    Write-Fail "Could not detect your Tailscale MagicDNS hostname. Enable MagicDNS and HTTPS at https://login.tailscale.com/admin/dns"
}

$detectedUrl = "https://$dnsName"
if (-not $externalUrl -or $externalUrl -like "*YOUR-PC.YOUR-TAILNET*" -or $externalUrl -like "*SEU-PC.SUA-TAILNET*") {
    Write-Info "Updating EXTERNAL_URL in .env to detected Tailscale domain: $detectedUrl"
    $rawEnv = Get-Content -LiteralPath $envFile -Raw
    if ($rawEnv -match "(?m)^EXTERNAL_URL=.*$") {
        $rawEnv = [regex]::Replace($rawEnv, "(?m)^EXTERNAL_URL=.*$", "EXTERNAL_URL=$detectedUrl")
    } else {
        $rawEnv += "`r`nEXTERNAL_URL=$detectedUrl`r`n"
    }
    Set-Content -LiteralPath $envFile -Value $rawEnv -NoNewline -Encoding UTF8
    $externalUrl = $detectedUrl
} elseif ($externalUrl.TrimEnd("/") -ne $detectedUrl) {
    Write-Warn "EXTERNAL_URL in .env ($externalUrl) differs from detected Tailscale domain ($detectedUrl)."
}
Write-Ok "Tailscale ready ($detectedUrl)."

# 4. Launch and wait for Docker Desktop engine (patient timeout for mechanical HDDs)
if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    Write-Fail "Docker CLI not found. Please install Docker Desktop first."
}

function Test-DockerReady {
    try {
        $null = docker info --format "{{.ServerVersion}}" 2>$null
        return ($LASTEXITCODE -eq 0)
    } catch {
        return $false
    }
}

Write-Step 30 "Checking Docker Desktop engine..."
if (-not (Test-DockerReady)) {
    $dockerExe = "$env:ProgramFiles\Docker\Docker\Docker Desktop.exe"
    if (-not (Test-Path -LiteralPath $dockerExe)) {
        Write-Fail "Docker Desktop is not running and executable was not found at $dockerExe."
    }
    if (-not (Get-Process -Name "Docker Desktop" -ErrorAction SilentlyContinue)) {
        Write-Step 32 "Launching Docker Desktop (this can take 1-3 min on an HDD)..."
        Start-Process -FilePath $dockerExe
    } else {
        Write-Step 35 "Docker Desktop is starting, waiting for engine..."
    }

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $dockerReady = $false
    while ($sw.Elapsed.TotalSeconds -lt $DockerTimeoutSeconds) {
        Start-Sleep -Seconds 3
        if (Test-DockerReady) {
            $dockerReady = $true
            break
        }
        $elapsed = [int]$sw.Elapsed.TotalSeconds
        $pct = [Math]::Min(72, 35 + [int](($elapsed / [double]$DockerTimeoutSeconds) * 37))
        Write-Step $pct "Waiting for Docker Desktop engine (${elapsed}s)..."
    }
    $sw.Stop()

    if (-not $dockerReady) {
        Write-Fail "Docker Desktop did not become ready after $DockerTimeoutSeconds seconds."
    }
}
Write-Ok "Docker Desktop ready."

# 5. Final confirmation that BOTH Docker and Tailscale are healthy before starting MCP
Write-Step 75 "Confirming Docker and Tailscale are ready..."
$tsFinal = Get-TailscaleStatusSafe
if (-not (Test-DockerReady) -or -not $tsFinal -or $tsFinal.BackendState -ne "Running") {
    Write-Fail "Docker or Tailscale stopped responding before starting MCP. Please try again."
}

# 6. Start isolated Docker container
if ($Rebuild) {
    Write-Step 80 "Rebuilding and starting Docker MCP container..."
    docker compose up -d --build
} else {
    Write-Step 80 "Starting Docker MCP container (127.0.0.1:$mcpPort)..."
    docker compose up -d
}
if ($LASTEXITCODE -ne 0) {
    Write-Fail "Failed to start the MCP Docker container."
}

# 7. Wait for local OAuth 2.1 metadata endpoint
$metaUrl = "http://127.0.0.1:$mcpPort/.well-known/oauth-authorization-server"
Write-Step 86 "Waiting for local MCP server at 127.0.0.1:$mcpPort..."
$ready = $false
for ($i = 0; $i -lt 45; $i++) {
    try {
        $resp = Invoke-WebRequest -Uri $metaUrl -UseBasicParsing -TimeoutSec 2
        if ($resp.StatusCode -eq 200) {
            $ready = $true
            break
        }
    } catch {
        Start-Sleep -Seconds 1
    }
}

if (-not $ready) {
    Write-Fail "MCP proxy did not respond at $metaUrl. Check logs with: docker compose logs"
}
Write-Ok "Local MCP server active and serving OAuth 2.1 metadata."

# 8. Enable Tailscale Funnel pointing strictly to 127.0.0.1:<MCP_PORT>
Write-Step 94 "Enabling Tailscale Funnel HTTPS tunnel..."
tailscale funnel --bg "http://127.0.0.1:$mcpPort"
if ($LASTEXITCODE -ne 0) {
    Write-Warn "Tailscale Funnel may require one-time approval in your Tailscale admin console (open the link shown above)."
    exit 1
}

# Detect active mount mode (ignoring commented lines)
$composeText = Get-Content -LiteralPath (Join-Path $PSScriptRoot "docker-compose.yml") -Raw
$mountMode = if ($composeText -match '(?m)^\s*-\s*"?\$\{PROJECT_DIR[^}]*\}:/workspace:ro"?\s*$') { "READ-ONLY (:ro)" } else { "READ-WRITE (:rw)" }
$mcpEndpoint = "$($externalUrl.TrimEnd('/'))/mcp"

Write-Step 100 "MCP server online and ready! ($mcpEndpoint)"
Write-Host ""
Write-Host "==================================================================" -ForegroundColor Green
Write-Host "  GEMINI LOCAL MCP SERVER ONLINE" -ForegroundColor Green
Write-Host "==================================================================" -ForegroundColor Green
Write-Host "  MCP URL for Gemini App (Settings > Connected Apps):" -ForegroundColor White
Write-Host "    $mcpEndpoint" -ForegroundColor Yellow
Write-Host ""
Write-Host "  Workspace   : $resolvedProject (/workspace -> $mountMode)"
Write-Host "  Local bind  : 127.0.0.1:$mcpPort (isolated from LAN)"
Write-Host "  Audit logs  : docker compose logs -f"
Write-Host "  Stop all    : .\stop.ps1"
Write-Host "==================================================================" -ForegroundColor Green
Write-Host ""

if ($FollowLogs) {
    Write-Info "Streaming live audit logs (Ctrl+C to detach; run .\stop.ps1 to shut down)..."
    docker compose logs -f
}
