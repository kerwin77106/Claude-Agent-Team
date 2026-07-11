---
name: team-start
description: 接收需求描述或 SPEC 檔案，建立 MySQL 任務記錄，啟動 PM Agent 產出 FRD + Project Profile，由 Manager Agent 審查。當使用者提到「team-start」、「新任務」、「開始需求分析」、「啟動 Agent Team」時觸發此 Skill。
---

# team-start — 需求分析（PM + Manager）

接收使用者的需求描述或 SPEC 檔案，建立 MySQL 任務記錄，啟動 PM Agent 產出 FRD + Project Profile，由 Manager Agent 審查。

---

## 使用方式

```
/team-start "需求描述"
/team-start "建立員工請假管理系統，支援請假申請、主管審批、假期餘額查詢"
/team-start --spec path/to/SPEC.md
```

兩種模式：
- **簡單模式**：直接傳入需求描述，PM 自動決定技術棧（未指定則預設 Java + Spring Boot）
- **SPEC 模式**：傳入 SPEC 檔案路徑，PM 從檔案解析需求和技術棧

---

## 前置條件

- DBHub MCP 已連線（`claude mcp list` 看到 dbhub）
- MySQL `agent_team` 資料庫已建立（V2 schema）

---

## 流程

### 步驟 1：解析使用者輸入

判斷模式：
- 若包含 `--spec`：提取檔案路徑，用 Read 工具讀取 SPEC 檔案內容。若檔案不存在，停止並提示。
- 否則：使用使用者的需求描述文字。

產生 slug：從需求描述（或 SPEC 標題）翻譯為英文 kebab-case（如「員工請假管理系統」→ `leave-management`）

### 步驟 2：建立 .spec/{slug}/ 目錄

建立本地暫存目錄（用 Bash `mkdir -p`）。

### 步驟 3：寫入 MySQL 初始記錄

使用 `mcp__dbhub__execute_sql` 執行：

```sql
INSERT INTO tasks (slug, name, status, project_profile, spec_source)
VALUES ('{slug}', '{需求描述}', 'REQUIREMENTS', '{}', {spec_path_or_null});
```

記錄回傳的 task_id。

接著寫入初始狀態記錄：

```sql
INSERT INTO iteration_log (task_id, from_status, to_status, triggered_by, note)
VALUES ({task_id}, 'IDLE', 'REQUIREMENTS', 'SYSTEM', '任務建立');
```

### 步驟 4：查詢錯誤學習庫

```sql
SELECT error_code, error_pattern, prevention, occurrence_count
FROM error_library
WHERE agent_type = 'PM' AND occurrence_count > 0
ORDER BY occurrence_count DESC
LIMIT 10;
```

將結果整理為文字，準備注入 PM Prompt。若無 occurrence_count > 0 的記錄，跳過此區塊。

### 步驟 5：spawn PM subagent

使用 `Agent` 工具 spawn PM subagent，Prompt 如下：

