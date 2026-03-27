# Step 3：資料庫通訊協議（MySQL + Notion）

## 目標

定義 Agent 之間透過 **MySQL** 共享資訊的完整機制，解決以下核心問題：
1. 多個 Agent 並行工作時，產出的模組名稱、函式簽名必須一致
2. 下游 Agent（PG）開始前，上游產出必須完整且通過審查
3. 同一個錯誤不能在不同任務中重複發生
4. 不同技術棧的專案透過 `project_profile` 統一管理

---

## 架構總覽

```
┌─────────────────────────────────────────────────────┐
│                   MySQL（單一資料來源）               │
│                                                     │
│  tasks          spec_artifacts    arch_contracts    │
│  review_records iteration_log     error_library     │
└─────────────────────────────────────────────────────┘
         ↑ 讀/寫              ↑ 讀/寫
┌────────┴────────┐    ┌──────┴──────────┐
│  Orchestrator   │    │  各 Subagent    │
│  (Skill 本身)   │    │  (透過 Prompt   │
│                 │    │   內嵌資料結果)  │
└─────────────────┘    └─────────────────┘
         │ 任務完成後
         ▼
┌─────────────────┐
│     Notion      │
│  （人類閱讀用）  │
└─────────────────┘
```

**原則：**
- Orchestrator 負責所有 DB 讀寫，Subagent 只接收已整理好的資訊
- Subagent 的輸出以文字回傳，Orchestrator 解析後寫入 MySQL
- Notion 只在任務完成後同步，不作為即時通訊媒介
- 技術棧資訊集中在 `tasks.project_profile` JSON 欄位，Orchestrator 解構後注入 Prompt

---

## MySQL Schema 設計

### Table 1：tasks（任務主表）

V2 改用 `project_profile` JSON 欄位，移除舊版固定技術棧欄位（db_type / java_version / spring_boot_version / frontend_required / frontend_tech）。

```sql
CREATE TABLE IF NOT EXISTS tasks (
    id                  BIGINT AUTO_INCREMENT PRIMARY KEY,
    slug                VARCHAR(100) NOT NULL UNIQUE     COMMENT '任務識別碼，kebab-case',
    name                VARCHAR(255) NOT NULL            COMMENT '任務名稱（使用者輸入）',
    status              VARCHAR(30)  NOT NULL DEFAULT 'REQUIREMENTS'
                                                        COMMENT 'REQUIREMENTS | SA_DESIGNING | DEVELOPING | REVIEWING | DONE | ABORTED',
    project_profile     JSON         NOT NULL            COMMENT 'Project Profile（技術棧、架構風格、所需 Agent），由 PM 產出',
    -- 結構：
    -- {
    --   "project_type": "web-app | cli-tool | library | api-service | desktop-app",
    --   "primary_language": "java | python | typescript | powershell | csharp | go",
    --   "framework": "spring-boot | fastapi | express | nextjs | none",
    --   "database": { "needed": true, "type": "mysql | postgres | mssql | oracle | mongodb | none" },
    --   "frontend": { "needed": true, "tech": "react | vue | angular | jsp | svelte | none" },
    --   "build_tool": "maven | gradle | npm | pip | dotnet | none",
    --   "architecture_style": "layered | modular | script-collection | microservices",
    --   "testing_framework": "junit | pytest | jest | pester | none",
    --   "required_agents": ["PM", "SA", "SE", "DBA", "PG", "FRONTEND_PG"]
    -- }
    spec_source         VARCHAR(500) DEFAULT NULL        COMMENT 'SPEC 檔案來源路徑或 URL（若有）',
    notion_page_id      VARCHAR(100) DEFAULT NULL        COMMENT '同步後填入',
    notion_sync_status  VARCHAR(20)  NOT NULL DEFAULT 'PENDING'
                                                        COMMENT 'PENDING | SUCCESS | FAILED',
    created_at          DATETIME     NOT NULL DEFAULT NOW(),
    updated_at          DATETIME     NOT NULL DEFAULT NOW() ON UPDATE NOW()
) COMMENT = '任務主表，每個開發任務一筆記錄';
```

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

---

### Table 2：spec_artifacts（規格文件）

