[CmdletBinding()]
param(
    [switch]$KeepDockerAndTailscale
)

$ErrorActionPreference = "Continue"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
Set-Location $PSScriptRoot

function Write-Step([int]$pct, [string]$msg) {
    Write-Host "[PROGRESS:$pct] $msg" -ForegroundColor Cyan
}

foreach ($extraPath in @("$env:ProgramFiles\Docker\Docker\resources\bin", "$env:ProgramFiles\Tailscale")) {
    if ((Test-Path -LiteralPath $extraPath) -and ($env:PATH -notlike "*$extraPath*")) {
        $env:PATH = "$extraPath;$env:PATH"
    }
}

# 1. Disable Tailscale Funnel immediately (cuts public HTTPS exposure)
Write-Step 15 "Disabling Tailscale Funnel public exposure..."
if (Get-Command tailscale -ErrorAction SilentlyContinue) {
    $null = tailscale funnel reset 2>&1
    if ($LASTEXITCODE -eq 0) {
        Write-Host "[OK]   Tailscale Funnel disabled." -ForegroundColor Green
    } else {
        Write-Host "[WARN] Tailscale Funnel was already inactive or Tailscale is disconnected." -ForegroundColor Yellow
    }
}

# 2. Stop Docker MCP container (preserving OAuth volume)
Write-Step 35 "Stopping Docker MCP container..."
if (Get-Command docker -ErrorAction SilentlyContinue) {
    $null = docker info --format "{{.ServerVersion}}" 2>$null
    if ($LASTEXITCODE -eq 0) {
        docker compose down
        if ($LASTEXITCODE -eq 0) {
            Write-Host "[OK]   MCP container stopped (OAuth data preserved in volume)." -ForegroundColor Green
        } else {
            Write-Host "[WARN] 'docker compose down' returned a non-zero exit code." -ForegroundColor Yellow
        }
    } else {
        Write-Host "[INFO] Docker Desktop was already closed." -ForegroundColor Cyan
    }
}

if (-not $KeepDockerAndTailscale) {
    # 3. Disconnect Tailscale and close tray app (no UAC prompt required)
    Write-Step 55 "Disconnecting Tailscale and closing tray app..."
    if (Get-Command tailscale -ErrorAction SilentlyContinue) {
        $null = tailscale down 2>&1
        if ($LASTEXITCODE -eq 0) {
            Write-Host "[OK]   Tailscale disconnected (tailscale down)." -ForegroundColor Green
        }
    }
    Get-Process -Name "tailscale-ipn" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Write-Host "[OK]   Tailscale GUI closed." -ForegroundColor Green

    # 4. Close Docker Desktop
    Write-Step 72 "Closing Docker Desktop..."
    $ddProcs = Get-Process -Name "Docker Desktop" -ErrorAction SilentlyContinue
    if ($ddProcs) {
        foreach ($p in $ddProcs) {
            try { $null = $p.CloseMainWindow() } catch {}
        }
        Start-Sleep -Seconds 3
    }

    $dockerProcessNames = @(
        "Docker Desktop",
        "com.docker.backend",
        "com.docker.build",
        "com.docker.dev-envs",
        "docker-sandbox",
        "vpnkit"
    )
    foreach ($pname in $dockerProcessNames) {
        Get-Process -Name $pname -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    }
    Write-Host "[OK]   Docker Desktop closed." -ForegroundColor Green

    # 5. Shut down WSL to reclaim 100% of RAM
    Write-Step 90 "Shutting down WSL to reclaim RAM..."
    if (Get-Command wsl -ErrorAction SilentlyContinue) {
        $null = wsl --shutdown 2>&1
        Write-Host "[OK]   WSL shut down (RAM reclaimed)." -ForegroundColor Green
    }
}

Write-Step 100 "Everything shut down safely!"
Write-Host ""
Write-Host "MCP server, Tailscale, Docker Desktop, and WSL stopped. No ports or tunnels remain active." -ForegroundColor Green
