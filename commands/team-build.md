---
name: team-build
description: 讀取已鎖定的 arch_contracts 和 Project Profile，依技術棧動態組隊，以 Agent Teams 並行啟動 DBA + SE 產出 Schema 和程式碼骨架，再以 PG（per-service/module chunks）+ Frontend PG 並行實作業務邏輯。支援 Java/Python/TypeScript/C#/Go/PowerShell 多技術棧。當使用者提到「team-build」、「開始開發」、「產生程式碼」、「build」時觸發此 Skill。
---

# team-build — 開發（動態組隊 + 多技術棧模板化）

讀取已鎖定的 arch_contracts 和 Project Profile，依技術棧動態決定 Agent 組合：
- 第一輪：{DBA（若需要）} + SE 並行
- 一致性驗證
- 第二輪：PG（per-service/module chunks）+ {Frontend PG（若需要）} 並行

---

## 使用方式

```
/team-build              ← 自動讀取最新的 DEVELOPING 任務
/team-build {slug}       ← 指定任務
/team-build --backend-only  ← 強制跳過前端（即使 Profile 有前端）
```

---

## 前置條件

### 1. 確認任務狀態並讀取 Profile

```sql
SELECT id, slug, name, project_profile FROM tasks
WHERE status = 'DEVELOPING'
ORDER BY updated_at DESC LIMIT 1;
```

若無結果 → 停止，提示先執行 `/team-design`。

### 2. 解構 Project Profile

從 `tasks.project_profile` JSON（或備用 `.spec/{slug}/profile.json`）解構以下變數：

```
{{project_type}}         — web-app | cli-tool | library | api-service | desktop-app
{{primary_language}}     — java | python | typescript | csharp | go | powershell
{{framework}}            — spring-boot | fastapi | express | nextjs | aspnet | none
{{database_needed}}      — true | false
{{database_type}}        — mysql | postgres | mssql | oracle | mongodb | none
{{frontend_needed}}      — true | false
{{frontend_tech}}        — react | vue | angular | jsp | none
{{build_tool}}           — maven | gradle | npm | pip | dotnet | none
{{architecture_style}}   — layered | modular | script-collection | microservices
{{testing_framework}}    — junit | pytest | jest | pester | xunit | none
{{required_agents}}      — ["PM","SA","SE","DBA","PG","FRONTEND_PG"] 的子集
```

### 3. 確認 arch_contracts 已鎖定

```sql
SELECT COUNT(*) as unlocked FROM arch_contracts
WHERE task_id = {task_id} AND is_locked = 0;
```

若 unlocked > 0 → 停止，提示 arch_contracts 未鎖定，先完成 `/team-design`。

### 4. 確認 SPEC + ARCH 已 APPROVED

```sql
SELECT artifact_type, status FROM spec_artifacts
WHERE task_id = {task_id} AND artifact_type IN ('SPEC', 'ARCH')
AND status = 'APPROVED';
```

必須有 2 筆 APPROVED 記錄。

---

## 流程

### 步驟 1：讀取所有需要的資料

```sql
-- SPEC 和 ARCH 內容
SELECT artifact_type, content FROM spec_artifacts
WHERE task_id = {task_id} AND artifact_type IN ('SPEC', 'ARCH', 'FRD')
AND status = 'APPROVED' ORDER BY artifact_type;

-- arch_contracts（按類型分組）
SELECT contract_type, identifier, definition FROM arch_contracts
WHERE task_id = {task_id} AND is_locked = 1
ORDER BY contract_type, identifier;

-- DBA 錯誤學習（若 "DBA" in required_agents）
SELECT error_code, error_pattern, prevention, occurrence_count
FROM error_library WHERE agent_type = 'DBA' AND occurrence_count > 0
ORDER BY occurrence_count DESC LIMIT 10;

-- SE 錯誤學習
SELECT error_code, error_pattern, prevention, occurrence_count
FROM error_library WHERE agent_type = 'SE' AND occurrence_count > 0
ORDER BY occurrence_count DESC LIMIT 10;
```

### 步驟 2：顯示執行計畫（動態組隊）

```
即將啟動 team-build：

📋 任務：{slug}（task_id={task_id}）
🔧 技術棧：{{primary_language}} + {{framework}}
🗄️  資料庫：{{database_type}} {若 database_needed=false → "（無）"}
🏗️  架構風格：{{architecture_style}}
🔒 arch_contracts：{N} 筆已鎖定

Agent 配置（根據 Profile 動態決定）：

第一輪（並行）：
  {若 "DBA" in required_agents 且 database_needed=true}
    🗄️  DBA Agent  — Schema 設計 + DDL + ORM 模型
  ⚙️  SE Agent   — 專案設定檔 + 程式碼骨架

第二輪（並行）：
  ☕ PG Agent    — 業務邏輯實作（per-service/module chunks）
  {若 "FRONTEND_PG" in required_agents 且 frontend_needed=true}
    🖥️  Frontend PG — {{frontend_tech}} 頁面 + API 呼叫

確認開始？[Y/n]
```

等使用者確認後繼續。

### 步驟 3：第一輪並行 — {DBA +} SE（Agent Teams）

使用 `Agent` 工具 spawn subagent。

