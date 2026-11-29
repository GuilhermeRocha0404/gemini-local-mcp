# Gemini Local MCP

[![CI](https://github.com/GuilhermeRocha0404/gemini-local-mcp/actions/workflows/ci.yml/badge.svg)](https://github.com/GuilhermeRocha0404/gemini-local-mcp/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

> 🇺🇸 **English** | 🇧🇷 [Português (Brasil)](README.pt-BR.md)

Connect selected local folders on your PC to **Gemini App** (`gemini.google.com` -> **Settings** -> **Connected Apps** -> **Custom MCP**) safely, on demand, and with defense-in-depth isolation.

Built for **Windows 11** (with a ~22 KB native taskbar control panel and automatic Docker/Tailscale/WSL RAM cleanup) and compatible with **Linux / macOS / WSL**.

<p align="center">
  <img src="docs/control-panel.png" alt="Gemini Local MCP Windows taskbar control panel" width="390" />
</p>

---

## Architecture

```mermaid
flowchart LR
    G["Gemini App<br/>(gemini.google.com)"] -->|"HTTPS + OAuth 2.1<br/>(PKCE + DCR)"| TF["Tailscale Funnel<br/>Fixed *.ts.net URL"]
    TF -->|"127.0.0.1:8080 only<br/>(isolated from LAN)"| PROXY["mcp-auth-proxy<br/>(Docker, non-root)"]
    PROXY -->|"stdio"| AUDIT["audit-wrapper.mjs<br/>Secret filter + audit log"]
    AUDIT -->|"stdio"| FS["@modelcontextprotocol/<br/>server-filesystem"]
    FS -->|"Safe default :ro<br/>(optional :rw)"| WS["Mounted Workspace<br/>(/workspace)"]
```

### Security Model (7 Layers)

1. **No Shell / PowerShell / CLI Access (Default):** Gemini only gets filesystem tools (`read`, `list`, `search`, etc.) — it **cannot** run PowerShell, CMD, Bash, or OS commands. *(See the dedicated warning below.)*
2. **Container Isolation (Least Privilege):** Runs inside Docker with pinned image and MCP package versions as non-root user `mcp`, `read_only: true` root filesystem, `noexec,nosuid` `/tmp`, `cap_drop: [ALL]`, `no-new-privileges:true`, and strict PID/memory limits. Only the folders you explicitly mount exist inside the container.
3. **Read-Only by Default (`:ro`):** The default `docker-compose.yml` mounts your folder in read-only mode so the kernel blocks writes, edits, and deletes until you explicitly opt in to `:rw`.
4. **Secret-File Filter, Symlink Ancestor Protection & Redacted Audit Logs:** `scripts/audit-wrapper.mjs` intercepts every request, resolves symlinks for both existing files and nearest existing parent directories (`realpathSync`), redacts file contents from logs, and blocks `.env`, `.env.*`, `.envrc` (while allowing `.env.example` / `.sample` / `.template` / `.dist`), private keys (`.pem`, `.key`, `.p8`, `.ppk`, `id_rsa*`, `id_ed25519*`), `credentials.json`, `token.json`, `secrets.*`, `service-account*.json`, `.ssh`, `.aws`, `.gnupg`, `.kube`, `.docker`, `gemini-local-mcp`, and any folder names you add to `EXTRA_BLOCKED_DIRS`. *(See [`SECURITY.md`](SECURITY.md) for the full threat model.)*
5. **OAuth 2.1 Authentication + Strict Localhost Bind:** [`sigbit/mcp-auth-proxy`](https://github.com/sigbit/mcp-auth-proxy) protects `/mcp` with OAuth 2.1 (PKCE + Dynamic Client Registration) and binds strictly to `127.0.0.1:8080` — never `0.0.0.0`.
6. **Fixed HTTPS via Tailscale Funnel:** No port forwarding on your router, no changing random URLs, and automatic TLS certificates via Tailscale.
7. **On-Demand Lifecycle & Live Audit Logs:** `restart: "no"` guarantees nothing starts automatically on boot. Running `.\stop.ps1` cuts the public tunnel immediately, stops the container (preserving your OAuth registration in a Docker volume), closes Tailscale and Docker Desktop, and runs `wsl --shutdown` to reclaim 100% of RAM.

---

## Important Security Notice: PowerShell / CLI / Terminal Restriction

> [!IMPORTANT]
> **We strongly recommend keeping the PowerShell / CLI / shell restriction enabled.**

By design, this setup **does not give Gemini access to PowerShell, Command Prompt, Bash, or any terminal/shell execution**. It only exposes the official `@modelcontextprotocol/server-filesystem` server inside a locked-down Docker container.

**Why keeping this restriction matters:**
- **Limits the blast radius of mistakes:** Even if the model misunderstands a prompt, it cannot run destructive commands, install software, change system settings, or touch anything outside your mounted folder.
- **Protects against prompt injection:** If you ask Gemini to analyze untrusted code, logs, or downloaded files that contain hidden malicious instructions, having no shell access stops those instructions from executing commands on your machine.
- **Keeps host credentials out of reach:** Without shell access, the model cannot inspect environment variables, Windows Credential Manager, browser profiles, or other local services.

**Can you remove or customize this restriction?**
Yes. This repository is open and configurable — if you are an advanced user who understands and accepts the risk, you can remove or change this limitation by replacing or adding another MCP server inside [`Dockerfile`](Dockerfile) and [`docker-compose.yml`](docker-compose.yml) (for example, adding a CLI/shell MCP server or another specialized MCP tool). If you choose to do so, keep the server isolated inside Docker, keep `restart: "no"`, avoid mounting sensitive host folders, and shut down the tunnel (`.\stop.ps1`) whenever you are not actively using it.

---

## Known Gemini App Notes

- **OAuth 2.1 Dynamic Client Registration works automatically:** When adding the Custom MCP in Gemini App, leave **Client ID** and **Client Secret** blank — Gemini registers itself automatically and prompts for your `.env` `PASSWORD`.
- **Text & code vs. images:** Gemini App reads and edits text/code files smoothly via MCP. However, binary images returned by MCP file tools (such as `read_media_file`) may currently only expose file metadata to Gemini rather than rendering visual image content in chat.

---

## Quick Start (Windows 11)

### 1. Prerequisites

Install **WSL 2**, **Docker Desktop**, and **Tailscale** (from an elevated PowerShell window):

```powershell
wsl --install
winget install --id Docker.DockerDesktop --exact
winget install --id Tailscale.Tailscale --exact
```

Reboot if Windows asks you to complete the WSL 2 setup, then sign in once to **Docker Desktop** and **Tailscale**.

> [!TIP]
> To keep your PC fast when not using MCP, disable **"Start Docker Desktop when you sign in to your computer"** in Docker Desktop settings and **"Run Unattended"** / auto-start in Tailscale if you prefer pure on-demand usage.

### 2. Enable Tailscale MagicDNS, HTTPS & Funnel (One-Time Setup)

1. Open the [Tailscale DNS Admin Console](https://login.tailscale.com/admin/dns) and enable:
   - **MagicDNS**
   - **HTTPS Certificates**
2. Check your fixed hostname in PowerShell:
   ```powershell
   tailscale status --json | ConvertFrom-Json | Select-Object -ExpandProperty Self | Select-Object DNSName
   ```
   Your fixed URL will look like `https://<your-pc>.<your-tailnet>.ts.net`.
3. The first time `.\start.ps1` runs `tailscale funnel`, Tailscale may display an approval link to enable Funnel on your tailnet. Open it once and approve.

### 3. Clone & Configure `.env`

```powershell
git clone https://github.com/GuilhermeRocha0404/gemini-local-mcp.git
cd gemini-local-mcp
Copy-Item .env.example .env
```

Generate a strong 32-character password (without `$`, because Docker Compose interpolates `$`):

```powershell
-join ((48..57 + 65..90 + 97..122) | Get-Random -Count 32 | ForEach-Object {[char]$_})
```

Edit `.env` and set:
- `PROJECT_DIR` — a dedicated folder (e.g. `C:\Users\YourName\Documents\GeminiWorkspace`). Never use `C:\` or your entire user profile folder.
- `PASSWORD` — the strong password you generated above.
- `EXTERNAL_URL` — leave the placeholder as-is if you want `start.ps1` to auto-detect your Tailscale `https://...ts.net` URL automatically.

### 4. First Build & Launch

```powershell
.\start.ps1 -Rebuild
```

`start.ps1` automatically:
1. Validates `.env` safety rules.
2. Starts Tailscale and connects (`tailscale up`).
3. Launches Docker Desktop and waits patiently until the engine is ready (up to 300s by default — friendly to mechanical HDDs; customize via `-DockerTimeoutSeconds`).
4. Builds and starts the hardened container on `127.0.0.1:8080`.
5. Activates `tailscale funnel --bg http://127.0.0.1:8080` and prints your `/mcp` URL.

On subsequent runs, just run `.\start.ps1` (no rebuild needed, much faster!).

### 5. Optional: Build the Native Windows Taskbar Control App

No `.exe` binaries are committed to this repository for transparency and security. You can compile the ~22 KB dark-mode WinForms control panel locally in 2 seconds using Windows' built-in `.NET Framework 4` compiler (`csc.exe`, zero extra SDK required):

```powershell
.\gui\build-exe.ps1
```

This creates `GeminiMCPControl.exe` in the project root:
- Live status indicator (**Online** / **Offline** / **Starting...** / **Stopping...**)
- Real-time progress bar synced with `start.ps1` and `stop.ps1`
- **Start**, **Stop**, and **View Audit Logs** buttons
- Closing the window with `X` leaves the server in its current state
- Pin `GeminiMCPControl.exe` to your Windows taskbar for one-click control

### 6. Connect to Gemini App

1. Open [gemini.google.com](https://gemini.google.com) -> **Settings** -> **Connected Apps** -> **Add Custom MCP** (or **MCP Servers**).
2. Paste your endpoint URL:
   ```text
   https://<your-pc>.<your-tailnet>.ts.net/mcp
   ```
3. Leave **Client ID** and **Client Secret** blank (OAuth 2.1 Dynamic Client Registration handles them automatically).
4. Complete the sign-in flow using the `PASSWORD` from your `.env`.

### 7. Shut Down Safely & Reclaim RAM

When you finish your session:

```powershell
.\stop.ps1
```

Or click **Stop** in `GeminiMCPControl.exe`. This immediately resets Tailscale Funnel, stops the Docker container (keeping your OAuth registration intact in `mcp_auth_data`), disconnects Tailscale, closes Docker Desktop, and runs `wsl --shutdown` to free 100% of WSL RAM.

Use `.\stop.ps1 -KeepDockerAndTailscale` if you only want to stop the MCP server and Funnel while keeping Docker Desktop and Tailscale open.

---

## Linux / macOS / WSL Usage

Bash scripts are included for Unix-like environments (assuming Docker and Tailscale are already running):

```bash
chmod +x start.sh stop.sh
cp .env.example .env
# Edit .env, then build and start:
./start.sh --rebuild

# Follow live audit logs:
./start.sh --follow

# Stop Funnel and Docker container:
./stop.sh
```

---

## Customizing Permissions & Extra Folders

### Switch Between Read-Only (`:ro`) and Read-Write (`:rw`)

In [`docker-compose.yml`](docker-compose.yml), `/workspace` defaults to `:ro` (read-only). To allow Gemini to create and edit files inside your dedicated workspace:

1. Switch the active volume line from `:ro` to `:rw`:
   ```yaml
   - "${PROJECT_DIR:?Set PROJECT_DIR in .env}:/workspace:rw"
   ```
2. Restart the server (`.\stop.ps1` then `.\start.ps1`).

### Add Extra Read-Only Folders + Double Shielding

You can mount additional folders as read-only (`:ro`) so Gemini can consult existing codebases without modifying them:

1. Define `EXTRA_READONLY_DIR` in `.env`.
2. Add the mount and container argument in `docker-compose.yml`:
   ```yaml
   command:
     - "--"
     - "node"
     - "/app/audit-wrapper.mjs"
     - "/workspace"
     - "/readonly/projects"
   volumes:
     - "${PROJECT_DIR:?Set PROJECT_DIR in .env}:/workspace:rw"
     - "${EXTRA_READONLY_DIR}:/readonly/projects:ro"
     - mcp_auth_data:/data
   tmpfs:
     - "/readonly/projects/gemini-local-mcp:ro,size=1m"
   ```
3. Optionally list extra folder names to block in `.env` via `EXTRA_BLOCKED_DIRS=private-notes,client-secrets`.

Using `tmpfs` masks sensitive subfolders with an empty read-only RAM directory inside the container, while `audit-wrapper.mjs` blocks them at the MCP policy layer too.

---

## Security Verification Checklist

After starting the server, you can verify each layer from PowerShell:

```powershell
# 1. Public HTTPS OAuth 2.1 discovery returns 200 OK
Invoke-WebRequest "https://<your-pc>.<your-tailnet>.ts.net/.well-known/oauth-authorization-server" -UseBasicParsing

# 2. Unauthenticated POST /mcp returns 401 Unauthorized
try {
    Invoke-WebRequest "https://<your-pc>.<your-tailnet>.ts.net/mcp" -Method POST -Body '{}' -ContentType "application/json" -UseBasicParsing
} catch {
    $_.Exception.Response.StatusCode.value__   # Expect: 401
}

# 3. Port is bound ONLY to 127.0.0.1 (never 0.0.0.0)
netstat -ano | Select-String ":8080"

# 4. Watch live [MCP-AUDIT] logs
docker compose logs -f
```

---

## Project Structure

```text
gemini-local-mcp/
├── Dockerfile                # Hardened image (mcp-auth-proxy + filesystem MCP + non-root user)
├── docker-compose.yml        # Localhost bind, read-only default, cap_drop ALL, OAuth volume
├── .env.example              # Safe configuration template
├── .gitignore                # Protects .env, compiled .exe, generated .ico, and logs
├── start.ps1 / stop.ps1      # Smart Windows 11 on-demand launcher & full RAM cleanup
├── start.sh / stop.sh        # Linux / macOS / WSL scripts
├── scripts/
│   └── audit-wrapper.mjs     # Secret-file filter, symlink resolver & [MCP-AUDIT] logger
├── gui/
│   ├── GeminiMCPControl.cs   # Native Windows taskbar control app source (~22 KB compiled)
│   └── build-exe.ps1         # Zero-dependency local compiler & icon generator
├── docs/
│   └── control-panel.png     # Control panel preview screenshot
├── README.md                 # English documentation
├── README.pt-BR.md           # Brazilian Portuguese documentation
├── SECURITY.md               # Threat model & vulnerability disclosure policy
└── LICENSE                   # MIT License
```

---

## Credits & License

- OAuth 2.1 Streamable HTTP proxy powered by [sigbit/mcp-auth-proxy](https://github.com/sigbit/mcp-auth-proxy)
- Filesystem MCP server powered by [@modelcontextprotocol/server-filesystem](https://github.com/modelcontextprotocol/servers)
- HTTPS tunnel powered by [Tailscale Funnel](https://tailscale.com/kb/1223/funnel)

Licensed under the [MIT License](LICENSE).
