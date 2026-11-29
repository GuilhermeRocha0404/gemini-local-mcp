#!/usr/bin/env node
/**
 * Audit and security policy wrapper for the stdio filesystem MCP server.
 *
 * - Supports multiple allowed root directories passed as CLI arguments (e.g. /workspace /readonly/projects).
 * - Blocks access (read, write, edit, copy, move) to sensitive files
 *   (.env, .env.*, private keys, certificates, credentials/token files, *.tfvars, etc.)
 *   and sensitive directories (.ssh, .gnupg, .aws, .kube, gemini-local-mcp, plus EXTRA_BLOCKED_DIRS).
 * - Allows safe template files (.env.example, .env.sample, .env.template, .env.dist).
 * - Resolves symlinks (realpathSync) when targets exist to prevent symlink bypasses.
 * - Logs every request, response status, and policy block to stderr with [MCP-AUDIT] prefix
 *   (never sees OAuth 2.1 tokens, which are handled upstream by mcp-auth-proxy).
 */

import { spawn } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { StringDecoder } from "node:string_decoder";

const targetDirs = process.argv.slice(2);
if (targetDirs.length === 0) {
  targetDirs.push("/workspace");
}

const SAFE_ENV_TEMPLATES = new Set([
  ".env.example",
  ".env.sample",
  ".env.template",
  ".env.dist",
]);

const BLOCKED_DIR_SEGMENTS = new Set([
  ".ssh",
  ".gnupg",
  ".aws",
  ".kube",
  "gemini-local-mcp",
]);

if (process.env.EXTRA_BLOCKED_DIRS) {
  for (const entry of process.env.EXTRA_BLOCKED_DIRS.split(",")) {
    const cleaned = entry.trim().toLowerCase();
    if (cleaned) BLOCKED_DIR_SEGMENTS.add(cleaned);
  }
}

const BLOCKED_EXACT_NAMES = new Set([
  ".env",
  ".npmrc",
  ".pypirc",
  ".netrc",
  ".git-credentials",
  ".htpasswd",
  "credentials.json",
  "token.json",
  "secrets.json",
  "secrets.yaml",
  "secrets.yml",
  "id_rsa",
  "id_ed25519",
  "id_ecdsa",
  "id_dsa",
]);

const BLOCKED_EXTENSIONS = [
  ".pem",
  ".key",
  ".p12",
  ".pfx",
  ".jks",
  ".kdbx",
  ".tfvars",
];

const PATH_ARG_KEYS = new Set([
  "path",
  "paths",
  "source",
  "destination",
  "from",
  "to",
  "target",
  "file",
  "files",
  "filepath",
  "uri",
]);

function logAudit(message) {
  const ts = new Date().toISOString();
  process.stderr.write(`[MCP-AUDIT] ${ts} ${message}\n`);
}

function safeSnippet(value, maxLen = 240) {
  const str = typeof value === "string" ? value : JSON.stringify(value);
  if (!str) return "";
  return str.length > maxLen ? `${str.slice(0, maxLen)}...` : str;
}