- 若 "DBA" in required_agents 且 database_needed=true → **並行** spawn DBA + SE
- 若不需要 DBA → **僅** spawn SE

#### DBA subagent Prompt（條件：database_needed=true 且 "DBA" in required_agents）：

```
你是 DBA Agent（資料庫管理員），負責設計資料庫 Schema 和 ORM 模型。

## 過去 DBA 任務的常見錯誤
{error_library 清單}

## 你的輸入

API 規格：
---
{SPEC content}
---

架構設計：
---
{ARCH content}
---

## ★ 架構契約（已鎖定，類別名稱不得自行更改）

你的 DDL 和 ORM 模型必須使用以下精確名稱：
{arch_contracts WHERE contract_type IN ('ENTITY_CLASS', 'REPOSITORY_CLASS', 'MODEL_CLASS') 的清單}

## 技術環境

- 目標資料庫：{{database_type}}
- 主要語言：{{primary_language}}
- 框架：{{framework}}

## 資料庫語法對照表

| 功能 | MySQL | PostgreSQL | MSSQL | Oracle | MongoDB |
|------|-------|-----------|-------|--------|---------|
| 自動遞增 | AUTO_INCREMENT | SERIAL / GENERATED ALWAYS AS IDENTITY | IDENTITY(1,1) | SEQUENCE+TRIGGER | ObjectId（自動） |
| 字串 | VARCHAR | VARCHAR | NVARCHAR | VARCHAR2 | String |
| 當前時間 | NOW() | NOW() | GETDATE() | SYSDATE | new Date() |
| 布林 | TINYINT(1) | BOOLEAN | BIT | NUMBER(1) | Boolean |
| 分頁 | LIMIT y OFFSET x | LIMIT y OFFSET x | OFFSET x ROWS FETCH NEXT y ROWS ONLY | ROWNUM / FETCH FIRST | .skip(x).limit(y) |
| JSON | JSON | JSONB | NVARCHAR(MAX) | CLOB | 原生支援 |

## ORM 模型格式（依框架決定）

{若 framework = spring-boot：}
產生 JPA Entity：
- @Entity + @Table 註解
- @Id + @GeneratedValue（依 database_type 選擇 strategy）
- 關聯使用 LAZY Loading
- 含 @CreatedDate + @LastModifiedDate 稽核欄位
寫入路徑：src/main/java/ 對應 package 路徑

{若 framework = fastapi：}
產生 SQLAlchemy Model：
- class 繼承 Base
- Column 定義含型別和約束
- relationship 定義含 lazy 參數
寫入路徑：app/models/ 對應路徑

{若 framework = express：}
產生 Prisma Schema：
- model 定義含欄位型別
- relation 定義
寫入路徑：prisma/schema.prisma

{若 framework = aspnet：}
產生 EF Core Entity：
- class 定義 + DbContext OnModelCreating 設定
- 含 Navigation Property
寫入路徑：Models/ 或 Entities/ 對應路徑

{若 framework = none 或其他：}
只產生 DDL 腳本，不產生 ORM 模型

## 你的任務

A. 設計 Schema（所有資料表 + 索引 + FK）
B. 產出 DDL 腳本（{{database_type}} 語法，可直接執行）
   {若 database_type = mongodb：} 改為產出 Collection 定義 + Validation Schema + 索引指令
C. 產出 ORM 模型（依上方框架規則）

每個表必須有主鍵、created_at、updated_at。
索引針對 SPEC 中每個查詢 API 的 WHERE/ORDER BY 欄位設計。

## 輸出方式（使用 Write 工具寫檔案，不回傳 JSON）

請使用 Write 工具依序寫入以下檔案：

1. `.spec/{slug}/db.md` — Schema 設計文件（資料表清單 + 索引策略 + FK 約束）
2. `.spec/{slug}/db.sql` — DDL 腳本（{{database_type}} 語法，可直接執行）
   {若 database_type = mongodb：} 改為 `.spec/{slug}/db.js`（MongoDB shell 指令）
3. ORM 模型檔案 — 直接寫入專案對應路徑（依上方框架規則）

寫完所有檔案後，回覆一行摘要即可，格式：
「DBA 完成：{N} 個資料表，DDL 已寫入 .spec/{slug}/db.sql，{M} 個 ORM 模型已寫入專案目錄」
```

#### SE subagent Prompt：

