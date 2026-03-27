# Step 4：Orchestrator Skill 設計

## 目標

定義六個 Skill 的完整流程、subagent 呼叫方式、審查迴圈邏輯，以及各 Skill 之間的銜接方式。
本設計為通用多技術棧架構（V2），透過 Project Profile 動態決定技術環境和 Agent 組隊。

---

## Token 管理原則

### 各角色的 Context 隔離

```
Orchestrator（Claude Code 對話）
    │
    ├─ spawn PM subagent   → 【獨立 context window，不共用】
    ├─ spawn SA subagent   → 【獨立 context window，不共用】
    ├─ spawn DBA subagent  → 【獨立 context window，不共用】
    ├─ spawn SE subagent   → 【獨立 context window，不共用】
    ├─ spawn PG subagent   → 【獨立 context window，不共用】
    └─ spawn Frontend PG   → 【獨立 context window，不共用】

每個 subagent 有自己的 token 預算，互不影響。
唯一需要管理的是 Orchestrator 本身的 context 累積。
```

### .spec/ 暫存 + MySQL 持久化（效能優化）

**Agent 用 Write 工具寫 .spec/ 本地檔案（0 秒），Orchestrator 讀取後 batch INSERT 到 MySQL（1 次 MCP 呼叫）。**

```
❌ 舊方式（慢）：Agent 回傳 JSON → Orchestrator 逐筆 INSERT（20+ 次 MCP 呼叫 → 60 秒+）
✅ 新方式（快）：Agent Write .spec/ → Orchestrator Read → 1 次 batch INSERT（~3 秒）
```

各 Agent 的 .spec/ 寫入對照：
| Agent | 寫入的 .spec/ 檔案 |
|-------|-------------------|
| PM | .spec/{slug}/frd.md + profile.json |
| SA | .spec/{slug}/spec.md + arch.md + contracts.json |
| DBA | .spec/{slug}/db.md + db.sql + ORM 模型檔（若需要）|
| SE | 專案骨架 + .spec/{slug}/files.md |
| Backend PG | 業務邏輯 + 測試 |
| Frontend PG | 前端頁面（若需要）|

### Orchestrator 摘要原則（核心規則）

**subagent 的完整輸出存在 .spec/ 本地檔案 + MySQL，Orchestrator 對話只保留一行摘要。**

```
❌ 錯誤：把完整內容留在對話
  「PM 產出：# 功能需求文件\n## 摘要\n這是一個員工請假管理... （5000 字）」

✅ 正確：只保留摘要
  「PM 完成，FRD + Profile 已存入 MySQL artifact_id=5，共 8 個功能需求，Manager APPROVED」
```

摘要格式（固定一行）：
```
{角色} 完成 → artifact_id={N}，{關鍵數字}，{決定結果}
```

範例：
```
PM 完成 → artifact_id=3,4，8 個功能需求，Profile: python+fastapi+postgres，Manager APPROVED（第 1 輪）
SA 完成 → artifact_id=5,6，12 個 API endpoint，3 個 Model，Manager APPROVED
DBA 完成 → artifact_id=7,8，4 個資料表，PostgreSQL 語法，arch_contracts 已鎖定
SE 完成 → artifact_id=9，7 個檔案，requirements.txt 含 psycopg2
Backend PG 完成 → artifact_id=10（chunk 1/2 LeaveService）, 11（chunk 2/2 ApprovalService）
Frontend PG 完成 → artifact_id=12，3 個頁面，5 個 API 呼叫
SE Review 完成 → verdict=APPROVED，API 合約驗證通過，0 個 CRITICAL
Manager Final 完成 → verdict=APPROVED，tasks.status=DONE
```

### 推薦使用方式：每個 Skill 新開 Session

```
Session 1：執行 /team-start → 結束
Session 2：執行 /team-design → 從 MySQL 讀，接續工作
Session 3：執行 /team-build  → 從 MySQL 讀，接續工作
Session 4：執行 /team-review → 從 MySQL 讀，接續工作
```

或使用 `/team-run` 一鍵到底：
```
Session 1：執行 /team-start → 結束
Session 2：執行 /team-run   → 自動接續 design → build → review → Notion 同步
```

**MySQL 是唯一記憶體，Session 之間零依賴。**
每個 Session 開始時只需要知道 task_id 或 slug，其餘從 MySQL 查詢。

### 各方式適用情境

| 方式 | 適用情境 | Context 用量 |
|------|---------|-------------|
| 每個 Skill 新 Session（推薦）| 正式開發流程 | 極低（每次只有當前 Skill 的摘要）|
| /team-run 一鍵到底 | 需求明確、中小型專案 | 中（design+build+review 摘要累積）|
| 同一 Session 跑完所有 Skill | 快速測試 / 小型需求 | 低（摘要模式下幾千 token）|
| 不管（直接跑）| 驗證 Prompt 品質 | 1M context 保底，一般不會爆 |

