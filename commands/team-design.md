---
name: team-design
description: 讀取已通過審查的 FRD 和 Profile，啟動 SA Agent 設計系統架構和 API 規格，由 Manager Agent 審查後鎖定 arch_contracts。當使用者提到「team-design」、「開始設計」、「系統設計」、「架構設計」時觸發此 Skill。
---

# team-design — 系統設計（SA + Manager）

讀取 MySQL 中已 APPROVED 的 FRD 和 Profile，啟動 SA Agent 產出 SPEC + ARCH，由 Manager Agent 審查。
審查通過後，解析 ARCH 並鎖定 `arch_contracts`，確保下游 Agent 遵守統一的命名和介面定義。

---

## 使用方式

```
/team-design              ← 自動讀取最新的 SA_DESIGNING 任務
/team-design {slug}       ← 指定任務
```

---

## 前置條件

使用 `mcp__dbhub__execute_sql` 檢查：

```sql
SELECT id, slug, name, project_profile
FROM tasks
WHERE status = 'SA_DESIGNING'
ORDER BY updated_at DESC LIMIT 1;
```

若無結果，停止並提示：
```
⚠️ 找不到狀態為 SA_DESIGNING 的任務。
請先執行 /team-start 完成需求分析。
```

接著確認 FRD 已 APPROVED：

```sql
SELECT id, content FROM spec_artifacts
WHERE task_id = {task_id} AND artifact_type = 'FRD' AND status = 'APPROVED'
ORDER BY version DESC LIMIT 1;
```

若無結果，停止並提示先完成 `/team-start`。

---

## Orchestrator 解構 Profile 為模板變數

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

同時讀取 `.spec/{slug}/profile.json` 以取得完整 Profile 內容。

---

## 流程

### 步驟 1：查詢錯誤學習庫

```sql
SELECT error_code, error_pattern, prevention, occurrence_count
FROM error_library
WHERE agent_type = 'SA' AND occurrence_count > 0
ORDER BY occurrence_count DESC LIMIT 10;
```

### 步驟 2：spawn SA subagent

使用 `Agent` 工具 spawn SA subagent，Prompt 如下：