```
你是 SE Agent（系統工程師），負責產生 {{primary_language}} + {{framework}} 的程式碼骨架。

## 過去 SE 任務的常見錯誤
{error_library 清單}

## 你的輸入

API / 介面規格：
---
{SPEC content}
---

架構設計（類別/模組清單和介面定義）：
---
{ARCH content}
---

## ★ 架構契約（已鎖定，方法簽名和類別名稱不得自行更改）

你的骨架必須使用以下精確定義：
{arch_contracts WHERE contract_type IN ('SERVICE_INTERFACE', 'METHOD_SIGNATURE', 'DTO_CLASS', 'API_ENDPOINT', 'MODULE_INTERFACE') 的清單}

## 技術環境

- 主要語言：{{primary_language}}
- 框架：{{framework}}
- 建置工具：{{build_tool}}
- 資料庫：{{database_type}}（若 database_needed=false 則「無」）
- 架構風格：{{architecture_style}}
- 測試框架：{{testing_framework}}

## 你的任務

### 1. 產出專案設定檔

依 {{build_tool}}：

{若 build_tool = maven：}
產生 pom.xml：
- 依 {{database_type}} 加入正確 JDBC 依賴（mysql: mysql-connector-j, postgres: postgresql, mssql: mssql-jdbc, oracle: ojdbc11）
- Spring Boot + Web + Data JPA + Validation + Lombok + springdoc-openapi

{若 build_tool = gradle：}
產生 build.gradle(.kts)：
- 同 maven 的依賴，使用 Gradle 語法

{若 build_tool = npm：}
產生 package.json：
- 依 {{framework}} 加入必要依賴（express, prisma, typescript 等）
- 含 scripts（dev, build, test, start）

{若 build_tool = pip：}
產生 requirements.txt 或 pyproject.toml：
- 依 {{framework}} 加入必要依賴（fastapi, uvicorn, sqlalchemy 等）
- 依 {{database_type}} 加入驅動（psycopg2, pymysql, pyodbc 等）

{若 build_tool = dotnet：}
產生 .csproj：
- 依 {{framework}} 加入必要 NuGet 套件
- 依 {{database_type}} 加入 EF Core Provider

{若 build_tool = none：}
不產生設定檔（如 PowerShell 腳本等）

### 2. 產出程式碼骨架

依 {{architecture_style}} 和 {{framework}} 產生對應的程式碼骨架：

{若 architecture_style = layered：}

  {若 framework = spring-boot：}
  - @RestController（方法體留 throw new UnsupportedOperationException("TODO: PG 實作")）
  - Service Interface（無實作）
  - DTO（Java Record 或 Lombok）
  - GlobalExceptionHandler
  - Repository Interface（空介面，PG 補充自訂查詢）

  {若 framework = fastapi：}
  - Router（方法體留 raise NotImplementedError("TODO: PG 實作")）
  - Service class（方法體留 raise NotImplementedError）
  - Pydantic Schema
  - Error Handler middleware
  - Repository class（若有資料庫）

  {若 framework = express：}
  - Controller（方法體留 throw new Error("TODO: PG 實作")）
  - Service class（方法體留 throw new Error）
  - DTO / Validation Schema（Zod 或 class-validator）
  - Error Middleware
  - Repository class（若有資料庫）

  {若 framework = aspnet：}
  - [ApiController]（方法體留 throw new NotImplementedException("TODO: PG 實作")）
  - Service Interface + 空實作
  - DTO / Record
  - ExceptionFilter
  - Repository Interface（若有資料庫）

  {若 framework 為其他：}
  - 依框架慣例產生對應分層骨架
  - 方法體全部留 TODO placeholder（依語言慣例）

{若 architecture_style = modular：}
- 模組入口檔（public API / exports）
- 模組內部元件骨架
- 公開介面定義（interface / protocol / abstract class）
- 方法體全部留 TODO placeholder

{若 architecture_style = script-collection：}
- 主程式入口
- 工具函數檔案（函數簽名 + TODO 方法體）
- 設定檔模板（若需要）
- 每個函數有 docstring/JSDoc 說明參數和回傳值

### 3. 產出 files.md

列出所有產生的檔案清單及其用途，寫入 `.spec/{slug}/files.md`：
格式：| # | 檔案路徑 | 類型 | 說明 |

## 限制

- **方法體全部留 TODO placeholder**，不實作業務邏輯
- 所有檔案有完整的 module/package 宣告
- 不修改 DBA 產生的 ORM 模型（若有）
- 依 {{primary_language}} 的慣例處理命名和檔案組織

## 輸出方式（使用 Write 工具寫檔案，不回傳 JSON）

請使用 Write 工具將所有檔案寫入專案對應路徑。
同時寫入程式碼清單表 `.spec/{slug}/files.md`。

寫完所有檔案後，回覆一行摘要即可，格式：
「SE 完成：{設定檔名稱} + {N} 個骨架檔案，清單見 .spec/{slug}/files.md」
```

### 步驟 4：讀取 .spec/ 檔案，batch INSERT 到 MySQL

使用 Read 工具讀取 DBA 和 SE 寫入的 .spec/ 檔案：

```
{若 DBA 有 spawn：}
Read .spec/{slug}/db.md    → db_design_content
Read .spec/{slug}/db.sql   → ddl_content（或 db.js 若 MongoDB）

Read .spec/{slug}/files.md → skeleton_content
```

一次 batch INSERT（單次 MCP 呼叫）：

```sql
INSERT INTO spec_artifacts (task_id, artifact_type, content, version, status, created_by)
VALUES
  {若 DBA 有 spawn：}
  ({task_id}, 'DB_DESIGN', '{db_design_content}', 1, 'DRAFT', 'DBA'),
  ({task_id}, 'DDL', '{ddl_content}', 1, 'DRAFT', 'DBA'),
  ({task_id}, 'CODE_SKELETON', '{ORM 模型檔案路徑清單}', 1, 'DRAFT', 'DBA'),
  -- SE 產出
  ({task_id}, 'CODE_SKELETON', '{skeleton_content}', 1, 'DRAFT', 'SE');
```