---

## 核心概念：Skill 本身就是 Orchestrator

```
Python 狀態機（已棄用）        Claude Code Skill（最終方案）
─────────────────────         ─────────────────────────
orchestrator.py               /team-start 的執行步驟
  state = PM_ANALYZING   ←→   當前在「步驟 2：spawn PM subagent」
  _transition()          ←→   步驟完成後繼續下一步
  error_recovery         ←→   審查被拒絕時重新 spawn subagent
```

每個 Skill 是一段 Claude Code 的**對話指令稿**：
- Claude Code 對話本身 = Orchestrator
- `Agent` 工具 = spawn subagent
- `.spec/` 目錄 = 任務狀態 + Agent 間通訊

---

## Skill 1：`/team-start`

### 觸發方式

```
/team-start "建立員工請假管理系統，支援請假申請、主管審批、假期餘額查詢"
/team-start --spec path/to/SPEC.md
```

兩種模式：
- **簡單模式**：直接傳入需求描述，PM 自動決定技術棧（未指定則預設 Java + Spring Boot + MySQL）
- **SPEC 模式**：傳入 SPEC 檔案路徑，PM 讀取檔案解析需求和技術棧

### 完整流程

```
步驟 1：解析輸入
  ├─ 若有 --spec：讀取 SPEC 檔案內容作為需求來源
  ├─ 否則：使用使用者的需求描述
  └─ 產生 slug（中文翻英文 kebab-case）

步驟 2：建立 .spec/{slug}/ 目錄
  └─ 建立目錄結構（Bash mkdir -p）

步驟 3：寫入 MySQL 初始記錄
  ├─ INSERT tasks（含空 project_profile）
  └─ INSERT iteration_log（IDLE → REQUIREMENTS）

步驟 4：查詢 error_library（PM 錯誤學習）
  └─ SELECT error_code, error_pattern, prevention FROM error_library WHERE agent_type='PM'

步驟 5：spawn PM subagent
  輸入：需求描述 或 SPEC 檔案內容 + 錯誤學習記錄
  預期產出：
    - .spec/{slug}/profile.json（Project Profile — 技術棧決策）
    - .spec/{slug}/frd.md（功能需求文件）
  審查輪次計數：pm_round = 1

步驟 6：Orchestrator 讀取 .spec/ 檔案，batch INSERT 到 MySQL
  ├─ Read profile.json → UPDATE tasks.project_profile
  └─ Read frd.md → INSERT spec_artifacts（FRD）

步驟 7：讀取 frd.md + profile.json 準備 Manager 審查

步驟 8：spawn Manager subagent（需求 + Profile 審查）
  輸入：frd.md + profile.json
  審查類型：REQUIREMENTS + PROFILE
  結果處理：
    ├─ APPROVED → 繼續步驟 9
    └─ REQUEST_CHANGES（pm_round ≤ 2）→ 回步驟 5，帶入審查意見
    └─ REQUEST_CHANGES（pm_round > 2）→ 暫停，請使用者介入

步驟 9：更新 MySQL 狀態
  ├─ UPDATE spec_artifacts SET status='APPROVED'
  ├─ UPDATE tasks SET status='SA_DESIGNING'
  └─ INSERT iteration_log（REQUIREMENTS → SA_DESIGNING）

步驟 10：顯示最終摘要
  包含：slug、task_id、技術棧、資料庫、前端、架構風格、Agent 組隊、FRD 統計
  告知使用者可執行 /team-design 或 /team-run
```

### subagent Prompt 結構（PM）

