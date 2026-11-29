#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

echo "[INFO] Disabling Tailscale Funnel public exposure..."
if command -v tailscale >/dev/null 2>&1; then
  tailscale funnel reset || echo "[WARN] Could not reset Tailscale Funnel (it may already be disabled)."
fi

echo "[INFO] Stopping Docker MCP container..."
if command -v docker >/dev/null 2>&1; then
  docker compose down
fi

echo "[OK] Everything stopped."
