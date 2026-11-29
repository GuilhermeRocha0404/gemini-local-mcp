#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
cd "$SCRIPT_DIR"

FOLLOW_LOGS=false
REBUILD=false
for arg in "$@"; do
  case "$arg" in
    --follow|-f) FOLLOW_LOGS=true ;;
    --rebuild)   REBUILD=true ;;
  esac
done

if [[ ! -f ".env" ]]; then
  echo "[ERROR] .env file not found. Copy .env.example to .env and fill in your settings." >&2
  exit 1
fi

# Safely parse .env line-by-line WITHOUT executing it via `source`
PROJECT_DIR=""
MCP_PORT="8080"
EXTERNAL_URL=""
PASSWORD=""

while IFS= read -r raw_line || [[ -n "$raw_line" ]]; do
  line="${raw_line%$'\r'}"
  # Trim leading whitespace
  line="${line#"${line%%[![:space:]]*}"}"
  [[ -z "$line" || "$line" == \#* ]] && continue
  [[ "$line" != *=* ]] && continue

  key="${line%%=*}"
  val="${line#*=}"
  # Trim trailing whitespace on key and surrounding whitespace on val
  key="${key%"${key##*[![:space:]]}"}"
  val="${val#"${val%%[![:space:]]*}"}"
  val="${val%"${val##*[![:space:]]}"}"

  # Strip matching single or double quotes
  if [[ ( "$val" == \"*\" && ${#val} -ge 2 ) || ( "$val" == \'*\' && ${#val} -ge 2 ) ]]; then
    val="${val:1:${#val}-2}"
  fi

  case "$key" in
    PROJECT_DIR)  PROJECT_DIR="$val" ;;
    MCP_PORT)     MCP_PORT="${val:-8080}" ;;
    EXTERNAL_URL) EXTERNAL_URL="$val" ;;
    PASSWORD)     PASSWORD="$val" ;;
  esac
done < ".env"

if [[ -z "$PROJECT_DIR" ]]; then
  echo "[ERROR] PROJECT_DIR is not set in .env." >&2
  exit 1
fi

if [[ ! -d "$PROJECT_DIR" ]]; then
  echo "[ERROR] PROJECT_DIR does not exist or is not a directory: $PROJECT_DIR" >&2
  exit 1
fi

RESOLVED_PROJECT="$(cd "$PROJECT_DIR" && pwd -P)"
RESOLVED_HOME="$(cd "$HOME" && pwd -P)"

if [[ "$RESOLVED_PROJECT" == "/" || "$RESOLVED_PROJECT" == "$RESOLVED_HOME" || "$RESOLVED_PROJECT" =~ ^[A-Za-z]:\\?$ ]]; then
  echo "[ERROR] For security, PROJECT_DIR cannot be the drive root or your entire home directory ($RESOLVED_PROJECT)." >&2
  exit 1
fi

if [[ "$RESOLVED_PROJECT" == "$SCRIPT_DIR" || "$SCRIPT_DIR" == "$RESOLVED_PROJECT"/* ]]; then
  echo "[ERROR] For security, PROJECT_DIR cannot be this MCP repository folder or a parent folder containing it ($RESOLVED_PROJECT)." >&2
  exit 1
fi

case "$RESOLVED_PROJECT" in
  /etc|/etc/*|/usr|/usr/*|/var|/var/*|/bin|/bin/*|/sbin|/sbin/*|/lib|/lib/*|/root|/root/*|/boot|/boot/*|/proc|/proc/*|/sys|/sys/*)
    echo "[ERROR] For security, PROJECT_DIR cannot point to a protected system directory ($RESOLVED_PROJECT)." >&2
    exit 1
    ;;
esac

if [[ "/$RESOLVED_PROJECT/" =~ /(\.ssh|\.aws|\.gnupg|\.kube|\.docker)/ ]]; then
  echo "[ERROR] For security, PROJECT_DIR cannot point to a credential directory ($RESOLVED_PROJECT)." >&2
  exit 1
fi

if [[ -z "$PASSWORD" || "$PASSWORD" == "CHANGE_ME_TO_A_STRONG_PASSWORD" || "$PASSWORD" == "TROQUE_POR_UMA_SENHA_FORTE_AQUI" || "${#PASSWORD}" -lt 16 ]]; then
  echo "[ERROR] Set a strong password (at least 16 characters) in PASSWORD inside .env." >&2
  exit 1
fi

if [[ "$PASSWORD" == *'$'* ]]; then
  echo "[ERROR] PASSWORD in .env must not contain the '\$' character (Docker Compose interpolates '\$' and would silently truncate your password)." >&2
  exit 1
fi

if [[ ! "$MCP_PORT" =~ ^[0-9]+$ ]] || (( MCP_PORT < 1024 || MCP_PORT > 65535 )); then
  echo "[ERROR] Invalid MCP_PORT in .env: $MCP_PORT" >&2
  exit 1
fi

if [[ -n "$EXTERNAL_URL" && "$EXTERNAL_URL" != *"YOUR-PC.YOUR-TAILNET"* && "$EXTERNAL_URL" != *"SEU-PC.SUA-TAILNET"* && "$EXTERNAL_URL" != https://* ]]; then
  echo "[ERROR] EXTERNAL_URL must start with https:// (got: $EXTERNAL_URL)." >&2
  exit 1
fi

command -v docker >/dev/null 2>&1 || { echo "[ERROR] docker not found." >&2; exit 1; }
command -v tailscale >/dev/null 2>&1 || { echo "[ERROR] tailscale not found." >&2; exit 1; }

docker info >/dev/null 2>&1 || { echo "[ERROR] Docker daemon is not running." >&2; exit 1; }

DNS_NAME="$(tailscale status --json | grep -oE '"DNSName"\s*:\s*"[^"]+"' | head -n1 | sed -E 's/.*"([^"]+)".*/\1/' | sed 's/\.$//')"
if [[ -z "$DNS_NAME" || ! "$DNS_NAME" =~ ^[A-Za-z0-9.-]+$ ]]; then
  echo "[ERROR] Could not detect a valid Tailscale MagicDNS hostname. Connect Tailscale and enable MagicDNS/HTTPS." >&2
  exit 1
fi

DETECTED_URL="https://${DNS_NAME}"
if [[ -z "$EXTERNAL_URL" || "$EXTERNAL_URL" == *"YOUR-PC.YOUR-TAILNET"* || "$EXTERNAL_URL" == *"SEU-PC.SUA-TAILNET"* ]]; then
  echo "[INFO] Updating EXTERNAL_URL in .env to ${DETECTED_URL}"
  tmp_env="$(mktemp)"
  awk -v new_url="EXTERNAL_URL=${DETECTED_URL}" '
    BEGIN { updated = 0 }
    /^EXTERNAL_URL=/ { print new_url; updated = 1; next }
    { print }
    END { if (!updated) print new_url }
  ' .env > "$tmp_env" && mv "$tmp_env" .env
  EXTERNAL_URL="$DETECTED_URL"
fi

echo "[INFO] Starting isolated MCP container on 127.0.0.1:${MCP_PORT}..."
if [[ "$REBUILD" == "true" ]]; then
  docker compose up -d --build
else
  docker compose up -d
fi

echo "[INFO] Waiting for local OAuth 2.1 metadata endpoint..."
READY=false
for _ in $(seq 1 45); do
  if command -v curl >/dev/null 2>&1 && curl -fsS "http://127.0.0.1:${MCP_PORT}/.well-known/oauth-authorization-server" >/dev/null 2>&1; then
    READY=true
    break
  fi
  sleep 1
done
if [[ "$READY" != "true" ]] && command -v curl >/dev/null 2>&1; then
  echo "[ERROR] MCP proxy did not respond on 127.0.0.1:${MCP_PORT}. Check: docker compose logs" >&2
  exit 1
fi

echo "[INFO] Enabling Tailscale Funnel -> http://127.0.0.1:${MCP_PORT}..."
tailscale funnel --bg "http://127.0.0.1:${MCP_PORT}"

echo ""
echo "=================================================================="
echo "  GEMINI LOCAL MCP SERVER ONLINE"
echo "  MCP Endpoint : ${EXTERNAL_URL%/}/mcp"
echo "  Local bind   : 127.0.0.1:${MCP_PORT}"
echo "  Audit logs   : docker compose logs -f"
echo "  Stop all     : ./stop.sh"
echo "=================================================================="
echo ""

if [[ "$FOLLOW_LOGS" == "true" ]]; then
  docker compose logs -f
fi