```
你是 PM Agent（專案經理），負責將業務需求轉化為功能需求文件（FRD）並決定技術棧配置。

{若有錯誤學習記錄：}
## 過去 PM 任務的常見錯誤（請特別注意避免）
1. 【發生 N 次】{error_pattern} → 預防：{prevention}

{若有審查意見：}
## Manager 的修改要求
{Manager 的 REQUEST_CHANGES 內容}

## 你的輸入

{若為 SPEC 檔案模式：}
SPEC 檔案內容（請完整閱讀並分析）：
---
{SPEC 檔案的完整內容}
---

{若為需求描述模式：}
需求描述：
---
{使用者的需求描述}
---

## 你的任務

### 任務 A：分析需求
{若有 SPEC 檔案：讀取並分析 SPEC 檔案，提取所有功能需求}
{若為需求描述：分析使用者的需求描述，識別所有功能點}

### 任務 B：產出 Project Profile
根據分析結果，決定技術棧配置，用 Write 工具寫入 .spec/{slug}/profile.json：

判斷邏輯：
- 若 SPEC 中明確指定技術棧 → 直接使用
- 若需求描述提到資料庫 → database.needed = true
- 若需求是 CLI 工具 → project_type = "cli-tool", database.needed = false, frontend.needed = false
- 若需求是 Web 應用且需要畫面 → frontend.needed = true
- 若需求提到特定語言或框架 → 直接使用
- ★ 若未指定語言 → 預設 Java 17 + Spring Boot + Maven + MySQL
- required_agents 根據以上決定動態產出

合理組合參考（禁止不相容的組合）：
  java + spring-boot + maven/gradle + mysql/postgresql/mssql/oracle
  python + fastapi + pip + postgresql/mysql/mongodb
  typescript + express + npm + postgresql/mysql/mongodb
  typescript + nextjs + npm + postgresql/mysql
  powershell + none + none + none
  csharp + none + dotnet + mssql/postgresql
  go + none + none + postgresql/mysql

profile.json 格式：
{
  "project_type": "web-app | cli-tool | library | api-service | desktop-app",
  "primary_language": "java | python | typescript | powershell | csharp | go",
  "framework": "spring-boot | fastapi | express | nextjs | none",
  "database": { "needed": true, "type": "mysql | postgres | mssql | oracle | none" },
  "frontend": { "needed": true, "tech": "react | vue | angular | jsp | none" },
  "build_tool": "maven | gradle | npm | pip | dotnet | none",
  "architecture_style": "layered | modular | script-collection | microservices",
  "testing_framework": "junit | pytest | jest | pester | none",
  "required_agents": ["PM", "SA", "SE", "DBA", "PG", "FRONTEND_PG"]
}

### 任務 C：產出 FRD
分析需求，產出 FRD，用 Write 工具寫入 .spec/{slug}/frd.md。

格式嚴格遵照：
1. 識別所有功能需求（每項至少 2 個可測試的驗收條件）
2. 識別非功能需求
3. 明確標注範圍外的項目
4. 列出分析時的假設條件
5. 若有任何需求不清楚，在「假設條件」區塊列出你的假設，不要中斷流程

完成後回覆：「FRD 已寫入 .spec/{slug}/frd.md，共 {N} 個功能需求。Profile 已寫入 profile.json。」
```

### subagent Prompt 結構（Manager 需求審查）

```
你是 Manager Agent（IT 主管），負責審查 PM 的功能需求文件和 Project Profile。

## 待審查文件

### FRD（功能需求文件）
{frd.md 的完整內容}

### Project Profile（技術棧配置）
{profile.json 的完整內容}

## 審查重點

### FRD 審查
1. 業務目標是否清楚（能回答「這解決了什麼問題？」）
2. 需求範圍是否合理（不過大也不過小）
3. 每個功能需求是否有可測試的驗收條件
4. 是否有明顯遺漏的重要功能

### Profile 審查
1. project_type 是否與需求匹配（例如：有畫面需求卻選了 cli-tool）
2. primary_language 和 framework 的搭配是否合理（禁止 python + spring-boot 等不相容組合）
3. database.needed 是否正確（有資料持久化需求卻設為 false？）
4. frontend.needed 是否正確（有畫面需求卻設為 false？）
5. required_agents 是否完整（有資料庫卻缺少 DBA？有前端卻缺少 FRONTEND_PG？）
6. architecture_style 是否適合 project_type

## 輸出格式

輸出合法 JSON：
{
  "decision": "APPROVED | REQUEST_CHANGES",
  "reason": "string",
  "profile_issues": ["string（Profile 相關問題，若有）"],
  "required_changes": ["string"],
  "risk_notes": ["string"]
}
```

---

## Skill 2：`/team-design`

### 觸發方式
```
/team-design              ← 自動讀取最新的 SA_DESIGNING 任務
/team-design {slug}       ← 指定任務
```

### 前置條件檢查
- `tasks.status = 'SA_DESIGNING'`
- `spec_artifacts WHERE artifact_type='FRD' AND status='APPROVED'` 存在
- `.spec/{slug}/profile.json` 存在

### Orchestrator 解構 Profile 為模板變數

從 `tasks.project_profile` JSON 解構以下變數（用於注入 SA/Manager Prompt）：

```
{{project_type}}        ← project_profile.project_type
{{primary_language}}    ← project_profile.primary_language
{{framework}}           ← project_profile.framework
{{database_needed}}     ← project_profile.database.needed
{{database_type}}       ← project_profile.database.type
{{frontend_needed}}     ← project_profile.frontend.needed
{{frontend_tech}}       ← project_profile.frontend.tech
{{build_tool}}          ← project_profile.build_tool
{{architecture_style}}  ← project_profile.architecture_style
{{testing_framework}}   ← project_profile.testing_framework
{{required_agents}}     ← project_profile.required_agents
```

### 完整流程