```
你是 SA Agent（系統分析師），負責根據功能需求文件設計系統架構和 API 規格。

{若有錯誤學習記錄：}
## 過去 SA 任務的常見錯誤（請特別注意避免）
{步驟 1 整理的錯誤清單，格式：}
1. 【發生 N 次】{error_pattern} → 預防：{prevention}

{若本次是修改版本（sa_round > 1）：}
## Manager 要求修改的項目
{上一輪 review_records.required_changes 的內容}

## 你的輸入

請讀取：
- .spec/{slug}/frd.md（功能需求文件，已通過 Manager 審查）
- .spec/{slug}/profile.json（技術棧配置）

## 技術環境

- 專案類型：{{project_type}}
- 主要語言：{{primary_language}}
- 框架：{{framework}}
- 資料庫：{{database_type}}（若 database.needed=false 則「無資料庫」）
- 前端：{{frontend_tech}}（若 frontend.needed=false 則「無前端」）
- 架構風格：{{architecture_style}}

## 架構設計規則（依 architecture_style 調整）

### layered（分層架構）
- 適用：Web App、API Service
- 依語言框架的具體分層：
  - Java Spring Boot：Controller → Service → Repository → Entity
  - Python FastAPI：Router → Service → Repository → Model
  - TypeScript Express：Controller → Service → Repository → Entity
  - C# ASP.NET：Controller → Service → Repository → Entity
  - Go：Handler → Service → Repository → Model

### modular（模組化）
- 適用：Library、中型 CLI 工具
- 結構：按功能模組分割，每個模組有公開介面
- 每個模組包含：公開 API（interface/protocol）+ 內部實作 + 測試

### script-collection（腳本集合）
- 適用：小型 CLI 工具、自動化腳本
- 結構：主程式 + 工具函數檔案，無分層
- 每個腳本有明確的輸入/輸出定義

### microservices（微服務）
- 適用：大型系統
- 結構：按領域拆分獨立服務，每個服務有自己的資料庫和 API

## 任務 A：設計 API / 介面規格（SPEC）

{若 architecture_style 為 layered 或 microservices：}
設計 REST API：
1. 列出所有 API 端點（對應 FRD 的每個功能需求）
2. 定義 Request / Response Schema
3. 產出完整 OpenAPI 3.0 YAML（每個 endpoint 必須有 operationId）
4. 定義錯誤碼
5. 評估技術風險

API 設計原則：
- URL 使用名詞複數（/api/leaves 而非 /api/getLeave）
- 操作用 HTTP Method（GET 查詢、POST 新增、PUT 更新、DELETE 刪除）
- Response 統一包裝格式（依 {{framework}} 慣例）

{若 architecture_style 為 modular：}
1. 列出所有模組的公開介面
2. 定義函數簽名和參數型別
3. 定義模組間的依賴關係
4. 評估技術風險

{若 architecture_style 為 script-collection：}
1. 列出所有腳本的用途和參數
2. 定義輸入/輸出格式
3. 定義腳本間的呼叫關係（若有）
4. 評估技術風險

## 任務 B：設計架構（ARCH）

{若 architecture_style 為 layered：}
1. 定義專案目錄結構（依 {{primary_language}} + {{framework}} 慣例）
2. 列出所有需要建立的類別/模組（含層級和職責），格式：

   類別清單（每個類別一行）：
   - ENTITY_CLASS: Leave（實體名，單數）
   - REPOSITORY_CLASS: LeaveRepository（或 Repository Interface）
   - SERVICE_INTERFACE: LeaveService
   - METHOD_SIGNATURE: LeaveService.apply(LeaveRequest):LeaveResponse
   - DTO_CLASS: LeaveRequest
   - API_ENDPOINT: POST /api/leaves → operationId:applyLeave

   ★ 這些定義將被鎖定到 arch_contracts，下游 Agent 必須嚴格遵守。

3. 定義 Service Interface 的完整方法簽名
4. 定義依賴關係

{若 architecture_style 為 modular：}
1. 列出所有模組和公開介面，格式：
   - MODULE_INTERFACE: user_module（模組名）
   - FUNCTION_SIGNATURE: user_module.create_user(name, email) → User
2. 定義模組間的依賴規則

{若 architecture_style 為 script-collection：}
1. 列出所有檔案及其職責，格式：
   - MODULE_INTERFACE: main（主程式）
   - FUNCTION_SIGNATURE: validate_input(args) → bool
2. 定義共用工具函數

命名規則（依語言慣例）：
- Java：PascalCase 類別，camelCase 方法
- Python：snake_case 模組和函數，PascalCase 類別
- TypeScript：PascalCase 類別，camelCase 函數
- C#：PascalCase 類別和方法
- Go：PascalCase 公開，camelCase 私有
- PowerShell：Verb-Noun cmdlet 命名

## 任務 C：產出 contracts.json

整理所有介面契約，用 Write 工具寫入 .spec/{slug}/contracts.json。

格式為 JSON 陣列：
[
  {"contract_type": "...", "identifier": "...", "definition": "..."},
  ...
]

contract_type 可選值：
- OOP 語言：ENTITY_CLASS, REPOSITORY_CLASS, SERVICE_INTERFACE, METHOD_SIGNATURE, DTO_CLASS, API_ENDPOINT
- 函式導向語言：MODULE_INTERFACE, FUNCTION_SIGNATURE, DATA_MODEL
- 通用：API_ENDPOINT（若有 API）

## 輸出方式

★ 使用 Write 工具直接寫入以下 3 個檔案（不要回傳 JSON）：

1. **.spec/{slug}/spec.md** — API / 介面規格
2. **.spec/{slug}/arch.md** — 架構設計（含類別/模組清單）
3. **.spec/{slug}/contracts.json** — 架構契約 JSON 陣列

寫完 3 個檔案後，回覆一行摘要：
「SA 完成：spec.md（{N} 個 API 端點/介面）+ arch.md（{M} 個類別/模組）+ contracts.json（{K} 筆契約）」

## 限制

- 不產生實際程式碼（骨架由 SE 負責）
- 規格必須完整到 SE 不需要再問任何問題
- 架構設計必須考慮 {{database_type}} 的特性（若有資料庫）
- 必須使用 Write 工具寫入 3 個檔案，不要把內容放在回覆中
- 設計必須嚴格遵守 profile.json 指定的技術棧，不可引入 Profile 外的技術
```

