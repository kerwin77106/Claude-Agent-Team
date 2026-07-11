# AI Agent Team

Multi-Agent 軟體開發協作系統 — 透過 Claude Code Skill 驅動 9 個 AI Agent 角色，自動完成從需求分析到程式碼審查的完整 SDLC 流程。

## 特色

- **9 個 Agent 角色**：Manager / PM / SA / SE / SECURITY / QA / DBA / Backend PG / Frontend PG
- **多技術棧支援**：Java / Python / TypeScript / C# / Go / PowerShell
- **動態組隊**：PM 根據需求自動決定需要哪些 Agent（含是否納入 SECURITY / QA）
- **架構契約鎖定**：SA 定義的介面經 Manager 核准後鎖定，防止下游 Agent 產出不一致
- **平行開發**：Backend PG 依 arch_contracts 自動拆 chunk，一次平行 fan-out（共用目錄，非 git worktree）
- **獨立 QA 驗證**：開發後由 QA Agent 從需求角度設計整合/邊界測試，不信任 PG 自測
- **錯誤學習機制**：跨任務累積常見錯誤，Agent 越用越聰明
- **多層審查**：SE Code Review → 資安審查 → DBA DB Access Review → Manager Final Review

## 流程總覽

```
/team-start "需求描述"          PM 分析需求 + Manager 審查（決定是否納入 SECURITY / QA）
        ↓
/team-design                   SA 設計架構 + Manager 審查 → 鎖定 arch_contracts
        ↓
/team-build                    DBA + SE 並行 → Backend PG（平行 fan-out）+ Frontend PG → QA 獨立驗證
        ↓
/team-review                   SE → 資安 → DBA → Manager 多層審查
```

或一鍵到底：`/team-run`

## 安裝

### 前置需求

- [Claude Code](https://claude.ai/claude-code) CLI（v2.1.32+）
- MySQL 8.0+
- [DBHub MCP](https://github.com/bytebase/dbhub)（Claude Code 連接 MySQL 用）

### 步驟 1：安裝 Plugin

在 Claude Code 中執行：

```
/plugin marketplace add kerwin77106/Claude-Agent-Team
/plugin install team-workflow@claude-agent-team
```

### 步驟 2：設定 MySQL

建立資料庫並匯入 Schema：

```bash
mysql -u root -p < sql/01_create_schema.sql
```

### 步驟 3：設定 DBHub MCP

在 Claude Code 的 MCP 設定中加入：

```json
{
  "mcpServers": {
    "dbhub": {
      "command": "npx",
      "args": ["-y", "@bytebase/dbhub@latest", "--transport", "stdio", "--dsn", "mysql://<DB_USER>:<DB_PASSWORD>@<DB_HOST>:3306/agent_team?sslmode=disable"]
    }
  }
}
```

驗證連線：

```bash
claude mcp list
# 應看到 dbhub
```

### 步驟 4：啟用 Agent Teams（並行功能需要）

在 `~/.claude/settings.json` 中加入：

```json
{
  "env": {
    "CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS": "1"
  }
}
```

### 步驟 5（選用）：設定 Notion MCP

若要使用 `/team-sync` 同步到 Notion：

```json
{
  "mcpServers": {
    "notion": {
      "command": "notion-mcp-server",
      "env": {
        "NOTION_TOKEN": "your-notion-token"
      }
    }
  }
}
```

## 使用方式

### 簡單模式（預設 Java + Spring Boot）

```
/team-start "建立員工打卡系統"
```

PM 會自動產出 Project Profile（預設 Java 17 + Spring Boot 3.2 + MySQL），然後進入設計 → 開發 → 審查流程。

### SPEC 模式（自訂技術棧）

```
/team-start --spec path/to/your-spec.md
```

PM 會從 SPEC 檔案中解析技術棧（Python + FastAPI、TypeScript + Express 等），照 SPEC 來做。

### 一鍵到底

```
/team-run
```

自動依序執行 design → build → review，中間不暫停。

### 其他指令

| 指令 | 說明 |
|------|------|
| `/team-start "需求"` | 需求分析（PM + Manager） |
| `/team-start --spec path` | 從 SPEC 檔案開始 |
| `/team-design` | 系統設計（SA + Manager） |
| `/team-build` | 開發（DBA + SE + PG） |
| `/team-review` | 三層審查 |
| `/team-run` | 一鍵到底 |
| `/team-status` | 查看任務狀態 |
| `/team-sync` | 同步到 Notion |

## 支援的技術棧

| 語言 | 框架 | 資料庫 | 前端 |
|------|------|--------|------|
| Java | Spring Boot | MySQL / PostgreSQL / MSSQL / Oracle | JSP / Vue / React |
| Python | FastAPI | PostgreSQL / MySQL / MongoDB | Vue / React |
| TypeScript | Express / Next.js | PostgreSQL / MySQL / MongoDB | React / Vue / Angular |
| C# | ASP.NET | MSSQL / PostgreSQL | React / Angular |
| Go | — | PostgreSQL / MySQL | Vue / React |
| PowerShell | — | — | — |

## 架構說明

詳見 `spec/` 目錄：

| 文件 | 內容 |
|------|------|
| `spec/01_foundation.md` | MySQL Schema + 基礎設施 |
| `spec/02_agent_design.md` | 7 個 Agent 角色定義 |
| `spec/03_message_protocol.md` | MySQL 通訊協議 |
| `spec/04_orchestrator.md` | 7 個 Skill 的完整流程設計 |
| `spec/05_agent_implementation.md` | Agent Prompt 完整內容 |
| `spec/06_testing.md` | 9 個試跑情境 |
| `spec/07_risk_and_improvements.md` | 風險分析與優化 |

## License

MIT