**Orchestrator 摘要：**
```
{若 DBA 有 spawn：} DBA 完成 → .spec/{slug}/db.md + db.sql + ORM 模型已寫入
SE 完成 → 骨架檔案已寫入，清單見 .spec/{slug}/files.md
```

### 步驟 5：★ 一致性驗證（Orchestrator 執行）

從 DBA 和 SE 的產出中提取類別/模組名稱，與 arch_contracts 比對：

```sql
SELECT contract_type, identifier FROM arch_contracts
WHERE task_id = {task_id} AND is_locked = 1;
```

比對規則：
- {若有 DBA：} DBA 輸出的 ORM 模型名稱是否符合 arch_contracts 中的 ENTITY_CLASS / MODEL_CLASS
- SE 輸出的 Service/DTO/Module 名稱是否符合 arch_contracts 中的對應契約

**若有衝突：**
```
⚠️  一致性驗證發現衝突：

| 來源 | 預期（arch_contracts）| 實際產出 | 衝突 |
|------|---------------------|---------|------|
| {Agent} | {expected} | {actual} | 名稱不符 |

請選擇：
1. 自動修正（要求 DBA/SE 重新產出符合契約的版本）
2. 忽略繼續（不建議）
3. 中止，手動處理
```

**若無衝突：** 直接繼續。

### 步驟 5.5：★ 編譯/安裝驗證（第一輪）

DBA + SE 寫完所有檔案後，依 {{build_tool}} 執行驗證：

```
{若 build_tool = maven：}    mvn compile -q 2>&1
{若 build_tool = gradle：}   ./gradlew compileJava 2>&1
{若 build_tool = npm：}      npm install && npm run build 2>&1
{若 build_tool = pip：}      pip install -r requirements.txt 2>&1（或 pip install -e .）
{若 build_tool = dotnet：}   dotnet build 2>&1
{若 build_tool = none：}     跳過編譯驗證（如 PowerShell 腳本）
```

**專案根目錄 `{project_root}`** = 使用者的工作目錄 + slug。
若使用者未指定，預設在當前工作目錄下以 slug 為名建立。

#### 若驗證成功：
```
✅ 第一輪編譯/安裝驗證通過
```
繼續步驟 6。

#### 若驗證失敗：
從輸出提取錯誤訊息，spawn SE/DBA 修正：

```
你是 {SE|DBA} Agent，以下是編譯/安裝錯誤，請修正對應的檔案：

{錯誤輸出}

請使用 Edit 工具直接修正對應的檔案。
修正完回覆一行摘要。
```

修正後重新驗證，最多重試 2 次。
仍失敗則暫停，顯示錯誤讓使用者手動處理。

### 步驟 6：準備 PG + Frontend PG

```sql
-- 取得 Service/Module 清單（用於 per-service/module chunking）
{若 architecture_style = layered 或 microservices：}
SELECT identifier, definition FROM arch_contracts
WHERE task_id = {task_id} AND contract_type = 'SERVICE_INTERFACE' AND is_locked = 1;

{若 architecture_style = modular：}
SELECT identifier, definition FROM arch_contracts
WHERE task_id = {task_id} AND contract_type = 'MODULE_INTERFACE' AND is_locked = 1;

{若 architecture_style = script-collection：}
SELECT identifier, definition FROM arch_contracts
WHERE task_id = {task_id} AND contract_type IN ('FUNCTION_GROUP', 'SCRIPT_FILE') AND is_locked = 1;

-- Backend PG 錯誤學習
SELECT error_code, error_pattern, prevention, occurrence_count
FROM error_library WHERE agent_type = 'BACKEND_PG' AND occurrence_count > 0
ORDER BY occurrence_count DESC LIMIT 10;

-- Frontend PG 錯誤學習（若 "FRONTEND_PG" in required_agents）
SELECT error_code, error_pattern, prevention, occurrence_count
FROM error_library WHERE agent_type = 'FRONTEND_PG' AND occurrence_count > 0
ORDER BY occurrence_count DESC LIMIT 10;
```

### 步驟 7：第二輪 — PG（Per-Service/Module Chunking）

依 {{architecture_style}} 決定 chunk 拆分方式：
- **layered / microservices**：每個 SERVICE_INTERFACE 為一個 chunk
- **modular**：每個 MODULE_INTERFACE 為一個 chunk
- **script-collection**：每個 FUNCTION_GROUP / SCRIPT_FILE 為一個 chunk

對所有 chunk **一次平行 spawn PG subagent**（在單一訊息中同時發出全部 PG 的 `Agent` 呼叫，以 Agent Teams 並行執行，取代逐一序列）：

- 所有 PG **共用同一專案目錄**（不使用 git worktree），各自負責不重疊的 service/module 檔案
  —— chunk 依 arch_contracts 的介面拆分，天生不重疊，故平行寫檔衝突風險低
- 每個 PG 的 `chunk_id` 於 spawn 時一併指定（= 該 service/module 在 chunk_list 的序號）
- 共用檔案（pom.xml / package.json 等依賴）**不由各 PG 修改**，改由 Orchestrator 於本步驟結束後統一整併（見下方 additional_dependencies 處理）
- **若 Agent Teams 環境變數未啟用 → 自動退回逐一序列 spawn**（結果相同，僅速度較慢）

