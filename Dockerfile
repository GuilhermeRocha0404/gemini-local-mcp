FROM ghcr.io/sigbit/mcp-auth-proxy:latest

# Pre-install the official filesystem MCP server at build time (no runtime downloads)
RUN npm install -g @modelcontextprotocol/server-filesystem \
    && npm cache clean --force

# Create a non-root user and prepare OAuth state and workspace mount directories
RUN groupadd -r mcp && useradd -r -g mcp -m mcp \
    && mkdir -p /app /data /workspace \
    && chown -R mcp:mcp /app /data

COPY --chown=mcp:mcp scripts/audit-wrapper.mjs /app/audit-wrapper.mjs
RUN chmod 555 /app/audit-wrapper.mjs

USER mcp
WORKDIR /app

EXPOSE 8080

ENTRYPOINT ["/usr/local/bin/mcp-auth-proxy"]