```
步驟 1：查詢錯誤學習庫（SA）
  SELECT error_code, error_pattern, prevention FROM error_library WHERE agent_type='SA'

步驟 2：spawn SA subagent
  輸入：frd.md + profile.json + 模板變數注入
  注入技術環境變數：{{primary_language}}, {{framework}}, {{architecture_style}}, {{database}}
  預期產出：spec.md + arch.md + contracts.json
  審查輪次計數：sa_round = 1

步驟 3：讀取 .spec/ 檔案，batch INSERT 到 MySQL
  ├─ INSERT spec_artifacts（SPEC + ARCH）
  └─ INSERT arch_contracts（從 contracts.json 解析）

步驟 4：讀取 spec.md + arch.md 準備 Manager 審查

步驟 5：spawn Manager subagent（架構審查）
  輸入：spec.md + arch.md + FRD 摘要
  審查類型：DESIGN
  結果處理：
    ├─ APPROVED → 繼續步驟 6
    └─ REQUEST_CHANGES（sa_round ≤ 2）→ 回步驟 2
    └─ REQUEST_CHANGES（sa_round > 2）→ 暫停，請使用者介入

步驟 6：★ 鎖定 arch_contracts
  UPDATE arch_contracts SET is_locked=1 WHERE task_id=?

步驟 7：更新 MySQL 狀態
  ├─ UPDATE spec_artifacts SET status='APPROVED'
  ├─ UPDATE tasks SET status='DEVELOPING'
  └─ INSERT iteration_log（SA_DESIGNING → DEVELOPING）

步驟 8：顯示最終摘要，告知使用者可執行 /team-build 或 /team-run
```

### SA Prompt 的模板化注入

SA Prompt 使用以下模板變數（從 profile.json 解構）：
```
- {{primary_language}} → 決定命名慣例和語言特性
- {{framework}} → 決定分層結構和設計模式
- {{architecture_style}} → 決定模組劃分方式
- {{database.type}} → 決定資料存取層設計
- {{frontend.tech}} → 決定 API Response 格式
```

根據 architecture_style 選擇設計模式：
```
layered   → Controller/Router → Service → Repository/DAO → Model/Entity
modular   → 按功能模組分割，每個模組有公開介面
script-collection → 主程式 + 工具函數檔案，無分層
microservices → 按領域拆分獨立服務
```

根據 primary_language 決定命名慣例：
```
Java      → PascalCase 類別，camelCase 方法
Python    → snake_case 模組和函數，PascalCase 類別
TypeScript → PascalCase 類別，camelCase 函數
C#        → PascalCase 類別和方法
Go        → PascalCase 公開，camelCase 私有
PowerShell → Verb-Noun cmdlet 命名
```

SA 產出 contracts.json 的 contract_type 依技術棧調整：
```
OOP 語言：ENTITY_CLASS, REPOSITORY_CLASS, SERVICE_INTERFACE, METHOD_SIGNATURE, DTO_CLASS, API_ENDPOINT
函式導向語言：MODULE_INTERFACE, FUNCTION_SIGNATURE, DATA_MODEL
通用：API_ENDPOINT（若有 API）
```

---

## Skill 3：`/team-build`

### 觸發方式
```
/team-build              ← 自動讀取最新的 DEVELOPING 任務
/team-build {slug}       ← 指定任務
/team-build --backend-only  ← 強制跳過前端
```

### 前置條件檢查
- `tasks.status = 'DEVELOPING'`
- `spec_artifacts WHERE artifact_type IN ('SPEC','ARCH') AND status='APPROVED'` 存在
- `arch_contracts WHERE is_locked=1` 存在
- `profile.json` 存在
- 確認 `CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1`（並行需要）

### 完整流程（動態組隊）