function checkSinglePathPolicy(rawPath) {
  if (typeof rawPath !== "string" || !rawPath.trim()) return null;

  const normalized = rawPath.trim().replace(/^file:\/\//i, "").replace(/\\/g, "/");
  const candidates = new Set([normalized]);

  // Resolve absolute paths and real symlink targets against each allowed root
  for (const baseDir of targetDirs) {
    try {
      const resolved = path.posix.resolve(baseDir, normalized);
      candidates.add(resolved);
      if (fs.existsSync(resolved)) {
        candidates.add(fs.realpathSync(resolved).replace(/\\/g, "/"));
      }
    } catch {
      // Fall back to lexical checks if the path does not yet exist
    }
  }

  for (const candidate of candidates) {
    const segments = candidate.split("/").filter(Boolean);
    if (segments.length === 0) continue;

    for (const seg of segments) {
      const lowerSeg = seg.toLowerCase();
      if (BLOCKED_DIR_SEGMENTS.has(lowerSeg)) {
        return `sensitive_directory:${lowerSeg}`;
      }
    }

    const base = segments[segments.length - 1].toLowerCase();
    if (SAFE_ENV_TEMPLATES.has(base)) {
      continue;
    }

    if (BLOCKED_EXACT_NAMES.has(base)) {
      return `sensitive_file:${base}`;
    }

    if (base.startsWith(".env.")) {
      return `sensitive_env_file:${base}`;
    }

    if (base.startsWith("service-account") && base.endsWith(".json")) {
      return `sensitive_service_account:${base}`;
    }

    if (base.includes(".secret") || base.includes(".credentials")) {
      return `sensitive_named_file:${base}`;
    }

    if (
      base.startsWith("id_rsa.") ||
      base.startsWith("id_ed25519.") ||
      base.startsWith("id_ecdsa.") ||
      base.startsWith("id_dsa.")
    ) {
      return `sensitive_ssh_key:${base}`;
    }

    for (const ext of BLOCKED_EXTENSIONS) {
      if (base.endsWith(ext)) {
        return `sensitive_extension:${ext}`;
      }
    }
  }

  return null;
}

function collectCandidatePaths(obj, results = []) {
  if (!obj || typeof obj !== "object") return results;

  if (Array.isArray(obj)) {
    for (const item of obj) {
      if (typeof item === "string") {
        results.push(item);
      } else if (item && typeof item === "object") {
        collectCandidatePaths(item, results);
      }
    }
    return results;
  }

  for (const [key, val] of Object.entries(obj)) {
    const lowerKey = key.toLowerCase();
    if (PATH_ARG_KEYS.has(lowerKey)) {
      if (typeof val === "string") {
        results.push(val);
      } else if (Array.isArray(val)) {
        for (const item of val) {
          if (typeof item === "string") results.push(item);
        }
      }
    } else if (val && typeof val === "object") {
      collectCandidatePaths(val, results);
    }
  }

  return results;
}

function evaluateRequestPolicy(msg) {
  if (msg.method === "tools/call") {
    const paths = collectCandidatePaths(msg.params?.arguments ?? {});
    for (const p of paths) {
      const violation = checkSinglePathPolicy(p);
      if (violation) {
        return { violation, target: p, toolName: msg.params?.name ?? "unknown" };
      }
    }
  } else if (msg.method === "resources/read" && typeof msg.params?.uri === "string") {
    const violation = checkSinglePathPolicy(msg.params.uri);
    if (violation) {
      return { violation, target: msg.params.uri, toolName: "resources/read" };
    }
  }
  return null;
}

logAudit(`STARTUP targets=${targetDirs.join(",")} server=@modelcontextprotocol/server-filesystem secret_filter=enabled`);

const child = spawn("mcp-server-filesystem", targetDirs, {
  stdio: ["pipe", "pipe", "inherit"],
});

child.on("error", (err) => {
  logAudit(`FATAL child_spawn_error=${safeSnippet(err.message)}`);
  process.exit(1);
});

child.on("exit", (code, signal) => {
  logAudit(`SHUTDOWN code=${code ?? "null"} signal=${signal ?? "none"}`);
  process.exit(code ?? 0);
});

// Intercept incoming MCP requests (REQ): enforce secret filter and audit before forwarding
{
  const decoder = new StringDecoder("utf8");
  let buffer = "";

  process.stdin.on("data", (chunk) => {
    buffer += decoder.write(chunk);
    let newlineIndex;
    while ((newlineIndex = buffer.indexOf("\n")) !== -1) {
      const rawLine = buffer.slice(0, newlineIndex);
      buffer = buffer.slice(newlineIndex + 1);
      const trimmed = rawLine.trim();
      if (!trimmed) continue;

      let parsed = null;
      try {
        parsed = JSON.parse(trimmed);
      } catch {
        // Forward non-JSON lines untouched
      }

      if (parsed) {
        const blocked = evaluateRequestPolicy(parsed);
        if (blocked) {
          logAudit(
            `BLOCKED id=${parsed.id ?? "-"} tool=${blocked.toolName} reason=${blocked.violation} target=${safeSnippet(blocked.target)}`
          );

          if (parsed.id !== undefined) {
            const response =
              parsed.method === "tools/call"
                ? {
                    jsonrpc: "2.0",
                    id: parsed.id,
                    result: {
                      content: [
                        {
                          type: "text",
                          text: `Access denied by security policy (${blocked.violation}): sensitive files and protected folders are blocked by the MCP server.`,
                        },
                      ],
                      isError: true,
                    },
                  }
                : {
                    jsonrpc: "2.0",
                    id: parsed.id,
                    error: {
                      code: -32600,
                      message: `Access denied by security policy (${blocked.violation}).`,
                    },
                  };
            process.stdout.write(`${JSON.stringify(response)}\n`);
          }
          continue;
        }

        if (parsed.method === "tools/call") {
          const toolName = parsed.params?.name ?? "unknown";
          const args = safeSnippet(parsed.params?.arguments ?? {});
          logAudit(`REQ id=${parsed.id ?? "-"} method=tools/call tool=${toolName} args=${args}`);
        } else if (parsed.method) {
          logAudit(`REQ id=${parsed.id ?? "-"} method=${parsed.method}`);
        }
      }

      child.stdin.write(`${rawLine}\n`);
    }
  });

  process.stdin.on("end", () => {
    child.stdin.end();
  });
}

// Forward and audit MCP server responses (RES)
{
  const decoder = new StringDecoder("utf8");
  let buffer = "";

  child.stdout.on("data", (chunk) => {
    process.stdout.write(chunk);

    buffer += decoder.write(chunk);
    let newlineIndex;
    while ((newlineIndex = buffer.indexOf("\n")) !== -1) {
      const line = buffer.slice(0, newlineIndex).trim();
      buffer = buffer.slice(newlineIndex + 1);
      if (!line) continue;

      try {
        const msg = JSON.parse(line);
        if (msg.error) {
          logAudit(
            `RES id=${msg.id ?? "-"} status=error code=${msg.error.code ?? "?"} message=${safeSnippet(msg.error.message)}`
          );
        } else if (msg.result?.isError) {
          const firstText = Array.isArray(msg.result.content)
            ? msg.result.content.map((c) => c?.text ?? "").join(" ")
            : "";
          logAudit(`RES id=${msg.id ?? "-"} status=tool_error detail=${safeSnippet(firstText)}`);
        } else if (msg.id !== undefined) {
          logAudit(`RES id=${msg.id} status=ok`);
        }
      } catch {
        // Ignore non-JSON lines without interrupting MCP traffic
      }
    }
  });
}

for (const sig of ["SIGINT", "SIGTERM"]) {
  process.on(sig, () => {
    logAudit(`SIGNAL received=${sig}`);
    child.kill(sig);
  });
}
