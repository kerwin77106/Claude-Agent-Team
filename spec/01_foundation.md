# Step 1：基礎建設（Skill 結構 + MySQL + Notion）

## 目標

定義 team-workflow 的三層基礎設施：
1. **Skill 檔案**：`~/.claude/commands/` 下的 Markdown，使用者的操作入口
2. **MySQL**：Agent 間的共用資料層，所有規格與審查記錄
3. **Notion**：人類閱讀介面，任務完成後同步

---

## Layer 1：Skill 檔案結構

### 存放位置

```
~/.claude/commands/
├── team-start.md      # /team-start "需求" 或 /team-start --spec path/to/SPEC.md
├── team-design.md     # /team-design
├── team-build.md      # /team-build
├── team-review.md     # /team-review
├── team-run.md        # /team-run（執行生成的程式碼）
├── team-status.md     # /team-status（查看任務狀態）
└── team-sync.md       # /team-sync（手動同步到 Notion）
```

### Skill 檔案格式

```markdown
---
name: team-start
description: 當使用者提到「team-start」、「新任務」、「開始需求分析」時觸發。
             接收需求描述或 SPEC 檔案路徑，建立 MySQL 任務記錄，啟動 PM + Manager subagent。
---

# team-start

## 使用方式
/team-start "需求描述"
/team-start --spec path/to/SPEC.md

## 前置條件
- MySQL 已連線（DBHub MCP 可用）
- Notion MCP 可用（任務完成後同步用）

## 流程
...
```

### Agent Teams 環境變數（team-build 的 DBA+SE 並行需要）

```bash
# ~/.zshrc 或 ~/.bashrc
export CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1
```

或加入 Claude Code `settings.json`：
```json
{ "env": { "CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS": "1" } }
```

---

## Layer 2：MySQL 資料庫設定

### 建立資料庫

```sql
CREATE DATABASE IF NOT EXISTS agent_team
    CHARACTER SET utf8mb4
    COLLATE utf8mb4_unicode_ci;

USE agent_team;
```

### 建立所有 Table（依序執行）

完整 SQL 見 `sql/01_create_schema.sql`（V2 多技術棧版本）。