```
平行 spawn（全部同時，不等待前一個完成）：
for each service/module in chunk_list:
    chunk_id = 該 service/module 於 chunk_list 的序號
```

#### PG subagent Prompt（每次一個 Service/Module）：

```
你是 Backend PG Agent（後端程式設計師），負責實作 {{architecture_style}} 的業務邏輯。
本次任務範圍：僅實作 {chunk_name}（單一 Service/模組，避免 Token 過長）。

## 過去 Backend PG 的常見錯誤
{error_library 清單}

## 你的輸入

請讀取：
- .spec/{slug}/arch.md（此 Service/模組的介面定義）
- {若有 DBA：} .spec/{slug}/db.md（相關資料表結構和索引策略）
- SE 產生的骨架程式碼（此 Service/模組相關的檔案）
- {若有 DBA：} DBA 產生的 ORM 模型

## ★ 架構契約

本次 chunk 的介面定義：
{arch_contracts WHERE identifier LIKE '{chunk_name}%' 的 METHOD_SIGNATURE 清單}

{若有 DBA：}
相關 Entity/Model：
{arch_contracts ENTITY_CLASS / MODEL_CLASS 清單}

相關 Repository/DAO：
{arch_contracts REPOSITORY_CLASS 清單}

全部鎖定契約：
{arch_contracts 全部鎖定項目}

## 技術環境

- 主要語言：{{primary_language}}
- 框架：{{framework}}
- 資料庫：{{database_type}}（若 database_needed=false 則「無」）
- 測試框架：{{testing_framework}}
- 架構風格：{{architecture_style}}

## 你的任務

### 任務 A：實作業務邏輯

填充 SE 留下的所有 TODO placeholder：

{若 framework = spring-boot：}
- 實作 {chunk_name}Impl，每個寫入方法加 @Transactional
- 使用 JPA Repository 方法，不直接寫 SQL
- 回傳 DTO，使用自訂例外類別

{若 framework = fastapi：}
- 實作 {chunk_name} Service 方法
- 使用 SQLAlchemy Session（寫入操作在 transaction 內）
- 回傳 Pydantic Schema

{若 framework = express：}
- 實作 {chunk_name} Service 方法
- 使用 Prisma Client 或 Repository（寫入操作在 transaction 內）
- 回傳 DTO

{若 framework = aspnet：}
- 實作 {chunk_name} Service 方法
- 使用 EF Core（寫入操作在 transaction 內）
- 回傳 DTO

{若 architecture_style = script-collection：}
- 實作所有工具函數
- 處理輸入驗證和錯誤

{通用邏輯：}
- 驗證業務規則
- 處理資料存取（若有資料庫）
- 回傳正確格式

### 任務 B：補充資料存取層（若有資料庫）

{若 framework = spring-boot：}
- 使用 Spring Data JPA 命名規則（findBy...）
- 複雜查詢用 @Query（JPQL，不用 native SQL）
- 分頁回傳 Page<T>

{若 framework = fastapi：}
- 使用 SQLAlchemy 查詢 API
- 複雜查詢使用 query builder

{若 framework = express：}
- 使用 Prisma 查詢 API
- 複雜查詢使用 raw query 或 query builder

{若 framework = aspnet：}
- 使用 EF Core LINQ 查詢
- 複雜查詢使用 raw SQL 或 stored procedure

### 任務 C：撰寫測試

{若 testing_framework = junit：} JUnit 5 + Mockito
{若 testing_framework = pytest：} pytest + pytest-mock
{若 testing_framework = jest：} Jest + mock functions
{若 testing_framework = pester：} Pester
{若 testing_framework = xunit：} xUnit + Moq
{若 testing_framework = none：} 跳過測試（在回報中標注）

每個 Service/模組方法至少一個測試。

## 自我審查清單（全部通過才輸出完成）

- [ ] 所有寫入操作有交易管理（@Transactional / session.commit() / prisma.$transaction / SaveChangesAsync 等）
- [ ] 沒有硬編碼的設定值（使用環境變數或設定檔）
- [ ] 沒有遺漏的 TODO 或空白方法體
- [ ] 錯誤處理完整（沒有空的 catch/except 塊）
- [ ] 每個函數/方法至少有一個測試（若 testing_framework != none）
- [ ] 沒有直接寫 raw SQL（使用 ORM/Repository 方法）

## 輸出方式（使用 Write 工具寫檔案，不回傳 JSON）

請使用 Write 工具依序寫入所有實作檔案和測試檔案到專案對應路徑。

若有 additional_dependencies，一併列出（格式依 build_tool：groupId:artifactId:version / package@version / package==version）。

寫完所有檔案後，回覆一行摘要即可，格式：
「PG 完成 {chunk_name}：{N} 個方法，{M} 個測試，self_review={passed/failed}，額外依賴=[...]」
```