```
步驟 1：讀取 project_profile + arch_contracts
  從 tasks.project_profile 或 .spec/{slug}/profile.json 讀取
  解構所有模板變數

步驟 2：確認執行計畫（動態顯示）
  ─────────────────────────────────
  即將啟動 team-build：

  📋 任務：{slug}
  🔧 技術棧：{primary_language} + {framework}
  🗄️  資料庫：{database.type || "無"}
  🏗️  架構風格：{architecture_style}

  Agent 配置（根據 Profile 動態決定）：

  第一輪（並行）：
    {若 DBA in required_agents} 🗄️ DBA Agent — Schema 設計 + DDL + ORM 模型
    ⚙️ SE Agent — 專案設定檔 + 程式碼骨架

  第二輪（並行）：
    ☕ PG Agent — 業務邏輯實作（per-service/module chunks）
    {若 FRONTEND_PG in required_agents} 🖥️ Frontend PG — 前端頁面

  確認開始？[Y/n]
  ─────────────────────────────────

步驟 3：第一輪並行（Agent Teams）
  根據 required_agents 動態組隊：
  - 若含 DBA：spawn DBA Agent（讀取 project_profile.database）
  - 必定 spawn SE Agent（讀取 project_profile.primary_language + framework）
  - 兩者並行（若只有 SE 則只有 SE）

步驟 4：讀取 .spec/ 檔案，batch INSERT 到 MySQL

步驟 5：一致性驗證
  - 確認 DBA 的 ORM 模型名稱與 arch_contracts 的 ENTITY_CLASS 一致
  - 確認 SE 的骨架類別名稱與 arch_contracts 對應
  - 若不一致，要求修正

步驟 5.5：第一輪編譯/安裝驗證
  依 build_tool 選擇指令（mvn compile / npm install / pip install 等）
  失敗則 spawn SE/DBA 修正（最多 2 次）

步驟 6：準備 PG + Frontend PG
  從 arch_contracts 取得 Service/Module 清單
  查詢 error_library（Backend PG + Frontend PG）

步驟 7：Backend PG — Per-Service/Module Chunking
  for each service/module：
    spawn Backend PG subagent（一次一個 Service/模組）
    INSERT spec_artifacts（BACKEND_LOGIC, chunk_id=N）

步驟 8：Frontend PG（若 FRONTEND_PG in required_agents）
  與 Backend PG 同時執行（以 spec.md 作為共同合約）

步驟 9：★ Documentation Agent — 產出 README.md 操作說明
  不可跳過

步驟 10：第二輪編譯 + 測試驗證
  依 build_tool 選擇指令（mvn compile + mvn test / pytest / jest 等）

步驟 11：更新任務狀態 → REVIEWING

步驟 12：顯示摘要，告知使用者可執行 /team-review
```

### DBA + SE 並行的 Agent Team Prompt（模板化版本）

```
建立一個 Agent Team 來完成 {slug} 的 DB 設計和程式碼骨架，生成 {N} 個 Teammate：

{若 DBA in required_agents：}
【成員 0：DBA Agent】
- 角色：資料庫管理員
- 讀取：.spec/{slug}/spec.md + arch.md + profile.json
- 目標資料庫：{{database.type}}
- 任務：
  1. 設計 Schema → .spec/{slug}/db.md
  2. 產生 DDL 腳本（使用 {{database.type}} 正確語法）→ .spec/{slug}/db.sql
  3. 產生 ORM 模型檔（依框架決定）：
     - spring-boot → JPA Entity
     - fastapi → SQLAlchemy Model
     - express → Prisma Schema
     - aspnet → EF Core Entity
     - none → 只有 DDL
- 資料庫語法對照：
  - MySQL：VARCHAR, AUTO_INCREMENT, NOW()
  - PostgreSQL：VARCHAR, SERIAL / GENERATED ALWAYS AS IDENTITY, NOW()
  - MSSQL：NVARCHAR, IDENTITY(1,1), GETDATE()
  - Oracle：VARCHAR2, SEQUENCE+TRIGGER, SYSDATE

【成員 1：SE Agent】
{見下方}

{若 DBA 不在 required_agents（無資料庫）：}
【成員 0：SE Agent】
{見下方}

【SE Agent 定義】
- 角色：系統工程師
- 讀取：.spec/{slug}/spec.md + arch.md + profile.json
- 技術棧：{{primary_language}} + {{framework}}
- 任務：
  1. 產生專案設定檔（依 {{build_tool}}）：
     - maven → pom.xml
     - gradle → build.gradle(.kts)
     - npm → package.json
     - pip → requirements.txt / pyproject.toml
     - dotnet → .csproj
     - none → 無（如 PowerShell 腳本）
  2. 依 arch.md 的類別/模組清單，產生程式碼骨架：
     依 {{architecture_style}} 和 {{framework}}：
     - layered + spring-boot → Controller + Service Interface + DTO + GlobalExceptionHandler
     - layered + fastapi → Router + Service + Schema + Error Handler
     - layered + express → Controller + Service + DTO + Error Middleware
     - modular → 模組入口 + 公開介面
     - script-collection → 主程式 + 工具函數檔案（函數簽名 + TODO 方法體）
  3. 方法體全部留 TODO placeholder（不實作業務邏輯）
  4. 所有檔案有完整的 module/package 宣告

【任務依賴】
- DBA 和 SE 同時開始（互相獨立）
- 兩者均完成後，Lead 通知 Orchestrator 繼續 PG 階段
- 若只有 SE（無 DBA），SE 完成即可繼續
```

### Backend PG 的 Per-Service/Module Chunking