```sql
-- 1. 任務主表（V2：改用 project_profile JSON，移除舊版固定技術棧欄位）
CREATE TABLE IF NOT EXISTS tasks (
    id                  BIGINT AUTO_INCREMENT PRIMARY KEY,
    slug                VARCHAR(100)  NOT NULL UNIQUE     COMMENT '任務識別碼，kebab-case',
    name                VARCHAR(255)  NOT NULL            COMMENT '任務名稱（使用者輸入）',
    status              VARCHAR(30)   NOT NULL DEFAULT 'REQUIREMENTS'
                                                         COMMENT 'REQUIREMENTS | SA_DESIGNING | DEVELOPING | REVIEWING | DONE | ABORTED',
    project_profile     JSON          NOT NULL            COMMENT 'Project Profile（技術棧、架構風格、所需 Agent），由 PM 產出',
    spec_source         VARCHAR(500)  DEFAULT NULL        COMMENT 'SPEC 檔案來源路徑（若使用 --spec 模式）',
    notion_page_id      VARCHAR(100)  DEFAULT NULL        COMMENT '同步後的 Notion 頁面 ID',
    notion_sync_status  VARCHAR(20)   NOT NULL DEFAULT 'PENDING'
                                                         COMMENT 'PENDING | SUCCESS | FAILED',
    created_at          DATETIME      NOT NULL DEFAULT NOW(),
    updated_at          DATETIME      NOT NULL DEFAULT NOW() ON UPDATE NOW()
) COMMENT = '任務主表，每個開發任務一筆記錄';

-- 2. 規格文件
CREATE TABLE IF NOT EXISTS spec_artifacts (
    id            BIGINT AUTO_INCREMENT PRIMARY KEY,
    task_id       BIGINT        NOT NULL,
    artifact_type VARCHAR(30)   NOT NULL   COMMENT 'FRD | SPEC | ARCH | DB_DESIGN | DDL | CODE_SKELETON | BACKEND_LOGIC | FRONTEND_CODE',
    content       LONGTEXT      NOT NULL,
    version       INT           NOT NULL DEFAULT 1,
    status        VARCHAR(20)   NOT NULL DEFAULT 'DRAFT'   COMMENT 'DRAFT | APPROVED | SUPERSEDED',
    created_by    VARCHAR(20)   NOT NULL   COMMENT 'PM | SA | DBA | SE | BACKEND_PG | FRONTEND_PG',
    chunk_id      INT           DEFAULT NULL  COMMENT 'Backend PG 分批產出用（Per-Service/Module Chunking）',
    created_at    DATETIME      NOT NULL DEFAULT NOW(),
    FOREIGN KEY (task_id) REFERENCES tasks(id) ON DELETE CASCADE,
    INDEX idx_task_type_version (task_id, artifact_type, version),
    INDEX idx_task_type_status  (task_id, artifact_type, status)
);

-- 3. 架構契約（防止合不起來的核心）
--    V2：新增 owner_agent 欄位，補充通用 contract_type
CREATE TABLE IF NOT EXISTS arch_contracts (
    id              BIGINT AUTO_INCREMENT PRIMARY KEY,
    task_id         BIGINT        NOT NULL,
    contract_type   VARCHAR(30)   NOT NULL
                                  COMMENT 'ENTITY_CLASS | REPOSITORY_CLASS | SERVICE_INTERFACE | METHOD_SIGNATURE | FUNCTION_SIGNATURE | MODULE_INTERFACE | DTO_CLASS | API_ENDPOINT | DATA_MODEL',
    identifier      VARCHAR(200)  NOT NULL   COMMENT '類別名/模組名/函式名/方法簽名',
    definition      TEXT          DEFAULT NULL,
    owner_agent     VARCHAR(20)   NOT NULL DEFAULT 'SA'  COMMENT '定義此契約的 Agent',
    is_locked       TINYINT(1)    NOT NULL DEFAULT 0     COMMENT '0=未鎖定, 1=已鎖定（Manager 核准後設為 1）',
    created_at      DATETIME      NOT NULL DEFAULT NOW(),
    FOREIGN KEY (task_id) REFERENCES tasks(id) ON DELETE CASCADE,
    UNIQUE KEY uq_task_contract (task_id, contract_type, identifier(150)),
    INDEX idx_task_locked (task_id, is_locked)
) COMMENT = '架構契約，SA 定義後 Manager 核准即鎖定，下游 Agent 必須遵守';

-- 4. 審查記錄
CREATE TABLE IF NOT EXISTS review_records (
    id               BIGINT AUTO_INCREMENT PRIMARY KEY,
    task_id          BIGINT        NOT NULL,
    reviewer_agent   VARCHAR(20)   NOT NULL   COMMENT 'MANAGER | SE | DBA',
    target_artifact  VARCHAR(30)   NOT NULL,
    round            INT           NOT NULL DEFAULT 1,
    verdict          VARCHAR(30)   NOT NULL   COMMENT 'APPROVED | APPROVED_WITH_COMMENTS | REJECTED | ARCH_FLAW_DETECTED',
    comments         TEXT          DEFAULT NULL,
    required_changes TEXT          DEFAULT NULL,
    arch_flaw_detail TEXT          DEFAULT NULL  COMMENT 'ARCH_FLAW_DETECTED 時填入，JSON 格式',
    created_at       DATETIME      NOT NULL DEFAULT NOW(),
    FOREIGN KEY (task_id) REFERENCES tasks(id) ON DELETE CASCADE,
    INDEX idx_task_agent_round (task_id, reviewer_agent, round)
);

-- 5. 狀態流轉記錄
CREATE TABLE IF NOT EXISTS iteration_log (
    id              BIGINT AUTO_INCREMENT PRIMARY KEY,
    task_id         BIGINT        NOT NULL,
    from_status     VARCHAR(30)   NOT NULL,
    to_status       VARCHAR(30)   NOT NULL,
    triggered_by    VARCHAR(30)   NOT NULL   COMMENT 'PM | MANAGER | SA | DBA | SE | BACKEND_PG | FRONTEND_PG | ARCH_ROLLBACK | SYSTEM',
    note            VARCHAR(500)  DEFAULT NULL,
    created_at      DATETIME      NOT NULL DEFAULT NOW(),
    FOREIGN KEY (task_id) REFERENCES tasks(id) ON DELETE CASCADE,
    INDEX idx_task_created (task_id, created_at)
);

-- 6. 錯誤學習庫（跨任務共用）
-- ★ error_code 標準化：通用版描述，不限定特定語言/框架
-- ★ UNIQUE KEY 用 error_code（標準化代碼），避免 LLM 每次文字不同導致比對失敗
CREATE TABLE IF NOT EXISTS error_library (
    id                BIGINT AUTO_INCREMENT PRIMARY KEY,
    agent_type        VARCHAR(20)   NOT NULL   COMMENT 'PM | SA | SE | DBA | BACKEND_PG | FRONTEND_PG',
    error_code        VARCHAR(50)   NOT NULL   COMMENT '標準化代碼，如 ERR_PG_NO_TRANSACTION',
    error_pattern     VARCHAR(300)  NOT NULL   COMMENT '人類可讀的錯誤描述',
    prevention        TEXT          NOT NULL,
    example           TEXT          DEFAULT NULL,
    source_task_slug  VARCHAR(100)  DEFAULT NULL,
    occurrence_count  INT           NOT NULL DEFAULT 1,
    last_seen         DATETIME      NOT NULL DEFAULT NOW(),
    UNIQUE KEY uq_agent_code (agent_type, error_code),
    INDEX idx_agent_count (agent_type, occurrence_count DESC)
) COMMENT = '跨任務錯誤學習庫，每次審查被拒絕後自動累加';
```