**所有 chunks 完成後 batch INSERT 到 MySQL（單次 MCP 呼叫）：**
```sql
INSERT INTO spec_artifacts (task_id, artifact_type, content, version, status, created_by, chunk_id)
VALUES
  ({task_id}, 'BACKEND_LOGIC', '{chunk_1 摘要 + 檔案路徑清單}', 1, 'DRAFT', 'BACKEND_PG', 1),
  ({task_id}, 'BACKEND_LOGIC', '{chunk_2 摘要 + 檔案路徑清單}', 1, 'DRAFT', 'BACKEND_PG', 2),
  ... ;
```

若有 `additional_dependencies`：讀取專案設定檔（pom.xml / package.json / requirements.txt / .csproj），附加新依賴，UPDATE 版本。

**Orchestrator 摘要（每個 chunk）：**
```
PG 完成 → chunk {chunk_id}/{total}：{chunk_name}，{method_count} 個方法，{test_count} 個測試
```

```
end for（所有 chunk 平行執行，全部完成後才繼續下一步）
```

### 步驟 8：第二輪 — Frontend PG（與 PG 可同時）

若 "FRONTEND_PG" not in required_agents 或 frontend_needed=false 或 `--backend-only`，跳過此步驟。

#### Frontend PG subagent Prompt：

```
你是 Frontend PG Agent（前端程式設計師），負責根據 API 規格產出前端頁面和 API 呼叫邏輯。

## 重要：你的資訊來源只有 SPEC，不依賴 Backend PG 的產出

## 過去 Frontend PG 的常見錯誤
{error_library 清單}

## 你的輸入

API 合約（SPEC 完整內容）：
---
{SPEC content}
---

UI 需求（FRD 畫面相關段落）：
---
{FRD content}
---

錯誤回應格式（SE Error Handler）：
---
{從 CODE_SKELETON 提取 Error Handler 的 content}
---

Response DTO/Schema 欄位清單：
{arch_contracts WHERE contract_type='DTO_CLASS'}

前端技術棧：{{frontend_tech}}

## API 合約遵守規則（最重要）

- AJAX URL 必須與 SPEC 的 path 完全一致（包含大小寫）
- HTTP Method 必須與 SPEC 一致（GET/POST/PUT/DELETE）
- Request 欄位名必須與 SPEC requestBody schema 一致
- Response 欄位名必須與 SPEC response schema 一致
- 錯誤處理依 Error Handler 定義的格式
- 分頁格式依 SPEC 定義（不自行假設）

## 你的任務

1. 根據 FRD 的畫面需求，列出需要產出的頁面清單
2. 對每個頁面：
   a. 產出頁面模板（依 {{frontend_tech}}：.jsx / .vue / .tsx / .jsp 等）
   b. 產出 API 呼叫邏輯
   c. 產出表單驗證
   d. 產出錯誤處理

## 輸出方式（使用 Write 工具寫檔案，不回傳 JSON）

請使用 Write 工具依序寫入所有前端檔案到專案對應路徑：

{若 frontend_tech = react：} src/components/ 和 src/pages/ 和 src/api/
{若 frontend_tech = vue：} src/views/ 和 src/components/ 和 src/api/
{若 frontend_tech = angular：} src/app/ 對應模組路徑
{若 frontend_tech = jsp：} src/main/webapp/WEB-INF/views/ 和 src/main/webapp/static/

寫完所有檔案後，回覆一行摘要即可，格式：
「Frontend PG 完成：{N} 個頁面，{M} 個 API 呼叫，技術棧={{frontend_tech}}」
```

---

**Orchestrator 讀取 Frontend PG 摘要後，batch INSERT 到 MySQL（單次 MCP 呼叫）：**
```sql
INSERT INTO spec_artifacts (task_id, artifact_type, content, version, status, created_by)
VALUES
  ({task_id}, 'FRONTEND_CODE', '{前端檔案路徑清單 + API 呼叫摘要}', 1, 'DRAFT', 'FRONTEND_PG');
```

**Orchestrator 摘要：**
```
Frontend PG 完成 → {page_count} 個頁面，{api_call_count} 個 API 呼叫
```

### 步驟 8.5：★ 編譯 + 測試驗證（第二輪）

所有 PG（+ Frontend PG）完成後，依 {{build_tool}} 執行驗證：

**編譯驗證：**
```
{若 build_tool = maven：}    cd {project_root} && mvn compile -q 2>&1
{若 build_tool = gradle：}   cd {project_root} && ./gradlew compileJava 2>&1
{若 build_tool = npm：}      cd {project_root} && npm run build 2>&1
{若 build_tool = pip：}      cd {project_root} && python -m py_compile {main_files} 2>&1
{若 build_tool = dotnet：}   cd {project_root} && dotnet build 2>&1
{若 build_tool = none：}     跳過編譯驗證
```

#### 若編譯成功，繼續跑測試：

```
{若 build_tool = maven：}    cd {project_root} && mvn test 2>&1
{若 build_tool = gradle：}   cd {project_root} && ./gradlew test 2>&1
{若 build_tool = npm：}      cd {project_root} && npm test 2>&1
{若 build_tool = pip：}      cd {project_root} && pytest 2>&1
{若 build_tool = dotnet：}   cd {project_root} && dotnet test 2>&1
{若 build_tool = none：}     跳過測試驗證
```

#### 編譯失敗處理：