```
解析方式依 architecture_style：
- layered → 從 arch_contracts WHERE contract_type='SERVICE_INTERFACE' 取得 Service 清單
- modular → 從 arch_contracts WHERE contract_type='MODULE_INTERFACE' 取得模組清單
- script-collection → 從 arch.md 取得函數群組清單

for each service/module in list:
  spawn Backend PG subagent，注入：
    - 此 Service/模組的介面定義
    - 相關 Model/Entity（arch_contracts）
    - Repository/DAO 介面（CODE_SKELETON）
    - DB_DESIGN（相關欄位和索引，若有 DBA）
    - error_library WHERE agent_type='BACKEND_PG'
    - project_profile（技術環境）
  Backend PG 用 Write 工具寫入業務邏輯 + 測試
  → INSERT spec_artifacts（BACKEND_LOGIC, chunk_id=N）
```

### Frontend PG（若 FRONTEND_PG in required_agents）

```
與 Backend PG 同時執行（以 spec.md 作為共同合約）。
注入：
  - spec.md（API 合約）
  - FRD（UI 需求、畫面流程）
  - 錯誤回應格式（SE 的 Error Handler）
  - DTO/Schema 定義（Response 欄位名稱）
  - error_library WHERE agent_type='FRONTEND_PG'
  - frontend.tech（React / Vue / Angular / JSP / none）
Frontend PG 不需要等 Backend PG 完成。
```

---

## Skill 4：`/team-review`

### 觸發方式
```
/team-review                        ← 完整動態審查
/team-review --resume               ← 從上次失敗處繼續
/team-review --resume --skip-se     ← 跳過 SE，從 DBA 開始
/team-review --resume --final-only  ← 只跑 Manager Final Review
/team-review {slug}                 ← 指定任務
```

### 前置條件
- `tasks.status = 'REVIEWING'`
- `.spec/{slug}/src/` 目錄存在且含有原始碼檔案

### 完整流程（根據 required_agents 動態決定）

```
步驟 0：讀取 project_profile，確認 required_agents
  從 tasks.project_profile 解構所有模板變數

步驟 0.1（若 --resume）：
  SELECT reviewer_agent, verdict, MAX(round)
  FROM review_records WHERE task_id=?
  GROUP BY reviewer_agent
  → 跳過已 APPROVED 的步驟

步驟 1：讀取所有需要的資料
  從本地 .spec/ 檔案讀取：spec.md, arch.md, src/, frontend/, db.md, contracts.json
  從 MySQL 查詢：arch_contracts（鎖定狀態）, review_records（歷史記錄）

步驟 2：spawn SE subagent（Code Review）
  條件：僅在 "SE" in required_agents 時執行
  注入：src/ + frontend/ 原始碼 + SPEC + arch_contracts
  預定義 Error Code 清單（通用版，涵蓋所有框架的交易機制、ORM 等）

  SE 回傳 JSON（三種 decision）：
  {
    "decision": "APPROVED | REQUEST_CHANGES | ARCH_FLAW_DETECTED",
    "critical_issues": [...],
    "arch_flaw": { "flaw_type": "...", "description": "...", "affected_requirement": "FR-xxx" }
  }

  → INSERT review_records（含 arch_flaw_detail）

  若 ARCH_FLAW_DETECTED：★ 架構回滾
    UPDATE arch_contracts SET is_locked=0 WHERE task_id=?
    UPDATE spec_artifacts SET status='SUPERSEDED'
      WHERE task_id=? AND artifact_type IN ('ARCH','SPEC','CODE_SKELETON','DB_DESIGN','DDL','BACKEND_LOGIC')
    UPDATE tasks SET status='SA_DESIGNING'
    INSERT iteration_log（ARCH_ROLLBACK）
    → 顯示：「發現架構缺陷，已退回 SA 重新設計，請執行 /team-design」
    → 流程結束

  若 REQUEST_CHANGES（≤2 輪）：
    spawn PG（per chunk 循環修正 CRITICAL/MAJOR）
    ★ PG 修正後建置驗證（依技術棧選擇指令）

  若 REQUEST_CHANGES（>2 輪）：暫停，提供選項：
    1. 繼續讓 PG 修改
    2. 跳過 SE，直接 DBA（用 /team-review --resume --skip-se）
    3. 中止，手動修改後 /team-review --resume

步驟 3（若 DBA in required_agents）：spawn DBA subagent（DB Access Review）
  DBA 同樣可回傳 ARCH_FLAW_DETECTED（回滾邏輯相同）
  審查重點：N+1 查詢、索引使用、分頁、交易管理、SQL 注入（依框架慣例判斷）
  ★ DBA 修正後建置 + 測試驗證

  {若 DBA 不在 required_agents → 跳過此步驟}

步驟 4：讀取 SE + DBA 審查結果（Manager 用）

步驟 5：spawn Manager subagent（Final Review）
  注入：FRD + SPEC + 所有 BUSINESS_LOGIC chunks + review_records（SE + DBA（若有））
  審查重點：FRD 覆蓋、技術債務、測試覆蓋、整體一致性

  若 APPROVED：
    UPDATE tasks SET status='DONE', notion_sync_status='PENDING'
    INSERT iteration_log（DONE）
    → 執行 Notion 同步（使用 mcp__claude_ai_Notion 整合）
      成功：UPDATE tasks SET notion_sync_status='SUCCESS'
      失敗：UPDATE tasks SET notion_sync_status='FAILED'
            → 提示：「Notion 同步失敗，可用 /team-sync 重試」

  若 ARCH_FLAW_DETECTED：架構回滾（同步驟 2）
  若 REQUEST_CHANGES：回步驟 2（帶入 required_changes）
```