### project_profile JSON 欄位說明

`tasks.project_profile` 儲存由 PM 產出的 Project Profile，結構如下：

```json
{
  "project_type": "web-app | cli-tool | library | api-service | desktop-app",
  "primary_language": "java | python | typescript | powershell | csharp | go",
  "framework": "spring-boot | fastapi | express | nextjs | none",
  "database": { "needed": true, "type": "mysql | postgres | mssql | oracle | mongodb | none" },
  "frontend": { "needed": true, "tech": "react | vue | angular | jsp | svelte | none" },
  "build_tool": "maven | gradle | npm | pip | dotnet | none",
  "architecture_style": "layered | modular | script-collection | microservices",
  "testing_framework": "junit | pytest | jest | pester | none",
  "required_agents": ["PM", "SA", "SE", "DBA", "PG", "FRONTEND_PG"]
}
```

**欄位用途：**

| 欄位 | 說明 | 影響範圍 |
|------|------|---------|
| `project_type` | 專案類型 | PM/SA 架構決策依據 |
| `primary_language` | 主要程式語言 | SA/SE/PG 產出程式碼語言 |
| `framework` | 使用框架 | SA 架構設計、PG 程式碼骨架 |
| `database` | 資料庫需求 | 決定是否 spawn DBA、DBA 產出 DDL 方言 |
| `frontend` | 前端需求 | 決定是否 spawn Frontend PG |
| `build_tool` | 建置工具 | SE/PG 產出 build 設定檔 |
| `architecture_style` | 架構風格 | SA 架構設計模式 |
| `testing_framework` | 測試框架 | PG 產出測試程式碼 |
| `required_agents` | 所需 Agent 列表 | Orchestrator 動態組隊依據 |

**讀取 project_profile 中的特定欄位（MySQL JSON 函數）：**

```sql
-- 讀取 primary_language
SELECT JSON_UNQUOTE(JSON_EXTRACT(project_profile, '$.primary_language')) AS lang
FROM tasks WHERE id = ?;

-- 讀取 database.needed
SELECT JSON_EXTRACT(project_profile, '$.database.needed') AS db_needed
FROM tasks WHERE id = ?;

-- 讀取 required_agents 陣列
SELECT JSON_EXTRACT(project_profile, '$.required_agents') AS agents
FROM tasks WHERE id = ?;

-- 判斷某 Agent 是否在 required_agents 中
SELECT JSON_CONTAINS(project_profile, '"DBA"', '$.required_agents') AS has_dba
FROM tasks WHERE id = ?;
```

### 動態組隊規則

PM 根據需求分析結果決定 `required_agents`，預設規則如下：

| 情境 | required_agents | 說明 |
|------|----------------|------|
| 全端 Web App | PM, SA, SE, DBA, PG, FRONTEND_PG | 完整團隊 |
| 純 API Service | PM, SA, SE, DBA, PG | 無前端 |
| CLI 工具 | PM, SA, SE, PG | 無資料庫、無前端 |
| Library / SDK | PM, SA, SE, PG | 無資料庫、無前端 |
| 無資料庫的 Web App | PM, SA, SE, PG, FRONTEND_PG | 無 DBA |

Orchestrator 在 `/team-build` 階段根據 `required_agents` 決定要 spawn 哪些 Agent。

### SQL 檔案清單

```
sql/
├── 01_create_schema.sql        ← 完整 Schema（V2 多技術棧版本）+ 預載 Error Code
├── 02_migrate_v1_to_v2.sql     ← V1 → V2 遷移腳本（若從舊版升級用）
└── 02_diagnostic_queries.sql   ← 診斷查詢（檢查資料完整性、統計用）
```

### DBHub MCP 設定

Subagent 透過 DBHub MCP 連線 MySQL，設定方式：

```json
// Claude Code MCP 設定
{
  "mcpServers": {
    "dbhub": {
      "command": "npx",
      "args": ["-y", "@bytebase/dbhub"],
      "env": {
        "DSN": "mysql://<DB_USER>:<DB_PASSWORD>@<DB_HOST>:3306/agent_team"
      }
    }
  }
}
```

確認連線：
```bash
claude mcp list
# 應看到 dbhub
```

---

## Layer 3：Notion 資料庫設定

Notion 只用於**人類閱讀**，不作為 Agent 即時通訊媒介。

### 建立 Notion 頁面結構