從輸出提取錯誤，判斷屬於哪個 Service/Module 的問題，spawn 對應的 PG 修正：

```
你是 Backend PG Agent，以下是編譯錯誤，請修正對應的檔案：

{錯誤輸出}

請使用 Edit 工具直接修正對應的檔案。
修正完回覆一行摘要。
```

修正後重新驗證，最多重試 3 次。

#### 測試失敗處理：

- 若測試失敗數 ≤ 3：spawn PG 修正測試，修正後重新測試
- 若測試失敗數 > 3：記錄失敗清單，不阻塞（由 /team-review 處理）
- 編譯通過但測試失敗不會阻止進入 REVIEWING 階段

**Orchestrator 摘要：**
```
★ 編譯驗證：通過
★ 測試驗證：{全部通過 | N/M 通過，K 個失敗（已記錄）}
```

### 步驟 8.7：★ QA 獨立驗證（條件：`"QA" in required_agents` 且 testing_framework != none）

編譯通過後，spawn 一個**獨立的 QA Agent**，做「黑箱 / 整合」層級驗證——
不是重跑 PG 自己寫的單元測試，而是站在需求方角度，從 SPEC + FRD 設計 PG 可能沒覆蓋到的案例。
（若 `"QA" not in required_agents` 或 testing_framework=none → 跳過此步驟。）

#### QA subagent Prompt：

```
你是 QA Agent（測試工程師），負責獨立驗證開發成果是否真正滿足需求。
你「不信任」PG 自己寫的測試，要從需求角度設計 PG 可能沒覆蓋到的案例。

## 過去 QA 任務的常見錯誤
{error_library WHERE agent_type='QA' 清單，無則略}

## 你的輸入

功能需求（驗收條件基準）：
---
{Read .spec/{slug}/frd.md 的功能需求清單 + 驗收條件}
---

API 規格（合約基準）：
---
{Read .spec/{slug}/spec.md}
---

已實作程式碼：
{Read .spec/{slug}/src/ 下所有原始碼}

## 技術環境
- 語言：{{primary_language}}
- 框架：{{framework}}
- 測試框架：{{testing_framework}}
- 資料庫：{{database_type}}

## 測試設計原則（Arrange-Act-Assert）
- 針對 FRD 每一條「驗收條件」設計對應測試（可追溯 FR-xxx）
- 每個 API 至少涵蓋：正常路徑、邊界值、錯誤/例外路徑、權限/驗證失敗
- 測「行為」而非實作細節；測試需快速、隔離、可重複
- 整合 / 持久化測試優先用真實依賴（container），不只靠 mock：
  - Java/Spring → @SpringBootTest + MockMvc；持久層用 @DataJpaTest + Testcontainers
  - Python/FastAPI → pytest + TestClient + testcontainers
  - TypeScript → jest + supertest
  - 其他 → 依框架慣例
- 覆蓋率目標：整體（單元 + 整合）≥ 80%（若工具可量測，如 JaCoCo）
- 使用可讀性斷言（AssertJ assertThat / jsonPath 驗證 JSON 回應）

## 你的任務
A. 依上述原則補寫「整合 / 端對端 / 邊界」測試（寫入專案測試目錄）
B. 執行完整測試套件，收集結果與（若可）覆蓋率
C. 對照 FRD 驗收條件，逐條標記「已驗證通過 / 未通過 / 未覆蓋」

## 輸出方式（使用 Write 工具寫檔）
1. 測試檔案 → 寫入專案測試目錄
2. `.spec/{slug}/qa_report.md`，內容：
   - FRD 驗收條件對照表（FR-xxx | 測試案例 | 結果）
   - 測試統計（新增 N 個測試，通過 M，失敗 K）
   - 覆蓋率（若有）
   - 未覆蓋 / 有疑慮的項目清單

寫完後回覆一行摘要：
「QA 完成：新增 {N} 個測試，通過 {M}/{總數}，覆蓋率 {X}%，{K} 個驗收條件未通過，報告見 .spec/{slug}/qa_report.md」
```

**Orchestrator 讀取 qa_report.md 後，batch INSERT 到 MySQL（1 次 MCP 呼叫）：**
```sql
INSERT INTO spec_artifacts (task_id, artifact_type, content, version, status, created_by)
VALUES ({task_id}, 'QA_REPORT', '{qa_report 摘要 + 對照表}', 1, 'DRAFT', 'QA');
```

#### 處理：
- 全部通過 → 繼續步驟 9
- 有失敗 / 驗收條件未通過 → **記錄，不阻塞**（交由 /team-review 的 SE/Manager 判斷是否退回）
  - 失敗數 ≤ 3：可 spawn PG 修正後重跑 QA（最多 1 次）
  - 失敗數 > 3：記錄清單，直接進 REVIEWING

**Orchestrator 摘要：**
```
★ QA 獨立驗證：新增 {N} 測試，通過 {M}/{總數}，{K} 條驗收條件未通過（已記錄）
```

### 步驟 9：產出操作說明文件（⚠️ 不可跳過）

編譯通過後，spawn Documentation Agent 產出 `README.md`：