審查流程動態組合：
```
若有 DBA → SE Review → DBA Review → Manager Final
若無 DBA → SE Review → Manager Final
若無 SE 也無 DBA → 直接 Manager Final
```

---

## Skill 5：`/team-run`（★ V2 新增）

### 觸發方式
```
/team-run                    ← 自動偵測最新任務，從當前狀態繼續
/team-run {slug}             ← 指定任務
/team-run --from design      ← 強制從 design 開始
/team-run --from build       ← 強制從 build 開始
/team-run --from review      ← 強制從 review 開始
```

### 設計理念

一鍵執行完整流程：自動偵測任務當前狀態，依序執行剩餘的 Skill（design → build → review → Notion 同步）。
適合需求已明確、中小型專案的快速開發場景。

### 完整流程

```
步驟 1：偵測任務當前狀態
  SELECT id, slug, name, status, project_profile FROM tasks
  WHERE status NOT IN ('DONE', 'ABORTED')
  ORDER BY updated_at DESC LIMIT 1;

  根據 status 決定從哪個階段開始：
  | status         | 從哪裡開始                               |
  |----------------|------------------------------------------|
  | SA_DESIGNING   | team-design → team-build → team-review   |
  | DEVELOPING     | team-build → team-review                 |
  | REVIEWING      | team-review                              |

  若有 --from 參數，強制覆蓋起始階段。

步驟 2：執行 team-design（若需要）
  完全按照 team-design.md 的流程執行
  不顯示「確認開始？[Y/n]」（因為使用者已選擇一鍵到底）
  完成後顯示一行摘要：
    ✅ [1/4] team-design 完成 → SPEC {N} 個 API + ARCH {M} 個類別

步驟 3：執行 team-build（若需要）
  完全按照 team-build.md 的全部步驟執行（含 Documentation Agent）
  不顯示「確認開始？[Y/n]」
  完成後顯示一行摘要：
    ✅ [2/4] team-build 完成 → DBA {N} 表 + SE {M} 檔 + PG {K} chunks

步驟 4：執行 team-review（若需要）
  完全按照 team-review.md 執行（但跳過 Notion 同步，由步驟 4.5 獨立執行）
  完成後顯示：
    ✅ [3/4] team-review 完成 → SE ✅ DBA ✅ Manager ✅

步驟 4.5：Notion 同步（獨立步驟，不可跳過）
  完全按照 team-sync.md 的標準模板建立主頁面 + 6 個子頁面
  使用 mcp__claude_ai_Notion 整合
  完成後顯示：
    ✅ [4/4] Notion 同步完成 → page_id={id}

步驟 5：最終摘要
  顯示所有階段的完成狀態和統計數字
```

### 中斷處理

若任何步驟遇到需要人工介入的情況（審查超過 2 輪、ARCH_FLAW_DETECTED 等），team-run 暫停並顯示：

```
⚠️ team-run 在 {步驟名稱} 階段暫停

原因：{暫停原因}

處理完後可用以下方式繼續：
  /team-run                    ← 自動從暫停處繼續
  /team-run --from {階段}      ← 強制從指定階段開始
```

---

## Skill 6：`/team-status`（★ V2 新增）

### 觸發方式
```
/team-status              ← 顯示所有任務總覽
/team-status {slug}       ← 查看指定任務詳情
/team-status --errors     ← 查看錯誤學習庫
```

### 設計理念

提供任務狀態的即時查看能力，從 MySQL 讀取任務資料，顯示各階段完成度、審查結果、錯誤學習記錄。
不執行任何修改操作，純讀取。

### 功能模式

**無參數：任務總覽**
```
SELECT t.id, t.slug, t.name, t.status,
  JSON_UNQUOTE(JSON_EXTRACT(t.project_profile, '$.primary_language')) AS lang,
  JSON_UNQUOTE(JSON_EXTRACT(t.project_profile, '$.framework')) AS framework,
  t.notion_sync_status, ...
FROM tasks t ORDER BY t.id DESC;
```

顯示表格：| # | Slug | 狀態 | 技術棧 | FRD | Contracts | Backend | Final | Notion |

**指定 slug：任務詳情**