```
AI Agent 團隊工作區（已存在）
└── 任務交付記錄（Database）← 新建
     Properties：
       任務名稱（Title）
       Slug（Text）
       狀態（Select）：進行中 / 已完成
       Project Type（Select）：web-app / cli-tool / library / api-service / desktop-app
       Primary Language（Select）：java / python / typescript / powershell / csharp / go
       建立日期（Date）
       MySQL Task ID（Number）
```

每個任務完成後，Orchestrator 在此 Database 建立一筆記錄，
並在頁面內依序建立以下子頁面：
- FRD（功能需求文件）
- Project Profile（技術棧與架構決策）
- API Spec（技術規格）
- 架構設計
- DB 設計（若有）
- 審查報告
- 迭代記錄

---

## 資訊流總覽

```
使用者                Orchestrator（Skill）           MySQL
  │                         │                          │
  │ /team-start "需求"      │                          │
  │ 或 --spec SPEC.md       │                          │
  │──────────────────────▶  │                          │
  │                         │ INSERT tasks             │
  │                         │ （project_profile='{}'） │
  │                         │ ─────────────────────────▶
  │                         │                          │
  │                         │ SELECT error_library     │
  │                         │ ◀─────────────────────────
  │                         │                          │
  │                         │ [spawn PM subagent]      │
  │                         │ Prompt 包含：            │
  │                         │ - 需求描述（或 SPEC 內容）│
  │                         │ - 過去 PM 的常見錯誤      │
  │                         │                          │
  │                         │ PM 回傳：                │
  │                         │ - FRD 文字               │
  │                         │ - Project Profile JSON   │
  │                         │                          │
  │                         │ INSERT spec_artifacts    │
  │                         │ UPDATE tasks SET         │
  │                         │   project_profile='{...}'│
  │                         │ ─────────────────────────▶
  │                         │                          │
  │                         │ [spawn Manager subagent] │
  │                         │ Prompt 包含：            │
  │                         │ - FRD 完整內容           │
  │                         │ - Project Profile        │
  │                         │                          │
  │                         │ Manager 回傳 verdict JSON│
  │                         │                          │
  │                         │ INSERT review_records    │
  │                         │ UPDATE spec_artifacts    │
  │                         │ UPDATE tasks.status      │
  │                         │ INSERT iteration_log     │
  │                         │ ─────────────────────────▶
  │                         │                          │
  │ 顯示摘要（含 Profile）  │                          │
  │ 提示 /team-design       │                          │
  │◀────────────────────────│                          │
```

---

## tasks.status 狀態流轉

```sql
REQUIREMENTS   ← /team-start 後建立任務
    ↓ Manager APPROVED FRD + Profile
SA_DESIGNING   ← /team-design 執行中
    ↓ Manager APPROVED ARCH
DEVELOPING     ← /team-build 執行中（依 Profile 動態組隊）
    ↓ PG 完成
REVIEWING      ← /team-review 執行中（SE + DBA + Manager）
    ↓ Manager APPROVED
DONE           ← 同步到 Notion

ABORTED        ← 任何階段人工中止
```

---

## 驗收條件

- [ ] `agent_team` 資料庫可建立，所有 6 個 Table 正確（`IF NOT EXISTS` 確保冪等）
- [ ] `tasks` 表包含 `project_profile` JSON 欄位與 `spec_source` 欄位（無舊版 db_type / java_version 等固定欄位）
- [ ] `arch_contracts` 表包含 `owner_agent` 欄位，支援 MODULE_INTERFACE / FUNCTION_SIGNATURE / DATA_MODEL 等通用 contract_type
- [ ] `error_library` 使用 `error_code`（標準化代碼）作為 UNIQUE KEY，通用版描述不限定特定語言
- [ ] `sql/01_create_schema.sql` 包含預載的標準化 Error Code（通用版）
- [ ] `sql/02_migrate_v1_to_v2.sql` 存在，可從 V1 Schema 升級到 V2
- [ ] `sql/02_diagnostic_queries.sql` 存在，提供診斷查詢
- [ ] DBHub MCP 連線 MySQL 成功（`claude mcp list` 看到 dbhub）
- [ ] Notion MCP 可用（`claude mcp list` 看到 notion）
- [ ] 7 個 Skill 檔案存在於 `~/.claude/commands/`：team-start / team-design / team-build / team-review / team-run / team-status / team-sync
- [ ] `/team-start "測試"` 可在 MySQL 建立 tasks 記錄，project_profile 初始為空 JSON
- [ ] `/team-start --spec path/to/SPEC.md` 可讀取 SPEC 檔案並傳遞給 PM
- [ ] PM 產出的 Profile 可正確寫入 tasks.project_profile
- [ ] `/team-start` 執行後 tasks.status = 'REQUIREMENTS'
- [ ] Agent Teams 環境變數設定完成