所有 Agent 產出的文字內容（Markdown / YAML / SQL / 程式碼）統一存這裡。

```sql
CREATE TABLE IF NOT EXISTS spec_artifacts (
    id            BIGINT AUTO_INCREMENT PRIMARY KEY,
    task_id       BIGINT       NOT NULL,
    artifact_type VARCHAR(30)  NOT NULL
                               COMMENT 'FRD | SPEC | ARCH | DB_DESIGN | DDL | CODE_SKELETON | BACKEND_LOGIC | FRONTEND_CODE',
    content       LONGTEXT     NOT NULL   COMMENT '完整 Markdown / YAML / SQL / 程式碼內容',
    version       INT          NOT NULL DEFAULT 1,
    status        VARCHAR(20)  NOT NULL DEFAULT 'DRAFT'
                               COMMENT 'DRAFT | APPROVED | SUPERSEDED',
    created_by    VARCHAR(20)  NOT NULL   COMMENT 'PM | SA | DBA | SE | BACKEND_PG | FRONTEND_PG',
    chunk_id      INT          DEFAULT NULL  COMMENT 'Backend PG 分批產出用（Per-Service/Module Chunking）',
    created_at    DATETIME     NOT NULL DEFAULT NOW(),

    FOREIGN KEY (task_id) REFERENCES tasks(id) ON DELETE CASCADE,
    INDEX idx_task_type_version (task_id, artifact_type, version),
    INDEX idx_task_type_status  (task_id, artifact_type, status)
);
```

**讀最新版本：**
```sql
SELECT content FROM spec_artifacts
WHERE task_id = ? AND artifact_type = ? AND status != 'SUPERSEDED'
ORDER BY version DESC LIMIT 1;
```

**提交新版本（舊版自動標記 SUPERSEDED）：**
```sql
-- 先標記舊版
UPDATE spec_artifacts
SET status = 'SUPERSEDED'
WHERE task_id = ? AND artifact_type = ? AND status = 'DRAFT';

-- 再插入新版
INSERT INTO spec_artifacts (task_id, artifact_type, content, version, created_by)
SELECT ?, ?, ?, COALESCE(MAX(version), 0) + 1, ?
FROM spec_artifacts WHERE task_id = ? AND artifact_type = ?;
```

---

### Table 3：arch_contracts（架構契約）★ 防止「合不起來」的核心

SA 完成架構設計且 Manager 核准後，Orchestrator 解析 arch 內容，
將所有模組名稱、函式/方法簽名、API 端點寫入此表並**鎖定**。
後續所有 Agent 必須嚴格遵守這些定義。

V2 新增：`owner_agent` 欄位（記錄定義此契約的 Agent），以及通用 contract_type（MODULE_INTERFACE / FUNCTION_SIGNATURE / DATA_MODEL）。

```sql
CREATE TABLE IF NOT EXISTS arch_contracts (
    id              BIGINT AUTO_INCREMENT PRIMARY KEY,
    task_id         BIGINT       NOT NULL,
    contract_type   VARCHAR(30)  NOT NULL
                                 COMMENT 'ENTITY_CLASS | REPOSITORY_CLASS | SERVICE_INTERFACE | METHOD_SIGNATURE | FUNCTION_SIGNATURE | MODULE_INTERFACE | DTO_CLASS | API_ENDPOINT | DATA_MODEL',
    identifier      VARCHAR(200) NOT NULL  COMMENT '類別名/模組名/函式名/方法簽名',
    definition      TEXT         DEFAULT NULL  COMMENT '完整定義（含路徑、套件、參數型別）',
    owner_agent     VARCHAR(20)  NOT NULL DEFAULT 'SA'  COMMENT '定義此契約的 Agent',
    is_locked       TINYINT(1)   NOT NULL DEFAULT 0     COMMENT '0=未鎖定, 1=已鎖定（Manager 核准後設為 1）',
    created_at      DATETIME     NOT NULL DEFAULT NOW(),

    FOREIGN KEY (task_id) REFERENCES tasks(id) ON DELETE CASCADE,
    UNIQUE KEY uq_task_contract (task_id, contract_type, identifier(150)),
    INDEX idx_task_locked (task_id, is_locked)
) COMMENT = '架構契約，SA 定義後 Manager 核准即鎖定，下游 Agent 必須遵守';
```