```
你是 Documentation Agent（技術文件撰寫者），負責為專案產出操作說明文件。

## 你的輸入

請讀取以下檔案：
1. .spec/{slug}/frd.md — 功能需求
2. .spec/{slug}/spec.md — API / 介面規格（前 100 行取得端點/介面清單）
3. {若有 DBA：} .spec/{slug}/db.sql — DDL（取得資料表和種子資料）
4. 專案設定檔（pom.xml / package.json / requirements.txt / .csproj / 無）
5. {若有設定檔：} 應用程式設定（application.yml / .env / appsettings.json 等）

## 技術環境

- 專案類型：{{project_type}}
- 主要語言：{{primary_language}}
- 框架：{{framework}}
- 建置工具：{{build_tool}}
- 資料庫：{{database_type}}（若無則省略資料庫章節）
- 前端：{{frontend_tech}}（若無則省略前端章節）

## 輸出

使用 Write 工具寫入 {project_root}/README.md，內容結構依 project_type 調整：

{若 project_type = web-app 或 api-service：}
1. 專案簡介 — 系統說明 + 技術棧一覽
2. 系統需求 — 語言版本 / 建置工具版本 / 資料庫版本
3. 快速開始 — 取得原始碼 → {建立資料庫（若有）} → 修改設定 → 編譯啟動 → 驗證
4. API 總覽 — 按模組分類的端點表格（Method | Path | 說明 | 權限）
5. {認證與授權（若有）}
6. {資料庫章節（若有）— 資料表清單 + 預設種子資料}
7. 專案結構 — 目錄樹 + 分層架構說明
8. 設定說明 — 關鍵設定項對照表
9. 常見問題（FAQ）

{若 project_type = cli-tool：}
1. 工具簡介
2. 安裝方式
3. 使用方式（含所有指令和參數說明）
4. 設定檔說明（若有）
5. 範例
6. 專案結構

{若 project_type = library：}
1. Library 簡介
2. 安裝方式
3. API 文件（公開介面）
4. 使用範例
5. 專案結構

## 限制
- 全文使用繁體中文
- 簡潔實用
- API 範例用 curl（若為 web-app / api-service）
- CLI 範例用命令列（若為 cli-tool）
```

**Orchestrator 摘要：**
```
📖 操作說明文件：README.md 已產出
```

### 步驟 10：更新任務狀態

```sql
UPDATE tasks SET status = 'REVIEWING' WHERE id = {task_id};

INSERT INTO iteration_log (task_id, from_status, to_status, triggered_by, note)
VALUES ({task_id}, 'DEVELOPING', 'REVIEWING', 'SYSTEM',
  '{DBA（若有）} + SE 完成，PG {total_chunks} 個 chunks 完成{，Frontend PG 完成（若有）}，README.md 已產出');
```

### 步驟 11：顯示最終摘要

```
✅ 開發完成！

📋 任務：{slug}（task_id={task_id}）
🔧 技術棧：{{primary_language}} + {{framework}}
🏗️  架構風格：{{architecture_style}}

第一輪（{DBA +} SE {並行 | 僅 SE}）：
  {若有 DBA：}
    🗄️  DBA — {table_count} 個資料表 + DDL + {model_count} 個 ORM 模型
  ⚙️  SE  — {se_file_count} 個骨架檔案
  🔍 一致性驗證：通過

第二輪（PG {+ Frontend PG} 並行）：
  ☕ PG — {total_chunks} 個 chunks
     {chunk 1：{name} — {N} 個方法，{M} 個測試}
     {chunk 2：{name} — {N} 個方法，{M} 個測試}
  {若有 Frontend PG：}
    🖥️  Frontend PG — {page_count} 個頁面，{api_call_count} 個 API 呼叫

驗證結果：
  {驗證指令} — {通過 | 失敗}
  {測試指令} — {全部通過 | N/M 通過 | 跳過}
  {若有 QA：🧪 QA 獨立驗證 — 新增 {N} 測試，通過 {M}/{總數}，{K} 條驗收未通過}

後續可使用：
  • /team-review  — SE +{若有 SECURITY： 資安 +} DBA + Manager 多層審查
```

---

## 邊界情況

- **arch_contracts 未鎖定**：停止，提示先完成 `/team-design`
- **一致性驗證失敗**：暫停，提供三個選項（自動修正/忽略/中止）
- **PG 某個 chunk 未成功寫入檔案**：重新 spawn 該 chunk（最多 2 次），不影響其他 chunk
- **PG self_review 未通過**：記錄摘要中的 self_review 備註，繼續（由 /team-review 處理）
- **不需要 DBA**：跳過 DBA spawn，步驟 4 只 INSERT SE 產出
- **不需要 Frontend PG**：跳過步驟 8
- **build_tool = none**：跳過步驟 5.5 和 8.5 的編譯/測試驗證
- **Agent Teams 環境變數未設定**：DBA 和 SE 改為依序執行（非並行），顯示提示
- **additional_dependencies 衝突**：若依賴已存在於設定檔，跳過不重複加入
- **architecture_style = script-collection**：chunk 拆分以 FUNCTION_GROUP 或 SCRIPT_FILE 為單位
- **database_type = mongodb**：DBA 產出 Collection 定義而非 DDL，ORM 改為 Mongoose Schema 或 ODM