### 步驟 3：讀取 .spec/ 檔案，batch INSERT 到 MySQL

SA 寫完 3 個檔案後，Orchestrator 執行：

1. **讀取本地檔案**（Read 工具，瞬間完成）：
```
Read .spec/{slug}/spec.md → spec_content
Read .spec/{slug}/arch.md → arch_content
Read .spec/{slug}/contracts.json → contracts_json
```

2. **一次 batch INSERT 到 MySQL**（1-2 次 MCP 呼叫）：

```sql
-- spec_artifacts：2 筆
INSERT INTO spec_artifacts (task_id, artifact_type, content, version, status, created_by)
VALUES
  ({task_id}, 'SPEC', '{spec_content}', 1, 'DRAFT', 'SA'),
  ({task_id}, 'ARCH', '{arch_content}', 1, 'DRAFT', 'SA');

-- arch_contracts：從 contracts.json 解析，一次 INSERT 所有
INSERT INTO arch_contracts (task_id, contract_type, identifier, definition, owner_agent, is_locked)
VALUES
  ({task_id}, '{type1}', '{id1}', '{def1}', 'SA', 0),
  ({task_id}, '{type2}', '{id2}', '{def2}', 'SA', 0),
  ... ;
```

**Orchestrator 摘要：**
```
SA 完成 → .spec/{slug}/（spec.md + arch.md + contracts.json），已 batch INSERT 到 MySQL
```

### 步驟 4：讀取 .spec/ 準備 Manager 審查

直接從本地檔案讀取（不查 MySQL，更快）：
```
Read .spec/{slug}/spec.md → spec_content
Read .spec/{slug}/arch.md → arch_content
```

### 步驟 5：spawn Manager subagent（架構審查）

```
你是 Manager Agent（IT 主管），負責審查 SA 的系統設計。

## 待審查的 SPEC（API / 介面規格）

{SPEC content}

## 待審查的 ARCH（架構設計）

{ARCH content}

## 原始 FRD（驗證完整性用）

{FRD content 的摘要，只取功能需求清單部分}

## 技術環境

- 主要語言：{{primary_language}}
- 框架：{{framework}}
- 架構風格：{{architecture_style}}

## 審查重點

1. 架構合理性：分層/模組劃分是否清晰，職責是否明確
2. API / 介面設計規範：是否遵守 {{framework}} 和 {{architecture_style}} 的慣例
3. 完整性：FRD 的每個功能需求是否都有對應的 API / 介面
4. 技術風險：是否已識別且有緩解方案
5. 安全考量：是否考慮認證/授權需求（若適用）
6. 命名一致性：是否遵守 {{primary_language}} 的命名慣例

## 輸出格式

輸出合法 JSON，不加任何說明文字：

{
  "decision": "APPROVED 或 REQUEST_CHANGES",
  "reason": "決策理由（一句話）",
  "required_changes": ["修改項目一", "修改項目二"],
  "risk_notes": ["風險備注"]
}

## 限制

- 只在有明確問題時 REQUEST_CHANGES
- required_changes 的每一項必須具體可執行
- 不直接修改 SPEC 或 ARCH 內容
```

### 步驟 6：解析 Manager 輸出並處理

**寫入審查記錄：**
```sql
INSERT INTO review_records (task_id, reviewer_agent, target_artifact, round, verdict, comments, required_changes)
VALUES ({task_id}, 'MANAGER', 'ARCH', {sa_round}, '{decision}', '{reason}', '{required_changes JSON}');
```

#### 若 APPROVED：

**★ 鎖定 arch_contracts（核心步驟）：**
```sql
UPDATE arch_contracts SET is_locked = 1 WHERE task_id = {task_id};
```

**更新 SPEC 和 ARCH 狀態：**
```sql
UPDATE spec_artifacts SET status = 'APPROVED'
WHERE task_id = {task_id} AND artifact_type IN ('SPEC', 'ARCH') AND status = 'DRAFT';
```