**contract_type 說明：**

| contract_type | 適用場景 | 說明 |
|--------------|---------|------|
| `MODULE_INTERFACE` | 所有語言 | 模組/套件的公開介面定義（適用 non-OOP 語言如 Go、PowerShell） |
| `SERVICE_INTERFACE` | OOP 語言 | Service 層介面（Java Interface、Python ABC、TypeScript Interface） |
| `METHOD_SIGNATURE` | OOP 語言 | 具體方法簽名（含參數與回傳型別） |
| `FUNCTION_SIGNATURE` | 函式導向語言 | 獨立函式簽名（Go func、PowerShell Function、Python def） |
| `DTO_CLASS` | 有型別系統的語言 | 資料傳輸物件定義 |
| `API_ENDPOINT` | API 類型專案 | REST/GraphQL 端點定義 |
| `REPOSITORY_INTERFACE` | 有資料庫的專案 | 資料存取層介面 |
| `ENTITY_CLASS` | ORM 框架 | ORM Entity / Model 定義 |
| `DATA_MODEL` | 所有有資料庫的專案 | 資料模型（通用，含 NoSQL） |

**Manager 核准 Arch 後，Orchestrator 鎖定所有契約：**
```sql
UPDATE arch_contracts SET is_locked = 1 WHERE task_id = ?;
```

**DBA 啟動前，Orchestrator 查詢契約並嵌入 Prompt：**
```sql
SELECT identifier, definition FROM arch_contracts
WHERE task_id = ? AND contract_type IN ('ENTITY_CLASS', 'DATA_MODEL', 'REPOSITORY_INTERFACE')
AND is_locked = 1;
```

**SE 啟動前，Orchestrator 查詢契約並嵌入 Prompt：**
```sql
SELECT identifier, definition FROM arch_contracts
WHERE task_id = ? AND contract_type IN (
    'SERVICE_INTERFACE', 'METHOD_SIGNATURE', 'FUNCTION_SIGNATURE',
    'MODULE_INTERFACE', 'DTO_CLASS', 'API_ENDPOINT'
)
AND is_locked = 1;
```

**PG 啟動前，Orchestrator 執行一致性驗證：**
```sql
-- 驗證 DBA 產出的 Data Model / Entity 是否都在契約內
SELECT ac.identifier, ac.contract_type
FROM arch_contracts ac
WHERE ac.task_id = ? AND ac.contract_type IN ('ENTITY_CLASS', 'DATA_MODEL') AND ac.is_locked = 1
AND ac.identifier NOT IN (
    /* 從 DB_DESIGN artifact 解析出的模型名稱清單 */
);
-- 若有結果 → 衝突，DBA 需修正後才能繼續
```

---

### Table 4：review_records（審查記錄）

```sql
CREATE TABLE IF NOT EXISTS review_records (
    id                  BIGINT AUTO_INCREMENT PRIMARY KEY,
    task_id             BIGINT       NOT NULL,
    reviewer_agent      VARCHAR(20)  NOT NULL  COMMENT 'MANAGER | SE | DBA',
    target_artifact     VARCHAR(30)  NOT NULL  COMMENT '被審查的 artifact 類型',
    round               INT          NOT NULL DEFAULT 1,
    verdict             VARCHAR(30)  NOT NULL
                                     COMMENT 'APPROVED | APPROVED_WITH_COMMENTS | REJECTED | ARCH_FLAW_DETECTED',
    comments            TEXT         DEFAULT NULL  COMMENT '審查意見（JSON 格式的 critical_issues 陣列）',
    required_changes    TEXT         DEFAULT NULL  COMMENT '必須修改的項目清單',
    arch_flaw_detail    TEXT         DEFAULT NULL  COMMENT 'ARCH_FLAW_DETECTED 時填入，JSON 格式',
    created_at          DATETIME     NOT NULL DEFAULT NOW(),

    FOREIGN KEY (task_id) REFERENCES tasks(id) ON DELETE CASCADE,
    INDEX idx_task_agent_round (task_id, reviewer_agent, round)
);
```