顯示：
- 基本資訊（task_id, slug, 技術棧, 架構風格, Agent 組隊）
- 產出物清單（artifact_type, version, status, created_by）
- arch_contracts 統計（按 contract_type 分組，已鎖定數量）
- 審查記錄（reviewer_agent, round, verdict, 時間）
- 狀態流轉歷程（from_status → to_status, triggered_by, 時間）

**--errors：錯誤學習庫**
```
SELECT agent_type, error_code, error_pattern, prevention, occurrence_count
FROM error_library WHERE occurrence_count > 0
ORDER BY occurrence_count DESC;
```

顯示表格：| 次數 | Agent | Error Code | 錯誤描述 | 來源任務 |

---

## Skill 間的銜接

```
/team-start  ──產出→  frd.md + profile.json（APPROVED）
     ↓ 使用者確認後
/team-design ──產出→  spec.md + arch.md（APPROVED）+ arch_contracts 鎖定
     ↓ 使用者確認後
/team-build  ──產出→  db.md + db.sql（若有 DBA）+ code skeleton + business logic + README.md
     ↓ 自動觸發（或使用者手動）
/team-review ──產出→  review 記錄（APPROVED）→ Notion 同步 → 完成

      ↕ 一鍵到底

/team-start  ──產出→  frd.md + profile.json（APPROVED）
     ↓ 使用者確認後
/team-run    ──自動→  design → build → review → Notion 同步 → 完成

      ↕ 狀態查看（任何時候可用）

/team-status ──讀取→  MySQL 任務狀態、產出物、審查記錄、錯誤學習庫
```

每個 Skill 執行完都會在輸出末尾提示下一步指令。

---

## 審查迴圈上限

| 階段 | 最大自動修改輪次 | 超過後的行為 |
|------|---------------|-------------|
| PM 被 Manager 打回 | 2 次 | 暫停，顯示衝突細節，等使用者介入 |
| SA 被 Manager 打回 | 2 次 | 暫停 |
| PG 被 SE 打回 | 2 次 | 暫停，顯示 CRITICAL 問題清單 |
| PG 被 DBA 打回 | 2 次 | 暫停 |
| 最終被 Manager 打回 | 2 次 | 暫停 |

---

## 錯誤處理

| 情況 | 處理方式 |
|------|---------|
| 前置檔案不存在 | 停止，提示使用者先執行前一個 Skill |
| subagent 輸出非預期格式 | 重新要求 subagent 格式化輸出，最多 2 次 |
| Agent Teams 環境變數未設定 | 顯示設定指引，改用 Subagent 依序執行（非並行）|
| 審查輪次超過上限 | 暫停，顯示問題摘要，等待使用者決策 |
| profile.json 缺失或格式錯誤 | 停止，提示重新執行 /team-start |
| project_profile 欄位缺失 | 使用安全預設值（Java + Spring Boot + MySQL + Layered）|
| Notion 同步失敗 | 不影響任務完成，記錄 FAILED 供 /team-sync 重試 |
| 編譯/測試驗證失敗 | spawn Agent 修正（最多 2 次），仍失敗則暫停讓使用者手動處理 |

---

## 驗收條件

- [ ] `/team-start` 簡單模式執行後產出 `frd.md` + `profile.json` 且 Manager 已審查
- [ ] `/team-start --spec` 模式能正確讀取 SPEC 檔案並分析
- [ ] PM 未指定技術棧時預設 Java + Spring Boot + MySQL
- [ ] PM 能根據需求自動產出合理的 Project Profile
- [ ] `/team-design` 執行後產出 `spec.md` + `arch.md` 且 Manager 已審查
- [ ] SA Prompt 正確注入模板變數（語言、框架、架構風格）
- [ ] `/team-build` 根據 required_agents 動態組隊（有/無 DBA、有/無 Frontend PG）
- [ ] `/team-build` 的 DBA + SE 確實並行執行（Agent Teams 日誌顯示同時啟動）
- [ ] `/team-build` 的編譯/測試驗證依技術棧正確選擇指令
- [ ] `/team-review` 根據 required_agents 動態決定審查流程
- [ ] `/team-review` 的 SE Error Code 為通用版（涵蓋所有框架）
- [ ] `/team-review` 的審查（SE → DBA（若有）→ Manager）依序執行
- [ ] `/team-run` 能自動偵測狀態並從正確階段繼續
- [ ] `/team-run --from` 能強制從指定階段開始
- [ ] `/team-run` 中斷後能用 /team-run 自動接續
- [ ] `/team-status` 能顯示所有任務總覽
- [ ] `/team-status {slug}` 能顯示指定任務詳情
- [ ] `/team-status --errors` 能顯示錯誤學習庫
- [ ] 審查被拒絕時，被審查的 Agent 能收到意見並修改
- [ ] 超過審查上限時正確暫停而不無限迴圈
- [ ] 每個 Skill 執行後 MySQL 狀態正確更新