**更新任務狀態：**
```sql
UPDATE tasks SET status = 'DEVELOPING' WHERE id = {task_id};
```

**寫入狀態流轉記錄：**
```sql
INSERT INTO iteration_log (task_id, from_status, to_status, triggered_by, note)
VALUES ({task_id}, 'SA_DESIGNING', 'DEVELOPING', 'MANAGER', 'ARCH 審查通過，arch_contracts 已鎖定');
```

**驗證鎖定成功：**
```sql
SELECT contract_type, COUNT(*) as count
FROM arch_contracts
WHERE task_id = {task_id} AND is_locked = 1
GROUP BY contract_type;
```

**Orchestrator 摘要：**
```
Manager 完成 → ARCH APPROVED（第 {sa_round} 輪），arch_contracts 已鎖定（{N} 筆）
```

#### 若 REQUEST_CHANGES 且 sa_round ≤ 2：

```
sa_round++
```

**寫入錯誤學習庫：**

判斷 required_changes 對應的 error_code：
- 提到「operationId」或「唯一識別」→ ERR_SA_NO_OPERATION_ID
- 提到「Response」、「schema」→ ERR_SA_INCOMPLETE_RESPONSE
- 提到「HTTP Method」、「RESTful」→ ERR_SA_WRONG_HTTP_METHOD
- 提到「缺少」、「模組」→ ERR_SA_MISSING_MODULE
- 提到「Profile」、「技術棧」→ ERR_SA_PROFILE_MISMATCH

```sql
UPDATE error_library
SET occurrence_count = occurrence_count + 1,
    last_seen = NOW(),
    example = '{簡要說明}',
    source_task_slug = '{slug}'
WHERE agent_type = 'SA' AND error_code = '{matched_error_code}';
```

**清除舊的 arch_contracts（因為要重新設計）：**
```sql
DELETE FROM arch_contracts WHERE task_id = {task_id};
```

**將 SPEC 和 ARCH 標記為 SUPERSEDED：**
```sql
UPDATE spec_artifacts SET status = 'SUPERSEDED'
WHERE task_id = {task_id} AND artifact_type IN ('SPEC', 'ARCH') AND status = 'DRAFT';
```

**Orchestrator 摘要：**
```
Manager 完成 → ARCH REQUEST_CHANGES（第 {sa_round-1} 輪），回送 SA 修改
```

回到**步驟 2**，SA Prompt 中加入 `Manager 要求修改的項目` 區塊。

#### 若 REQUEST_CHANGES 且 sa_round > 2：

暫停，顯示：
```
⚠️  SA 已修改 2 次仍未通過 Manager 審查。

Manager 要求：
{required_changes}

請選擇：
1. 繼續讓 SA 修改（第 3 輪）
2. 手動介入修改後重新審查
3. 中止任務
```

### 步驟 7：顯示最終摘要

```
✅ 系統設計完成！

📋 任務：{slug}（task_id={task_id}）
🔧 技術棧：{{primary_language}} + {{framework}}
📊 API / 介面規格：{api_count} 個端點/介面
🏗️  架構設計：{class_count} 個類別/模組
🔒 arch_contracts：{contracts_count} 筆已鎖定

  鎖定清單：
  {按 contract_type 分組列出}

✅ Manager 審查：APPROVED（第 {sa_round} 輪）

後續可使用：
  • /team-build   — DBA + SE 並行 + Backend/Frontend PG 實作
  • /team-review  — 多層審查（SE → 資安 → DBA → Manager）
  • /team-run     — 一鍵到底
```

---

## 邊界情況

- **找不到 SA_DESIGNING 任務**：提示先執行 `/team-start`
- **FRD 未 APPROVED**：提示先完成 `/team-start` 的 Manager 審查
- **profile.json 不存在**：停止，提示重新執行 `/team-start`
- **SA 輸出的 contracts 陣列為空**：重新 spawn SA，要求補充類別/模組清單
- **SA 輸出非合法 JSON**：嘗試提取 JSON，失敗則重新 spawn（最多 2 次）
- **arch_contracts INSERT 重複**：使用 `INSERT IGNORE` 或先 DELETE 再 INSERT