**查詢某任務的審查輪次：**
```sql
SELECT round, verdict, required_changes
FROM review_records
WHERE task_id = ? AND target_artifact = 'FRD'
ORDER BY round;
```

**超過審查上限的判斷：**
```sql
SELECT COUNT(*) AS rejected_count
FROM review_records
WHERE task_id = ? AND target_artifact = ? AND verdict = 'REJECTED';
-- 若 >= 2 → 觸發人工介入
```

---

### Table 5：iteration_log（狀態流轉記錄）

```sql
CREATE TABLE IF NOT EXISTS iteration_log (
    id              BIGINT AUTO_INCREMENT PRIMARY KEY,
    task_id         BIGINT       NOT NULL,
    from_status     VARCHAR(30)  NOT NULL,
    to_status       VARCHAR(30)  NOT NULL,
    triggered_by    VARCHAR(30)  NOT NULL  COMMENT 'PM | MANAGER | SA | DBA | SE | BACKEND_PG | FRONTEND_PG | ARCH_ROLLBACK | SYSTEM',
    note            VARCHAR(500) DEFAULT NULL,
    created_at      DATETIME     NOT NULL DEFAULT NOW(),

    FOREIGN KEY (task_id) REFERENCES tasks(id) ON DELETE CASCADE,
    INDEX idx_task_created (task_id, created_at)
);
```

---

### Table 6：error_library（錯誤學習庫）★ 越用越聰明

跨任務共用，不屬於任何單一 task。每次審查被拒絕時自動更新。

V2 改進：使用 `error_code`（標準化代碼）作為 UNIQUE KEY，取代舊版的 `error_pattern` 文字比對；Error Code 為通用版描述，不限定特定語言/框架。

```sql
CREATE TABLE IF NOT EXISTS error_library (
    id                BIGINT AUTO_INCREMENT PRIMARY KEY,
    agent_type        VARCHAR(20)  NOT NULL  COMMENT 'PM | SA | SE | DBA | BACKEND_PG | FRONTEND_PG',
    error_code        VARCHAR(50)  NOT NULL  COMMENT '標準化代碼，如 ERR_PG_NO_TRANSACTION',
    error_pattern     VARCHAR(300) NOT NULL  COMMENT '人類可讀的錯誤描述',
    prevention        TEXT         NOT NULL  COMMENT '預防方法，注入下次 subagent 的 Prompt',
    example           TEXT         DEFAULT NULL,
    source_task_slug  VARCHAR(100) DEFAULT NULL,
    occurrence_count  INT          NOT NULL DEFAULT 1,
    last_seen         DATETIME     NOT NULL DEFAULT NOW(),

    UNIQUE KEY uq_agent_code (agent_type, error_code),
    INDEX idx_agent_count (agent_type, occurrence_count DESC)
);
```

**審查被拒絕後，自動累加次數：**
```sql
INSERT INTO error_library (agent_type, error_code, error_pattern, prevention, example, source_task_slug)
VALUES (?, ?, ?, ?, ?, ?)
ON DUPLICATE KEY UPDATE
    occurrence_count = occurrence_count + 1,
    last_seen = NOW(),
    example = VALUES(example);
```

**每個 Agent 啟動前，Orchestrator 查詢過去錯誤並注入 Prompt：**
```sql
SELECT error_code, error_pattern, prevention, occurrence_count
FROM error_library
WHERE agent_type = ?
ORDER BY occurrence_count DESC, last_seen DESC
LIMIT 10;
```

---

## Agent 間資訊傳遞流程

### 核心原則：Orchestrator 是唯一的 DB 操作者

```
Orchestrator
  │
  ├─ [spawn 前] 從 MySQL 讀取所需資料
  │              → 從 project_profile 解構出技術環境變數（11 個模板變數）
  │              → 整理成結構化文字
  │              → 以 {{variable}} 注入 subagent 的 Prompt
  │
  ├─ [spawn subagent] 執行 → 回傳輸出文字
  │
  └─ [spawn 後] 解析 subagent 的輸出
                → 寫入 MySQL
                → 更新 tasks.status
                → 寫入 iteration_log
```