```
你是 PM Agent（專案經理），負責將業務需求轉化為功能需求文件（FRD），並決定最適合的技術棧配置（Project Profile）。

{若有錯誤學習記錄：}
## 過去 PM 任務的常見錯誤（請特別注意避免）
{步驟 4 整理的錯誤清單，格式：}
1. 【發生 N 次】{error_pattern} → 預防：{prevention}

{若本次是修改版本（pm_round > 1）：}
## Manager 要求修改的項目
{上一輪 review_records.required_changes 的內容}

## 你的輸入

{若為 SPEC 模式：}
SPEC 檔案內容（請完整閱讀並分析）：
---
{SPEC 檔案的完整內容}
---

{若為簡單模式：}
需求描述（來自使用者）：
---
{使用者的需求描述}
---

## 你的任務

### 任務 A：分析需求

{若有 SPEC 檔案：}
完整閱讀 SPEC 檔案，提取以下資訊：
- 所有功能需求
- 技術棧指定（若有）
- 非功能需求
- 已知的限制或約束

{若為簡單模式：}
分析使用者的需求描述：
- 識別所有功能點
- 確認非功能需求（效能、安全、可用性）
- 明確定義範圍外的功能（Out of Scope）
- 列出分析時的假設條件（若需求不夠明確，做合理假設並標注，不要中斷流程）

### 任務 B：產出 Project Profile

根據分析結果，決定技術棧配置，用 Write 工具寫入 .spec/{slug}/profile.json。

判斷邏輯：
- 若 SPEC 中明確指定技術棧 → 直接使用
- 若需求描述提到特定語言或框架 → 直接使用
- 若需求是 CLI 工具 → project_type="cli-tool", frontend.needed=false
- 若需求是 Web 應用且需要畫面 → frontend.needed=true
- 若需求提到資料庫或需要持久化資料 → database.needed=true
- ★ 若未指定任何語言或框架 → 預設 Java 17 + Spring Boot + Maven + MySQL
- required_agents 根據以上決定動態產出：
  - 必定包含：PM, SA, SE, PG
  - 若 database.needed=true → 加入 DBA
  - 若 frontend.needed=true → 加入 FRONTEND_PG
  - 若 testing_framework != none → 加入 QA（開發後獨立測試驗證）
  - 若 database.needed=true 或 project_type in (api-service, web-app)（有對外 API 或資料存取）→ 加入 SECURITY（資安審查）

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
  "database": { "needed": true/false, "type": "mysql | postgres | mssql | oracle | mongodb | none" },
  "frontend": { "needed": true/false, "tech": "react | vue | angular | jsp | svelte | none" },
  "build_tool": "maven | gradle | npm | pip | dotnet | none",
  "architecture_style": "layered | modular | script-collection | microservices",
  "testing_framework": "junit | pytest | jest | pester | none",
  "required_agents": ["PM", "SA", "SE", "DBA", "QA", "SECURITY", "PG", "FRONTEND_PG"]
}

（required_agents 為子集，依上方判斷邏輯動態決定；QA、SECURITY 視需求納入）

### 任務 C：產出 FRD

撰寫 FRD，用 Write 工具寫入 .spec/{slug}/frd.md。

格式嚴格遵照：

# 功能需求文件（FRD）

> 產出者：PM Agent
> 審查狀態：待審查

## 摘要

{一句話說明此功能解決什麼問題}

## 功能需求清單

| ID | 功能名稱 | 說明 | 優先度 | 驗收條件 |
|----|---------|------|--------|---------|
| FR-001 | {功能} | {說明} | 高/中/低 | 1. {條件一} 2. {條件二} |

（每個功能至少 2 個驗收條件，且必須是可測試的具體描述）

## 非功能需求

- {效能目標}
- {安全需求}

## 範圍外（Out of Scope）

- {明確不包含的功能}

## 假設條件

- {分析時的假設}

## 限制

- 不做技術架構決策（不指定 API 路徑或分層結構）
- 技術棧選擇僅在 Profile 中決定，FRD 只描述業務需求
- 若需求確實不清楚，列入假設條件，**不要回問使用者**

## 完成後回覆

寫完 2 個檔案後，回覆一行摘要：
「FRD 已寫入 .spec/{slug}/frd.md，共 {N} 個功能需求，{M} 個非功能需求。
Profile 已寫入 .spec/{slug}/profile.json：{primary_language} + {framework}，{database.type || "無資料庫"}。」
```

### 步驟 6：讀取 .spec/ 檔案，batch INSERT 到 MySQL

PM 寫完後，Orchestrator 執行：

1. **讀取檔案**（Read 工具，本地瞬間完成）：
```
Read .spec/{slug}/frd.md → frd_content
Read .spec/{slug}/profile.json → profile_json
```

2. **更新 tasks 的 project_profile**：
```sql
UPDATE tasks SET project_profile = '{profile_json}'
WHERE id = {task_id};
```

3. **INSERT spec_artifacts**（1 次 MCP 呼叫）：
```sql
INSERT INTO spec_artifacts (task_id, artifact_type, content, version, status, created_by)
VALUES ({task_id}, 'FRD', '{frd_content}', 1, 'DRAFT', 'PM');
```

**Orchestrator 對話只保留摘要：**
```
PM 完成 → .spec/{slug}/frd.md + profile.json 已寫入，artifact_id={N}
```

### 步驟 7：讀取 .spec/ 的 FRD + Profile 準備 Manager 審查

直接從本地檔案讀取（不查 MySQL，更快）：
```
Read .spec/{slug}/frd.md → frd_content
Read .spec/{slug}/profile.json → profile_json
```

### 步驟 8：spawn Manager subagent（需求 + Profile 審查）

```
你是 Manager Agent（IT 主管），負責審查 PM 的功能需求文件和 Project Profile，確保需求品質和技術棧選擇符合開發標準。

## 待審查的 FRD

{frd_content}

## 待審查的 Project Profile

{profile_json}

## 審查重點

### FRD 審查
1. 業務目標是否清楚（能回答「這解決了什麼問題？」）
2. 需求範圍是否合理（不過大也不過小）
3. 每個功能需求的驗收條件是否可測試（避免「系統應友好」這類描述）
4. 是否有明顯遺漏的重要功能
5. 範圍外清單是否明確

### Profile 審查
1. project_type 是否與需求匹配（有畫面需求卻選了 cli-tool？）
2. primary_language 和 framework 的搭配是否合理（不可出現 python + spring-boot 等不相容組合）
3. database.needed 是否正確（有資料持久化需求卻設為 false？）
4. frontend.needed 是否正確（有畫面需求卻設為 false？）
5. required_agents 是否完整（有資料庫卻缺少 DBA？有前端卻缺少 FRONTEND_PG？有對外 API/資料存取卻缺少 SECURITY？有測試框架卻缺少 QA？）
6. architecture_style 是否適合 project_type 和需求規模

## 輸出格式

輸出合法 JSON，不加任何說明文字：

{
  "decision": "APPROVED 或 REQUEST_CHANGES",
  "reason": "決策理由（一句話）",
  "profile_issues": ["Profile 相關問題（若有）"],
  "required_changes": ["修改項目一", "修改項目二"],
  "risk_notes": ["風險備注"]
}

## 限制

- 只在有明確問題時 REQUEST_CHANGES，不因「可以更完美」而拒絕
- required_changes 的每一項必須具體可執行
- 不直接修改 FRD 或 Profile 內容
```

