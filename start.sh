#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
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

set -a
# shellcheck disable=SC1091
source ".env"
set +a

MCP_PORT="${MCP_PORT:-8080}"

if [[ -z "${PROJECT_DIR:-}" ]]; then
  echo "[ERROR] PROJECT_DIR is not set in .env." >&2
  exit 1
fi

if [[ "$PROJECT_DIR" == "/" || "$PROJECT_DIR" == "$HOME" || "$PROJECT_DIR" =~ ^[A-Za-z]:\\?$ ]]; then
  echo "[ERROR] For security, PROJECT_DIR cannot be the drive root or your entire home directory." >&2
  exit 1
fi

if [[ -z "${PASSWORD:-}" || "$PASSWORD" == "CHANGE_ME_TO_A_STRONG_PASSWORD" || "$PASSWORD" == "TROQUE_POR_UMA_SENHA_FORTE_AQUI" || "${#PASSWORD}" -lt 16 ]]; then
  echo "[ERROR] Set a strong password (at least 16 characters) in PASSWORD inside .env." >&2
  exit 1
fi

command -v docker >/dev/null 2>&1 || { echo "[ERROR] docker not found." >&2; exit 1; }
command -v tailscale >/dev/null 2>&1 || { echo "[ERROR] tailscale not found." >&2; exit 1; }

docker info >/dev/null 2>&1 || { echo "[ERROR] Docker daemon is not running." >&2; exit 1; }

DNS_NAME="$(tailscale status --json | grep -oE '"DNSName"\s*:\s*"[^"]+"' | head -n1 | sed -E 's/.*"([^"]+)".*/\1/' | sed 's/\.$//')"
if [[ -z "$DNS_NAME" ]]; then
  echo "[ERROR] Could not detect Tailscale MagicDNS hostname. Connect Tailscale and enable MagicDNS/HTTPS." >&2
  exit 1
fi

DETECTED_URL="https://${DNS_NAME}"
if [[ -z "${EXTERNAL_URL:-}" || "$EXTERNAL_URL" == *"YOUR-PC.YOUR-TAILNET"* || "$EXTERNAL_URL" == *"SEU-PC.SUA-TAILNET"* ]]; then
  echo "[INFO] Updating EXTERNAL_URL in .env to ${DETECTED_URL}"
  sed -i.bak "s|^EXTERNAL_URL=.*|EXTERNAL_URL=${DETECTED_URL}|" .env && rm -f .env.bak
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
