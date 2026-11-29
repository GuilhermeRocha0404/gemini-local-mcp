# Security Policy

## Supported Versions

Security fixes are applied to the latest release on the `main` branch.

| Version | Supported |
| ------- | --------- |
| `v1.1.x` | Yes |
| `< v1.1.0` | Upgrade to latest |

---

## Threat Model & Security Guarantees

`gemini-local-mcp` is designed for **defense-in-depth** when exposing selected local folders to Gemini App over the internet via Tailscale Funnel:

1. **No Shell / PowerShell / CLI Execution (Default):**
   - Only `@modelcontextprotocol/server-filesystem` is exposed. Gemini cannot run PowerShell, CMD, Bash, or arbitrary OS commands.
   - Keeping this restriction enabled is strongly recommended to limit the blast radius of mistakes and prompt injection hidden inside untrusted files.
2. **Hardened Container Isolation:**
   - Pinned base image (`ghcr.io/sigbit/mcp-auth-proxy:v2.11.0`) and pinned MCP server (`@modelcontextprotocol/server-filesystem@2.4.1`).
   - Runs as non-root user `mcp` with `read_only: true`, `tmpfs` `/tmp` mounted `noexec,nosuid`, `cap_drop: [ALL]`, `no-new-privileges:true`, `pids_limit: 128`, and `mem_limit: 512m`.
   - `restart: "no"` guarantees nothing starts automatically on boot.
3. **Read-Only Default (`:ro`) & Startup Path Guardrails:**
   - `docker-compose.yml` mounts `/workspace` read-only by default (`:ro`).
   - `start.ps1` and `start.sh` parse `.env` safely without executing it, enforce `https://` for `EXTERNAL_URL`, reject `$` in `PASSWORD` (preventing silent Docker Compose interpolation truncation), and block mounting drive roots, user home directories, system directories, credential folders, or the MCP repository itself.
4. **Secret-File Policy & Audit Wrapper (`scripts/audit-wrapper.mjs`):**
   - Blocks reads, writes, edits, copies, moves, and searches targeting `.env`, `.env.*`, `.envrc`, private keys (`.pem`, `.key`, `.p8`, `.ppk`, `id_rsa*`, `id_ed25519*`), certificates/keystores (`.p12`, `.pfx`, `.jks`, `.kdbx`), `.ovpn`, `.tfvars`, `credentials.json`, `token.json`, `secrets.*`, `service-account*.json`, `.ssh`, `.gnupg`, `.aws`, `.kube`, `.docker`, `gemini-local-mcp`, and user-defined `EXTRA_BLOCKED_DIRS`.
   - Resolves symlinks for both existing files and nearest existing parent directories to prevent creating new files inside symlinked sensitive folders.
   - Redacts file contents (`content`, `edits`, `oldText`, `newText`) from `[MCP-AUDIT]` logs and never sees OAuth 2.1 tokens.
5. **Network & Authentication Controls:**
   - Local port binds strictly to `127.0.0.1:8080` (never exposed to the LAN).
   - OAuth 2.1 with PKCE + Dynamic Client Registration via `mcp-auth-proxy`, fronted by automatic TLS from Tailscale Funnel.
   - No precompiled `.exe` binaries are distributed in this repository; Windows users inspect and compile `gui/GeminiMCPControl.cs` locally with `.\gui\build-exe.ps1`.

---

## Known Boundaries & Intentional Tradeoffs

- **Directory listings (`list_directory` / `directory_tree`):** While `audit-wrapper.mjs` blocks reading, editing, copying, moving, or searching sensitive files, listing an allowed parent directory can still display filenames (such as `.env`). File contents remain inaccessible. Use `tmpfs` masking in `docker-compose.yml` if you want a sensitive subfolder completely invisible inside a read-only parent mount.
- **Single-password OAuth proxy:** `mcp-auth-proxy` authenticates initial OAuth 2.1 logins using a single strong `PASSWORD` from `.env`. Use a randomly generated 32+ character password (without `$`) and run `.\stop.ps1` / `./stop.sh` whenever your session ends so the public Funnel URL is offline when not in use.
- **On-demand responsibility:** Security is strongest when the server is only started during active sessions and stopped immediately afterward.

---

## Reporting a Vulnerability

If you discover a security issue in `gemini-local-mcp`:

1. **Do not open a public issue** containing exploit details or sensitive information.
2. Report it privately using GitHub's **Security Advisories** feature (**Security -> Advisories -> Report a vulnerability**) on this repository.
3. Include a clear description of the issue, affected file(s), and reproduction steps. Reports will be reviewed promptly and credited (if desired) once resolved.