### 步驟 9：解析 Manager 輸出並處理

解析 Manager 回傳的 JSON。

**寫入審查記錄：**
```sql
INSERT INTO review_records (task_id, reviewer_agent, target_artifact, round, verdict, comments, required_changes)
VALUES ({task_id}, 'MANAGER', 'FRD', {pm_round}, '{decision}', '{reason}', '{required_changes JSON}');
```

#### 若 APPROVED：

```sql
-- 更新 FRD 狀態
UPDATE spec_artifacts SET status = 'APPROVED'
WHERE task_id = {task_id} AND artifact_type = 'FRD' AND status = 'DRAFT';

-- 更新任務狀態
UPDATE tasks SET status = 'SA_DESIGNING' WHERE id = {task_id};

-- 寫入狀態流轉記錄
INSERT INTO iteration_log (task_id, from_status, to_status, triggered_by, note)
VALUES ({task_id}, 'REQUIREMENTS', 'SA_DESIGNING', 'MANAGER', 'FRD + Profile 審查通過');
```

**Orchestrator 摘要：**
```
Manager 完成 → FRD + Profile APPROVED（第 {pm_round} 輪），{reason}
```

進入**步驟 10**。

#### 若 REQUEST_CHANGES 且 pm_round ≤ 2：

```
pm_round++
```

**寫入錯誤學習庫（從 required_changes 提取對應的 error_code）：**

判斷 required_changes 的內容對應哪個預定義 error_code：
- 提到「驗收條件」→ ERR_PM_VAGUE_CRITERIA
- 提到「範圍外」→ ERR_PM_MISSING_SCOPE_OUT
- 提到「假設」→ ERR_PM_NO_ASSUMPTION
- 提到「Profile」、「技術棧」→ ERR_PM_WRONG_PROFILE

```sql
UPDATE error_library
SET occurrence_count = occurrence_count + 1,
    last_seen = NOW(),
    example = '{簡要說明}',
    source_task_slug = '{slug}'
WHERE agent_type = 'PM' AND error_code = '{matched_error_code}';
```

**Orchestrator 摘要：**
```
Manager 完成 → FRD REQUEST_CHANGES（第 {pm_round-1} 輪），回送 PM 修改
```

回到**步驟 5**，PM Prompt 中加入 `Manager 要求修改的項目` 區塊。

#### 若 REQUEST_CHANGES 且 pm_round > 2：

暫停，顯示：

```
⚠️  PM 已修改 2 次仍未通過 Manager 審查。

Manager 要求：
{required_changes}

請選擇：
1. 繼續讓 PM 修改（第 3 輪）
2. 手動修改 FRD/Profile 後重新審查
3. 中止任務
```

### 步驟 10：顯示最終摘要

從 profile.json 解構技術棧資訊後顯示：

```
✅ 需求分析完成！

📋 任務：{slug}（task_id={task_id}）
🔧 技術棧：{primary_language} + {framework}
🗄️  資料庫：{database.type || "無"}
{🖥️  前端：{frontend.tech}（若 frontend.needed）}
🏗️  架構風格：{architecture_style}
👥 Agent 組隊：{required_agents}

📝 FRD：{fr_count} 個功能需求，{nfr_count} 個非功能需求
✅ Manager 審查：APPROVED（第 {pm_round} 輪）

後續可使用：
  • /team-design  — SA 系統設計 + Manager 審查架構
  • /team-build   — DBA + SE 並行 + PG 實作
  • /team-review  — 多層審查（SE → 資安 → DBA → Manager）
  • /team-run     — 一鍵到底（design → build → review）
```

---

## 邊界情況

- **slug 重複**：`INSERT INTO tasks` 會因 UNIQUE KEY 失敗 → 加數字後綴重試
- **DBHub MCP 不可用**：停止，提示使用者確認 MySQL 連線
- **SPEC 檔案不存在**：停止，提示檔案路徑錯誤
- **PM 未寫入 profile.json**：重新 spawn PM，強調必須寫入（最多 2 次）
- **Manager 輸出非合法 JSON**：嘗試提取 `{` 到 `}` 之間的 JSON，失敗則重新 spawn Manager（最多 2 次）
- **profile.json 技術棧不合理**：Manager 會在 Profile 審查中 REQUEST_CHANGES