### Orchestrator 變數注入流程（每次 spawn 前執行）

```
1. SELECT project_profile FROM tasks WHERE slug = ?
2. 解構 JSON 為 11 個模板變數：
   - {{project_type}}         = project_profile.project_type
   - {{primary_language}}     = project_profile.primary_language
   - {{framework}}            = project_profile.framework
   - {{database_type}}        = project_profile.database.type
   - {{database_needed}}      = project_profile.database.needed
   - {{frontend_needed}}      = project_profile.frontend.needed
   - {{frontend_tech}}        = project_profile.frontend.tech
   - {{build_tool}}           = project_profile.build_tool
   - {{architecture_style}}   = project_profile.architecture_style
   - {{testing_framework}}    = project_profile.testing_framework
   - {{required_agents}}      = project_profile.required_agents
3. 將 {{variable}} 替換為實際值後，傳入 subagent Prompt
```

### 各階段的 DB 操作

```
/team-start
  寫入：tasks（新任務，project_profile 初始為空 JSON '{}'）
  寫入：tasks.spec_source（若使用 --spec 模式）
  ─────────────────────────────────────
  spawn PM：
    讀取：error_library WHERE agent_type='PM'（注入 Prompt）
    讀取：tasks（注入需求描述）
    讀取：spec_source 指向的 SPEC 檔案（若有）
    → PM 回傳 FRD 文字 + project_profile JSON
    寫入：spec_artifacts（FRD, DRAFT）
    更新：tasks.project_profile = PM 產出的 profile
    寫入：iteration_log（IDLE → FRD_DRAFT）
  ─────────────────────────────────────
  spawn Manager（需求 + Profile 審查）：
    讀取：spec_artifacts（FRD 最新版）
    讀取：tasks.project_profile（審查技術棧合理性）
    → Manager 回傳 verdict + comments
    寫入：review_records（round, verdict, comments）
    若 REJECTED：
      寫入：error_library（PM 的錯誤模式）
      → 回到 spawn PM（帶入 required_changes）
    若 APPROVED：
      更新：spec_artifacts.status = 'APPROVED'
      更新：tasks.status = 'SA_DESIGNING'
      寫入：iteration_log
      ★ 觸發 Notion 同步（Profile 審查通過）

/team-design
  ─────────────────────────────────────
  從 project_profile 解構 11 個變數，注入 SA Prompt
  ─────────────────────────────────────
  spawn SA：
    讀取：spec_artifacts（FRD APPROVED）
    讀取：tasks.project_profile（取得技術棧資訊）
    讀取：error_library WHERE agent_type='SA'
    → SA 回傳 SPEC + ARCH 文字
    寫入：spec_artifacts（SPEC, DRAFT）
    寫入：spec_artifacts（ARCH, DRAFT）
    寫入：arch_contracts（解析 ARCH，插入所有契約，is_locked=0，owner_agent='SA'）
  ─────────────────────────────────────
  spawn Manager（架構審查）：
    讀取：spec_artifacts（SPEC + ARCH）
    讀取：tasks.project_profile（確認架構與技術棧一致）
    → Manager 回傳 verdict
    若 APPROVED：
      更新：arch_contracts.is_locked = 1（鎖定所有契約）
      更新：spec_artifacts.status = 'APPROVED'（SPEC + ARCH）
      更新：tasks.status = 'DEVELOPING'

/team-build
  ─────────────────────────────────────
  讀取：tasks.project_profile → 解構 required_agents
  根據 required_agents 決定 spawn 哪些 Agent（動態組隊）：
  ─────────────────────────────────────

  【條件判斷：DBA】
  IF "DBA" IN required_agents AND database.needed = true：
    [並行] spawn DBA：
      讀取：spec_artifacts（SPEC + ARCH）
      讀取：arch_contracts WHERE contract_type IN ('ENTITY_CLASS','DATA_MODEL','REPOSITORY_INTERFACE') AND is_locked=1
      讀取：error_library WHERE agent_type='DBA'
      注入：{{database_type}}, {{framework}}（決定 ORM 類型）
      → DBA 回傳 DB_DESIGN + DDL + ORM 映射
      寫入：spec_artifacts（DB_DESIGN）
      寫入：spec_artifacts（DDL）

  【條件判斷：SE】
  IF "SE" IN required_agents：
    [與 DBA 並行] spawn SE：
      讀取：spec_artifacts（SPEC + ARCH）
      讀取：arch_contracts WHERE contract_type IN ('SERVICE_INTERFACE','METHOD_SIGNATURE','FUNCTION_SIGNATURE','MODULE_INTERFACE','DTO_CLASS','API_ENDPOINT') AND is_locked=1
      讀取：error_library WHERE agent_type='SE'
      注入：{{primary_language}}, {{framework}}, {{build_tool}}
      → SE 回傳 Code Skeleton
      寫入：spec_artifacts（CODE_SKELETON）

  ─────────────────────────────────────
  [一致性驗證 - Orchestrator 執行，不需要 subagent]
    IF DBA 有產出：
      比對 DB_DESIGN 的模型名稱 vs arch_contracts（ENTITY_CLASS / DATA_MODEL）
    IF SE 有產出：
      比對 CODE_SKELETON 的方法/函式名稱 vs arch_contracts（METHOD_SIGNATURE / FUNCTION_SIGNATURE）
    若有不一致 → 顯示衝突清單 → 要求人工確認或自動修正
  ─────────────────────────────────────

  【條件判斷：PG】
  IF "PG" IN required_agents：
    spawn PG（Backend PG，Per-Service/Module Chunking）：
      讀取：spec_artifacts（ARCH + DB_DESIGN + DDL + CODE_SKELETON，依實際存在的 artifact）
      讀取：arch_contracts（全部，確認命名一致性）
      讀取：error_library WHERE agent_type='BACKEND_PG'
      注入：{{primary_language}}, {{framework}}, {{testing_framework}}, {{architecture_style}}
      → PG 回傳 Business Logic + Tests
      寫入：spec_artifacts（BACKEND_LOGIC，chunk_id=N）

  【條件判斷：Frontend PG】
  IF "FRONTEND_PG" IN required_agents AND frontend.needed = true：
    spawn Frontend PG：
      讀取：spec_artifacts（SPEC + CODE_SKELETON 中的例外處理定義）
      讀取：error_library WHERE agent_type='FRONTEND_PG'
      注入：{{frontend_tech}}
      → Frontend PG 回傳前端程式碼
      寫入：spec_artifacts（FRONTEND_CODE）

/team-review
  ─────────────────────────────────────
  讀取：tasks.project_profile → 解構 required_agents
  根據 required_agents 決定 spawn 哪些 Reviewer：
  ─────────────────────────────────────

  IF "SE" IN required_agents AND BACKEND_LOGIC artifact 存在：
    spawn SE（Code Review）：
      讀取：spec_artifacts（SPEC + CODE_SKELETON + BACKEND_LOGIC）
      讀取：arch_contracts（API_ENDPOINT + METHOD_SIGNATURE / FUNCTION_SIGNATURE，驗證一致性）
      → SE 回傳 verdict + critical_issues
      寫入：review_records
      若 REJECTED：寫入 error_library（PG 的錯誤模式）
  ─────────────────────────────────────

  IF "DBA" IN required_agents AND BACKEND_LOGIC artifact 存在：
    spawn DBA（DB Review）：
      讀取：spec_artifacts（DB_DESIGN + BACKEND_LOGIC）
      → DBA 回傳 verdict
      寫入：review_records
  ─────────────────────────────────────

  spawn Manager（Final）：
    讀取：spec_artifacts（FRD + SPEC + BACKEND_LOGIC + FRONTEND_CODE，依實際存在的 artifact）
    讀取：review_records（SE + DBA 的審查結果，若有）
    → Manager 回傳 verdict
    寫入：review_records
    若 APPROVED：
      更新：tasks.status = 'DONE'
      觸發：同步到 Notion
```

