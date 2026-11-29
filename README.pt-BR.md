# Gemini Local MCP

[![CI](https://github.com/GuilhermeRocha0404/gemini-local-mcp/actions/workflows/ci.yml/badge.svg)](https://github.com/GuilhermeRocha0404/gemini-local-mcp/actions/workflows/ci.yml)
[![Licença: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

> 🇺🇸 [English](README.md) | 🇧🇷 **Português (Brasil)**

Conecte pastas escolhidas do seu computador ao **Gemini App** (`gemini.google.com` -> **Configurações** -> **Apps Conectados** -> **MCP Personalizado**) com segurança em camadas e uso sob demanda.

Feito sob medida para **Windows 11** (com um painel nativo leve de ~22 KB para a barra de tarefas e limpeza completa de RAM do Docker/Tailscale/WSL ao desligar) e compatível também com **Linux / macOS / WSL**.

<p align="center">
  <img src="docs/control-panel.png" alt="Painel de controle na barra de tarefas do Windows do Gemini Local MCP" width="390" />
</p>

---

## Como funciona (Arquitetura)

```mermaid
flowchart LR
    G["Gemini App<br/>(gemini.google.com)"] -->|"HTTPS + OAuth 2.1<br/>(PKCE + DCR)"| TF["Tailscale Funnel<br/>URL fixa *.ts.net"]
    TF -->|"Apenas 127.0.0.1:8080<br/>(isolado da rede local)"| PROXY["mcp-auth-proxy<br/>(Docker, sem root)"]
    PROXY -->|"stdio"| AUDIT["audit-wrapper.mjs<br/>Filtro de segredos + auditoria"]
    AUDIT -->|"stdio"| FS["@modelcontextprotocol/<br/>server-filesystem"]
    FS -->|"Padrão seguro :ro<br/>(opcional :rw)"| WS["Pasta montada<br/>(/workspace)"]
```

### Camadas de Segurança (7 Proteções)

1. **Sem acesso a PowerShell, CMD ou terminal (padrão):** O Gemini só recebe ferramentas de arquivos (`ler`, `listar`, `buscar`, etc.) — ele **não** consegue rodar comandos no seu sistema. *(Veja o aviso importante logo abaixo.)*
2. **Isolamento em contêiner Docker:** Roda com versões fixas da imagem e do servidor MCP, como usuário comum `mcp` (sem privilégios administrativos), disco raiz somente leitura (`read_only: true`), `/tmp` sem permissão de execução (`noexec,nosuid`), `cap_drop: [ALL]`, `no-new-privileges:true` e limites de processos/memória. O Gemini só enxerga as pastas que você montar explicitamente.
3. **Somente leitura por padrão (`:ro`):** No `docker-compose.yml` inicial, a pasta sobe travada contra escrita, edição e exclusão até você decidir liberar o modo `:rw`.
4. **Filtro de arquivos sensíveis, proteção contra atalhos (symlinks) e logs sem vazamento:** O script `scripts/audit-wrapper.mjs` verifica cada pedido, resolve atalhos reais inclusive para arquivos novos dentro de pastas com atalho (`realpathSync`), oculta o conteúdo dos arquivos nos logs e bloqueia `.env`, `.env.*`, `.envrc` (permitindo modelos seguros como `.env.example`, `.sample`, `.template`, `.dist`), chaves privadas (`.pem`, `.key`, `.p8`, `.ppk`, `id_rsa*`, `id_ed25519*`), `credentials.json`, `token.json`, `secrets.*`, `service-account*.json`, `.ssh`, `.aws`, `.gnupg`, `.kube`, `.docker`, `gemini-local-mcp` e pastas extras definidas em `EXTRA_BLOCKED_DIRS`. *(Veja [`SECURITY.md`](SECURITY.md) para o modelo de ameaças completo.)*
5. **Login OAuth 2.1 + porta fechada para a rede local:** O [`sigbit/mcp-auth-proxy`](https://github.com/sigbit/mcp-auth-proxy) protege `/mcp` com OAuth 2.1 (PKCE + registro dinâmico) e escuta somente em `127.0.0.1:8080` — nunca em `0.0.0.0`.
6. **Endereço HTTPS fixo com Tailscale Funnel:** Sem abrir portas no roteador, sem URL que muda toda hora e com certificado HTTPS automático.
7. **Liga e desliga sob demanda + registro de auditoria:** Com `restart: "no"`, nada liga sozinho com o Windows. Ao rodar `.\stop.ps1`, o túnel público é cortado na hora, o contêiner para (mantendo o login OAuth salvo em volume), o Tailscale e o Docker Desktop fecham e `wsl --shutdown` libera 100% da memória RAM.

---

## Aviso Importante de Segurança: Restrição de PowerShell / CLI / Terminal

> [!IMPORTANT]
> **Recomendamos fortemente manter ativa a restrição que impede o Gemini de acessar o PowerShell, CMD ou terminal.**

Por padrão, este projeto **não dá ao Gemini acesso ao PowerShell, Prompt de Comando, Bash nem a qualquer execução de comandos no sistema**. Ele expõe apenas o servidor oficial de arquivos (`@modelcontextprotocol/server-filesystem`) dentro de um contêiner Docker isolado.

**Por que manter essa trava faz tanta diferença:**
- **Reduz drasticamente o impacto de erros:** Mesmo que o modelo interprete mal um pedido seu, ele não consegue rodar comandos destrutivos, instalar programas, alterar configurações do Windows nem tocar em nada fora da pasta liberada.
- **Protege contra instruções escondidas em arquivos (*prompt injection*):** Se você pedir para o Gemini ler um código baixado da internet, um log ou um documento que contenha instruções maliciosas camufladas, sem acesso ao terminal essas instruções não conseguem executar comandos na sua máquina.
- **Mantém senhas e serviços do sistema protegidos:** Sem terminal, o modelo não consegue ler variáveis de ambiente do Windows, cofres de credenciais, perfis de navegador ou outros programas locais.

**Dá para remover ou alterar essa limitação?**
Sim. Como o projeto é aberto e configurável, usuários avançados que entendam e assumam o risco **podem remover ou trocar essa trava** substituindo ou adicionando outro servidor MCP no [`Dockerfile`](Dockerfile) e no [`docker-compose.yml`](docker-compose.yml) (por exemplo, um servidor MCP com ferramentas de terminal/CLI). Caso decida fazer isso, mantenha o isolamento dentro do Docker, não monte pastas sensíveis do computador, mantenha `restart: "no"` e desligue o servidor (`.\stop.ps1`) sempre que terminar de usar.

---

## Notas sobre o Gemini App

- **Login OAuth 2.1 automático:** Ao adicionar o MCP no Gemini App, deixe **Client ID** e **Client Secret** em branco — o registro é feito automaticamente e o Gemini só pede a senha `PASSWORD` definida no seu `.env`.
- **Arquivos de texto/código vs. imagens:** O Gemini lê e edita arquivos de texto e código perfeitamente via MCP. Já arquivos de imagem retornados por ferramentas MCP podem exibir apenas os dados do arquivo (nome e tamanho), sem mostrar o conteúdo visual da imagem no chat.

---

## Instalação Rápida (Windows 11)

### 1. Pré-requisitos

Instale o **WSL 2**, o **Docker Desktop** e o **Tailscale** em um PowerShell aberto como **Administrador**:

```powershell
wsl --install
winget install --id Docker.DockerDesktop --exact
winget install --id Tailscale.Tailscale --exact
```

Reinicie o PC se o Windows pedir para concluir o WSL 2. Depois, faça login uma única vez no **Docker Desktop** e no **Tailscale**.

> [!TIP]
> Para não pesar no dia a dia quando o MCP estiver desligado, desative a opção **"Start Docker Desktop when you sign in to your computer"** nas configurações do Docker Desktop.

### 2. Ativar MagicDNS, HTTPS e Funnel no Tailscale (uma única vez)

1. Acesse o [Painel DNS do Tailscale](https://login.tailscale.com/admin/dns) e ative:
   - **MagicDNS**
   - **HTTPS Certificates**
2. Confira seu endereço fixo no PowerShell:
   ```powershell
   tailscale status --json | ConvertFrom-Json | Select-Object -ExpandProperty Self | Select-Object DNSName
   ```
   Sua URL fixa terá o formato `https://<seu-pc>.<sua-tailnet>.ts.net`.
3. Na primeira vez que `.\start.ps1` ativar o `tailscale funnel`, o Tailscale pode mostrar um link de aprovação única na sua conta. Abra e aprove.

### 3. Clonar o projeto e criar o `.env`

```powershell
git clone https://github.com/GuilhermeRocha0404/gemini-local-mcp.git
cd gemini-local-mcp
Copy-Item .env.example .env
```

Gere uma senha forte de 32 caracteres (sem o símbolo `$`, porque o Docker Compose interpreta `$` como variável):

```powershell
-join ((48..57 + 65..90 + 97..122) | Get-Random -Count 32 | ForEach-Object {[char]$_})
```

Abra o `.env` e preencha:
- `PROJECT_DIR` — uma pasta dedicada (ex.: `C:\Users\SeuUsuario\Documents\GeminiWorkspace`). Nunca coloque `C:\` nem a pasta inteira do seu usuário.
- `PASSWORD` — a senha forte gerada acima.
- `EXTERNAL_URL` — pode deixar o texto padrão se quiser que o `start.ps1` preencha automaticamente seu endereço `https://...ts.net`.

### 4. Primeira inicialização (build + start)

```powershell
.\start.ps1 -Rebuild
```

O `start.ps1` cuida de tudo automaticamente:
1. Valida as regras de segurança do `.env`.
2. Abre e conecta o Tailscale (`tailscale up`).
3. Abre o Docker Desktop e aguarda com paciência o motor ficar pronto (até 300s por padrão — pensado inclusive para HD mecânico; ajustável via `-DockerTimeoutSeconds`).
4. Constrói e liga o contêiner isolado em `127.0.0.1:8080`.
5. Liga o `tailscale funnel --bg http://127.0.0.1:8080` e mostra sua URL `/mcp`.

Nos próximos usos, basta rodar `.\start.ps1` (sem `-Rebuild`, bem mais rápido).

### 5. Opcional: Compilar o painel visual para a Barra de Tarefas

Nenhum arquivo `.exe` pronto é enviado neste repositório para manter total transparência e evitar alertas falsos de antivírus. Você gera o executável nativo (~22 KB, tema escuro) em 2 segundos usando o compilador que já vem no Windows (`csc.exe`, sem precisar instalar SDK):

```powershell
.\gui\build-exe.ps1
```

Isso cria o `GeminiMCPControl.exe` na raiz do projeto:
- Indicador de status ao vivo (**Online** / **Offline** / **Starting...** / **Stopping...**)
- Barra de progresso real acompanhando o `start.ps1` e o `stop.ps1`
- Botões **Start**, **Stop** e **View Audit Logs**
- Fechar a janela no `X` mantém o servidor no estado em que estiver
- Fixe o `GeminiMCPControl.exe` na barra de tarefas para ligar/desligar com um clique

### 6. Conectar no Gemini App

1. Abra [gemini.google.com](https://gemini.google.com) -> **Configurações** -> **Apps Conectados** -> **Adicionar MCP Personalizado**.
2. Cole o endereço do servidor:
   ```text
   https://<seu-pc>.<sua-tailnet>.ts.net/mcp
   ```
3. Deixe **Client ID** e **Client Secret** em branco (o OAuth 2.1 registra automaticamente).
4. Faça login usando a senha `PASSWORD` do seu arquivo `.env`.

### 7. Desligar com segurança e liberar 100% da RAM

Ao terminar de usar:

```powershell
.\stop.ps1
```

Ou clique em **Stop** no `GeminiMCPControl.exe`. Isso corta o túnel público imediatamente, encerra o contêiner (preservando o login OAuth no volume `mcp_auth_data`), desconecta o Tailscale, fecha o Docker Desktop e roda `wsl --shutdown` para liberar toda a memória RAM.

Se quiser desligar apenas o MCP mantendo Docker e Tailscale abertos, rode `.\stop.ps1 -KeepDockerAndTailscale`.

---

## Uso no Linux / macOS / WSL

O repositório inclui scripts Bash para sistemas Unix (assumindo Docker e Tailscale já ativos):

```bash
chmod +x start.sh stop.sh
cp .env.example .env
# Edite o .env e depois construa e inicie:
./start.sh --rebuild

# Acompanhar logs de auditoria ao vivo:
./start.sh --follow

# Desligar túnel e contêiner:
./stop.sh
```

---

## Personalizando Permissões e Pastas Extras

### Alternar entre Somente Leitura (`:ro`) e Leitura e Escrita (`:rw`)

Por segurança, o [`docker-compose.yml`](docker-compose.yml) vem configurado em modo somente leitura (`:ro`). Para permitir que o Gemini crie e edite arquivos dentro da pasta dedicada:

1. Troque a linha ativa de `:ro` para `:rw`:
   ```yaml
   - "${PROJECT_DIR:?Set PROJECT_DIR in .env}:/workspace:rw"
   ```
2. Reinicie o servidor (`.\stop.ps1` e depois `.\start.ps1`).

### Adicionar Pastas Extras Somente Leitura + Blindagem Dupla

Você pode liberar outras pastas apenas para consulta (`:ro`) sem risco de alteração:

1. Defina `EXTRA_READONLY_DIR` no `.env`.
2. Adicione a montagem e o caminho em `docker-compose.yml`:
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
3. Se quiser bloquear outros nomes de subpastas no filtro de auditoria, adicione no `.env`: `EXTRA_BLOCKED_DIRS=notas-privadas,segredos`.

O `tmpfs` substitui a subpasta sensível por uma pasta vazia em memória dentro do contêiner, enquanto o `audit-wrapper.mjs` bloqueia o acesso na camada do servidor MCP.

---

## Checklist de Verificação de Segurança

Depois de ligar o servidor, você pode conferir cada proteção no PowerShell:

```powershell
# 1. Descoberta OAuth 2.1 pública responde 200 OK
Invoke-WebRequest "https://<seu-pc>.<sua-tailnet>.ts.net/.well-known/oauth-authorization-server" -UseBasicParsing

# 2. Tentativa de acesso sem login em /mcp retorna 401 Unauthorized
try {
    Invoke-WebRequest "https://<seu-pc>.<sua-tailnet>.ts.net/mcp" -Method POST -Body '{}' -ContentType "application/json" -UseBasicParsing
} catch {
    $_.Exception.Response.StatusCode.value__   # Esperado: 401
}

# 3. Porta escuta APENAS em 127.0.0.1 (nunca 0.0.0.0)
netstat -ano | Select-String ":8080"

# 4. Acompanhar logs [MCP-AUDIT] em tempo real
docker compose logs -f
```

---

## Estrutura do Projeto

```text
gemini-local-mcp/
├── Dockerfile                # Imagem segura (mcp-auth-proxy + filesystem MCP + usuário sem root)
├── docker-compose.yml        # Porta local 127.0.0.1, padrão :ro, cap_drop ALL, volume OAuth
├── .env.example              # Modelo de configuração sem segredos
├── .gitignore                # Protege .env, .exe compilado, .ico gerado e logs
├── start.ps1 / stop.ps1      # Scripts inteligentes para Windows 11 com limpeza total de RAM
├── start.sh / stop.sh        # Scripts para Linux / macOS / WSL
├── scripts/
│   └── audit-wrapper.mjs     # Filtro de segredos, resolução de symlinks e auditoria [MCP-AUDIT]
├── gui/
│   ├── GeminiMCPControl.cs   # Código-fonte do painel nativo da barra de tarefas (~22 KB)
│   └── build-exe.ps1         # Compilador local sem dependências e gerador do ícone
├── docs/
│   └── control-panel.png     # Captura de tela do painel de controle
├── README.md                 # Documentação em inglês
├── README.pt-BR.md           # Documentação em português (Brasil)
├── SECURITY.md               # Modelo de ameaças e política de segurança
└── LICENSE                   # Licença MIT
```

---

## Créditos e Licença

- Proxy OAuth 2.1 Streamable HTTP: [sigbit/mcp-auth-proxy](https://github.com/sigbit/mcp-auth-proxy)
- Servidor MCP de arquivos: [@modelcontextprotocol/server-filesystem](https://github.com/modelcontextprotocol/servers)
- Túnel HTTPS fixo: [Tailscale Funnel](https://tailscale.com/kb/1223/funnel)

Distribuído sob a [Licença MIT](LICENSE).