---

## 防止「合不起來」的設計

### 問題根源

```
SA 定義：UserService.createUser(CreateUserRequest) → UserResponse
                          ↓（鎖定到 arch_contracts）
DBA 讀：arch_contracts → 資料模型必須叫 User（不能叫 UserEntity 或 user_model）
SE  讀：arch_contracts → 方法必須叫 createUser（不能叫 addUser 或 create_user）
PG  讀：DBA 的 User Model + SE 的 createUser → 完美組合
```

### contract_type 使用指引

| 語言類型 | 推薦的 contract_type | 範例 |
|---------|---------------------|------|
| OOP 語言（Java / C# / TypeScript） | SERVICE_INTERFACE + METHOD_SIGNATURE + DTO_CLASS | `UserService.createUser(CreateUserRequest): UserResponse` |
| 函式導向（Go / PowerShell / Python script） | MODULE_INTERFACE + FUNCTION_SIGNATURE | `user.CreateUser(ctx, req) → (resp, error)` |
| 混合型（Python + FastAPI） | SERVICE_INTERFACE + FUNCTION_SIGNATURE | `UserService.create_user(request: CreateUserRequest) -> UserResponse` |

### 一致性驗證時機

| 時機 | 驗證內容 | 不一致時的處理 |
|------|---------|--------------|
| DBA 完成後 | 模型名稱是否符合 arch_contracts | 列出衝突，要求 DBA 修正 |
| SE 完成後 | 方法/函式簽名是否符合 arch_contracts | 列出衝突，要求 SE 修正 |
| PG 啟動前 | DBA + SE 產出是否都已通過驗證 | 否則不啟動 PG |
| SE Review 時 | API 端點對應的方法/函式名稱 | 寫入 review_records |

### 模組/函數名稱一致性驗證

Orchestrator 在 PG 啟動前，執行以下驗證邏輯：

```
1. 從 arch_contracts 取出所有 is_locked=1 的契約
2. 從 DB_DESIGN artifact 解析出所有模型/Entity 名稱
3. 從 CODE_SKELETON artifact 解析出所有方法/函式名稱
4. 比對：
   - 每個 ENTITY_CLASS / DATA_MODEL 契約都有對應的 DBA 產出
   - 每個 METHOD_SIGNATURE / FUNCTION_SIGNATURE 契約都有對應的 SE 產出
   - 名稱完全匹配（大小寫、命名風格依 {{primary_language}} 慣例）
5. 若有不匹配項目 → 停止流程，列出衝突清單
```

---

## Notion 同步時機

| 時機 | 同步內容 | 說明 |
|------|---------|------|
| Profile 審查通過（team-start APPROVED） | FRD 頁面 + Project Profile | 讓人類確認需求方向與技術棧 |
| Arch 被 Manager APPROVED | Spec + Arch 頁面 | 讓人類確認技術方向 |
| 任務 DONE | 全部產出 + Review 報告 | 完整交付文件 |
| 人工觸發 `/team-sync` | 當前最新狀態 | 中途確認進度 |

---

## 驗收條件

- [ ] MySQL Schema 可建立，所有 FK 和 Index 正確
- [ ] tasks 表使用 project_profile JSON 欄位（無舊版固定技術棧欄位）
- [ ] Orchestrator 能從 project_profile 解構所有 11 個 {{variable}} 模板變數
- [ ] arch_contracts 包含 owner_agent 欄位，支援 MODULE_INTERFACE / FUNCTION_SIGNATURE / DATA_MODEL 等通用 contract_type
- [ ] error_library 使用 error_code 標準化代碼作為 UNIQUE KEY
- [ ] arch_contracts 在 Manager 核准 Arch 後自動鎖定
- [ ] DBA 僅在 required_agents 包含 "DBA" 且 database.needed=true 時 spawn
- [ ] Frontend PG 僅在 required_agents 包含 "FRONTEND_PG" 且 frontend.needed=true 時 spawn
- [ ] DBA prompt 包含 arch_contracts 的模型名稱清單
- [ ] SE prompt 包含 arch_contracts 的方法/函式簽名清單
- [ ] PG 啟動前執行一致性驗證，發現衝突時不啟動
- [ ] 每次審查被拒絕後 error_library 正確累加次數（使用 error_code 比對）
- [ ] 每個 subagent 啟動前 Orchestrator 注入對應的錯誤學習記錄
- [ ] Profile 審查通過時觸發首次 Notion 同步
- [ ] 任務 DONE 後自動同步到 Notion
