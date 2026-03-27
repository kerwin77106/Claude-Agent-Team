# Step 7：風險分析與架構優化

## 來源

本文件記錄 Spec Review 發現的六個潛在風險與三個強化建議，
並說明每個問題在哪個步驟被修正。

---

## 風險 1：error_library 字串比對陷阱

### 問題

```
今天 SE 說：「缺少交易管理」
明天 SE 說：「寫入操作沒有包裹在交易中」
→ MySQL UNIQUE KEY 判定為兩筆不同錯誤
→ occurrence_count 永遠是 1，排序失效
→ 學習機制完全失靈
```

### 解決方案：標準化 Error Code

在 Review Prompt 中加入預定義的 Error Code 清單，
強制 Reviewer 從清單中挑選代碼，同時附上文字說明。
UNIQUE KEY 改為 `(agent_type, error_code)`。

**各 Agent 預定義 Error Code（V2 通用版 — 不限 Java）：**

```
PM Agent：
  ERR_PM_VAGUE_CRITERIA      驗收條件模糊
  ERR_PM_MISSING_SCOPE_OUT   未定義範圍外功能
  ERR_PM_NO_ASSUMPTION       未列出假設條件
  ERR_PM_WRONG_PROFILE       Project Profile 不合理

SA Agent：
  ERR_SA_NO_OPERATION_ID     API endpoint 缺少唯一識別
  ERR_SA_INCOMPLETE_RESPONSE Response schema 不完整
  ERR_SA_WRONG_HTTP_METHOD   HTTP Method 不符 RESTful 慣例
  ERR_SA_MISSING_MODULE      架構缺少必要模組定義
  ERR_SA_PROFILE_MISMATCH    設計不符 Project Profile

SE Agent：
  ERR_SE_WRONG_DEPENDENCY    專案設定檔依賴與 Profile 不符
  ERR_SE_NO_DOC_ANNOTATION   缺少 API 文件註解
  ERR_SE_INCOMPLETE_SKELETON 骨架不完整

DBA Agent：
  ERR_DBA_WRONG_SYNTAX       DDL 語法與目標資料庫不符
  ERR_DBA_MISSING_INDEX      缺少查詢必要的索引
  ERR_DBA_WRONG_MODEL_NAME   模型名稱不符 arch_contracts
  ERR_DBA_ORM_MISMATCH       ORM 映射不符框架慣例

PG Agent（通用 — 涵蓋所有語言框架）：
  ERR_PG_NO_TRANSACTION      寫入操作缺少交易管理
                             （Java/@Transactional, Python/session.begin(),
                              Go/tx.Begin(), C#/TransactionScope,
                              Node/prisma.$transaction 等）
  ERR_PG_RAW_SQL             繞過 ORM 直接撰寫原生 SQL
                             （應使用 JPA/Hibernate, SQLAlchemy, Prisma,
                              GORM, Entity Framework 等）
  ERR_PG_EMPTY_CATCH         空的錯誤處理塊（catch/except/recover 無任何處理）
  ERR_PG_HARDCODED_VALUE     硬編碼設定值（應抽為組態/環境變數/常數）
  ERR_PG_MISSING_TEST        函數/方法缺少測試
  ERR_PG_NO_NULL_HANDLE      空值（null/None/nil）未做安全處理
                             （Java/Optional, Python/Optional[], Go/error check,
                              Rust/Option）
  ERR_PG_UNHANDLED_ERROR     錯誤未處理
  ERR_PG_WRONG_NAMING        命名不符 arch_contracts
  ERR_PG_WRONG_ENTITY_USAGE  類別名/介面名不符 arch_contracts 定義

Frontend PG：
  ERR_FE_WRONG_API_URL       前端 API URL 與 spec 不符
  ERR_FE_WRONG_HTTP_METHOD   HTTP Method 與 spec 不符
  ERR_FE_WRONG_REQUEST_FIELD Request 欄位名與 spec 不符
  ERR_FE_WRONG_RESPONSE_PARSE Response 欄位解析與 spec 不符
  ERR_FE_NO_ERROR_HANDLER    未處理 API 錯誤回應

交叉驗證：
  ERR_API_CONTRACT_MISMATCH  前後端 API 合約不一致
```

### 影響的 Schema（見 spec/01）

```sql
-- error_library 新增 error_code 欄位
ALTER TABLE error_library
ADD COLUMN error_code VARCHAR(50) NOT NULL DEFAULT 'ERR_UNKNOWN'
AFTER agent_type;

-- UNIQUE KEY 改為 error_code
DROP INDEX uq_agent_pattern ON error_library;
ALTER TABLE error_library
ADD UNIQUE KEY uq_agent_code (agent_type, error_code);
```

---

## 風險 2：PG Agent 輸出 Token 爆炸

### 問題

```
Claude 最大輸出：8192 tokens
一個中型需求的 PG 產出（5 個 API + 測試）：~15,000 tokens
→ 輸出到一半被截斷
→ Orchestrator 無法正確解析產出
→ 整個流程崩潰
```

### 解決方案：Per-Module/Per-Service Chunking

Orchestrator 解析 arch_contracts 後，取得模組或 Service 清單，
**改為對每個模組/Service 分批 spawn PG**，而非一次全部。

此機制適用於所有技術棧：
- Java：按 Service Interface 拆分
- Python：按 Module/Router 拆分
- TypeScript：按 Module/Controller 拆分
- C#：按 Service/Controller 拆分
- Go：按 Handler/Service 拆分
- PowerShell：按功能腳本拆分

```
arch_contracts WHERE contract_type='SERVICE_INTERFACE' (或 'MODULE_INTERFACE'):
  - BookService（3 個方法）
  - AuthorService（2 個方法）

Orchestrator 循環：
  輪次 1：spawn PG，任務只有「實作 BookService + 其測試」
           → INSERT spec_artifacts（chunk_id=1）
  輪次 2：spawn PG，任務只有「實作 AuthorService + 其測試」
           → INSERT spec_artifacts（chunk_id=2）
```

### 影響的 Schema（見 spec/01）

```sql
-- spec_artifacts 新增 chunk_id 支援分批
ALTER TABLE spec_artifacts
ADD COLUMN chunk_id INT DEFAULT NULL
AFTER created_by;

-- 查詢特定模組/Service 的產出
SELECT content FROM spec_artifacts
WHERE task_id = ? AND artifact_type = 'BUSINESS_LOGIC' AND chunk_id = ?;

-- 查詢全部 Business Logic（有序）
SELECT content FROM spec_artifacts
WHERE task_id = ? AND artifact_type = 'BUSINESS_LOGIC'
ORDER BY chunk_id;
```

---

## 風險 3：架構單向不可逆（缺少 Arch Rollback）

### 問題

```
SA 設計 → Manager 鎖定 arch_contracts
→ DBA + SE + PG 嚴格遵守

但 PG 實作時發現：
  SA 定義的某個方法需要一個未定義的參數
  但 FRD 和 arch 都沒定義這個欄位
  → PG 無法正確實作，又不能修改契約
  → 死胡同
```

### 解決方案：ARCH_FLAW_DETECTED + 自動 Rollback

在 SE Review、DBA Review、PG 自我審查中，
加入第三種決策類型 `ARCH_FLAW_DETECTED`。

```json
{
  "decision": "APPROVED | REQUEST_CHANGES | ARCH_FLAW_DETECTED",
  "arch_flaw": {
    "flaw_type": "MISSING_PARAMETER | SCHEMA_INSUFFICIENT | LOGIC_IMPOSSIBLE | MISSING_ENTITY",
    "description": "某方法缺少必要的篩選參數，無法滿足需求",
    "affected_requirement": "FR-003",
    "suggested_fix": "在對應的介面方法中加入缺少的參數"
  }
}
```

**Orchestrator 收到 ARCH_FLAW_DETECTED 時：**

```sql
-- 1. 解鎖架構契約
UPDATE arch_contracts SET is_locked = 0 WHERE task_id = ?;

-- 2. 將相關 spec 退回 DRAFT
UPDATE spec_artifacts SET status = 'SUPERSEDED'
WHERE task_id = ? AND artifact_type IN ('ARCH','SPEC','CODE_SKELETON','DB_DESIGN','DDL','BUSINESS_LOGIC');

-- 3. 退回狀態
UPDATE tasks SET status = 'SA_DESIGNING' WHERE id = ?;

-- 4. 記錄
INSERT INTO iteration_log (task_id, from_status, to_status, triggered_by, note)
VALUES (?, 'REVIEWING', 'SA_DESIGNING', 'ARCH_ROLLBACK', '發現架構缺陷，退回 SA 重新設計');
```

SA 重新執行時，Prompt 會注入：
```
本次設計是第 N 次修正，原因：
{arch_flaw.description}
受影響的需求：{arch_flaw.affected_requirement}
建議修正方向：{arch_flaw.suggested_fix}
```

---

## 風險 4：純文字分隔符脆弱性

### 問題

```
LLM 常常自作聰明，輸出：

"好的，這是您的程式碼：
===FILE:service.py===
```python            ← Orchestrator 解析時會把這行也寫進檔案
def main():...
```"              ← 這行也會寫進去

→ 程式碼包含 Markdown 格式字元
→ 執行失敗
```

### 解決方案：改用 Write 工具 + JSON 審查輸出

V2 採用雙軌策略：
1. **Agent 產出（程式碼 + 文件）**：使用 Write 工具直接寫入 .spec/ 本地檔案，完全避免解析問題
2. **Reviewer 回傳（審查結論）**：使用 JSON 結構化輸出，Orchestrator 用標準 JSON 解析

**Orchestrator 解析邏輯（虛擬碼）：**

```
function parse_agent_output(raw_output, max_retry = 2):
    """
    1. 嘗試 JSON.parse(raw_output)
    2. 若失敗，嘗試提取第一個 { 到最後一個 } 之間的內容
    3. 仍失敗，重新 spawn subagent 要求重新格式化
    4. 超過 max_retry 次，拋出 ParseError 進入錯誤恢復
    """
```

---

## 風險 5：技術棧不匹配（✅ V2 已實作）

### 問題

```
PM 產出的 Profile 不合理（如 PowerShell + Spring Boot），
或 SA 設計的架構不符合 Profile 指定的技術棧。
→ 後續 Agent 按照錯誤的技術棧產出，全部報廢
→ 需要從頭重來，浪費大量 Token 和時間
```

### 解決方案（V2 已實作：PM + Manager 雙層檢查）

**1. PM 產出 Profile 時的合理性檢查規則：**

PM Prompt 中注入技術棧相容性矩陣（禁止不相容的組合）：
```
合理組合範例：
  java + spring-boot + maven/gradle + mysql/postgresql/mssql/oracle
  python + fastapi/flask/django + pip + postgresql/mysql/mongodb
  typescript + express/nextjs + npm + postgresql/mysql/mongodb
  powershell + none + none + none
  csharp + none/aspnet + dotnet + mssql/postgresql
  go + none + none + postgresql/mysql

不合理組合（禁止）：
  powershell + spring-boot（語言與框架不匹配）
  python + spring-boot（語言與框架不匹配）
  java + fastapi（語言與框架不匹配）
```

**2. Manager 審查時額外檢查 Profile 合理性：**

Manager Prompt 加入的 Profile 審查項目：
```
1. primary_language 與 framework 是否相容？
2. database.type 與 framework 的 ORM 是否有成熟支援？
3. required_agents 是否與 database.needed / frontend.needed 一致？
4. architecture_style 是否適合 project_type
5. 若 Profile 不合理，直接 REQUEST_CHANGES 並指出問題
```

**3. SA 設計時 Orchestrator 注入 Profile 約束：**

SA Prompt 開頭注入：
```
本專案 Project Profile：
  語言：{primary_language}
  框架：{framework}
  資料庫：{database.type}
你的設計必須嚴格遵守此技術棧，不可引入 Profile 外的技術。
```

**4. 若 SE/DBA 發現不匹配，使用 ARCH_FLAW_DETECTED：**

SE/DBA 在實作過程中發現架構與 Profile 不符時，
回傳 `ARCH_FLAW_DETECTED`，觸發 Arch Rollback（見風險 3）。

---

## 風險 6：未知技術棧的 Agent 表現（✅ V2 已實作）

### 問題

```
Profile 指定了 Agent 不熟悉的技術棧（如 Rust + Actix），
Agent 可能產出品質不佳或語法錯誤的程式碼。
→ SE Review 反覆打回，耗盡審查輪次
→ 最終產出仍不可用
→ 使用者信任度下降
```

### 解決方案（V2 已實作：tech_stack_familiarity 標注）

**1. PM 的 Profile 產出時，標注技術棧的「常見程度」：**

```json
{
  "tech_stack_familiarity": "high | medium | low",
  "familiarity_note": "Rust + Actix 為非主流組合，Agent 產出品質可能較低"
}
```

**2. Manager 審查時對非主流技術棧提出警告：**

Manager Prompt 加入：
```
若 tech_stack_familiarity 為 "low"：
- 在審查意見中明確警告使用者
- 建議使用者確認是否接受較高的人工修改比例
- 不因此 REQUEST_CHANGES，但需記錄風險
```

**3. 透過 error_library 累積非主流技術棧的常見錯誤：**

error_library 中針對非主流技術棧的錯誤會自然累積，
後續同技術棧的專案可受益於學習機制。

**4. SE Review 時加強語法正確性審查：**

當 Profile 的 tech_stack_familiarity 為 "low" 時，
SE Review Prompt 額外加入：
```
本專案使用非主流技術棧，請特別注意：
- 語法是否符合該語言/框架的最新版本慣例
- 依賴套件名稱和版本是否正確
- 專案結構是否符合該框架的最佳實踐
```

---

## 強化建議 A：依賴管理（ADDITIONAL_DEPENDENCIES）

### 問題

SE 產生專案設定檔（如 pom.xml、requirements.txt、package.json），
但 PG 實作時才發現需要額外 library。
PG 不能修改 SE 的專案設定檔（契約限制）。

### 解決方案

PG 完成 chunk 後在摘要中標注 additional_dependencies：

```
PG 完成 BookService：3 個方法，2 個測試，self_review=passed，額外依賴=[commons-lang3:3.13.0]
```

Orchestrator 收到後：
1. 讀取現有專案設定檔
2. 依據技術棧格式插入新依賴：
   - Maven：pom.xml `<dependency>`
   - pip：requirements.txt 追加一行
   - npm：package.json `dependencies`
   - dotnet：.csproj `<PackageReference>`
3. 在 iteration_log 記錄「PG 新增依賴：{name}」

---

## 強化建議 B：斷點接續（/team-review --resume）

### 問題

審查超過上限暫停後，人工修改程式碼，
需要直接重新觸發審查，不重跑 PG 修改。

### 解決方案

`/team-review` 支援 `--resume` 旗標：

```
/team-review --resume               ← 從最後失敗的審查步驟繼續
/team-review --resume --skip-se     ← 跳過 SE Review，直接 DBA
/team-review --resume --final-only  ← 只跑 Manager Final Review
```

Orchestrator 行為：

```sql
-- 讀取上次審查狀態，決定從哪裡繼續
SELECT reviewer_agent, verdict, MAX(round) as last_round
FROM review_records
WHERE task_id = ?
GROUP BY reviewer_agent, verdict
ORDER BY created_at DESC;

-- 若 SE 已 APPROVED，跳過 SE，從 DBA 開始
-- 若 DBA 已 APPROVED，直接 Manager Final
-- 若加上 --skip-se，強制跳過 SE 審查
```

---

## 強化建議 C：Notion 同步狀態欄位

### 問題

tasks.status 已更新為 DONE，但 Notion 同步失敗（網路或限流），
導致資料庫與 Notion 不一致，且無法得知哪些任務沒有同步。

### 解決方案

```sql
-- tasks 新增 notion_sync_status
ALTER TABLE tasks
ADD COLUMN notion_sync_status VARCHAR(20) DEFAULT 'PENDING'
AFTER notion_page_id;
-- PENDING | SUCCESS | FAILED

-- 同步失敗時
UPDATE tasks SET notion_sync_status = 'FAILED' WHERE id = ?;

-- /team-sync 重試失敗的任務
SELECT id, slug, name FROM tasks
WHERE notion_sync_status IN ('PENDING', 'FAILED')
AND status = 'DONE';
```

`/team-sync` 指令可手動重試所有失敗的同步：
```
/team-sync              ← 同步所有 PENDING/FAILED 的任務
/team-sync leave-management  ← 只同步指定任務
```

---

## 強化建議 D：Documentation Agent（★ V2 新增）

### 問題

team-build 完成後，產出的專案缺少操作說明文件（README.md），
使用者不知道如何建置、啟動和使用產出的專案。

### 解決方案

在 team-build 步驟 9 新增 Documentation Agent，自動產出 README.md 操作說明文件。

**Documentation Agent 職責：**
- 讀取 profile.json（技術棧資訊）
- 讀取 files.md（檔案清單）
- 讀取 frd.md（功能說明）
- 讀取 spec.md（API 端點清單）
- 讀取 db.md / db.sql（資料庫建置指引，若有）

**產出 README.md 包含：**
1. 專案說明（來自 FRD 摘要）
2. 技術棧（來自 Profile）
3. 環境需求（依語言/框架列出前置條件）
4. 建置步驟（依 build_tool）
5. 執行方式（依 framework）
6. API 端點摘要（來自 SPEC）
7. 資料庫建置（依 database.type，含 DDL 執行指引）
8. 測試執行（依 testing_framework）

此 Agent 在 /team-run 流程中不可跳過。

---

## 最終 Schema 變更彙整（V2 版本）

```sql
-- 1. error_library：加入 error_code，修改 UNIQUE KEY
ALTER TABLE error_library
    ADD COLUMN error_code VARCHAR(50) NOT NULL DEFAULT 'ERR_UNKNOWN' AFTER agent_type,
    DROP INDEX uq_agent_pattern,
    ADD UNIQUE KEY uq_agent_code (agent_type, error_code);

-- 2. spec_artifacts：加入 chunk_id
ALTER TABLE spec_artifacts
    ADD COLUMN chunk_id INT DEFAULT NULL AFTER created_by;

-- 3. tasks：加入 notion_sync_status + project_profile + spec_source
ALTER TABLE tasks
    ADD COLUMN notion_sync_status VARCHAR(20) DEFAULT 'PENDING' AFTER notion_page_id,
    ADD COLUMN project_profile JSON DEFAULT NULL AFTER notion_sync_status,
    ADD COLUMN spec_source VARCHAR(500) DEFAULT NULL AFTER project_profile;

-- 4. review_records：verdict 新增 ARCH_FLAW_DETECTED 值（VARCHAR 不需 ALTER）
-- 新增 arch_flaw_detail 欄位
ALTER TABLE review_records
    ADD COLUMN arch_flaw_detail TEXT DEFAULT NULL AFTER required_changes;
```

---

## 修改後的系統強健度評估

| 風險 | 修改前 | 修改後 |
|------|--------|--------|
| error_library 學習失效 | 高（字串比對不穩定）| 低（標準化 Error Code，通用版涵蓋所有框架）|
| PG Token 爆炸 | 高（中型需求必發生）| 低（Per-Module/Per-Service 分批，適用所有語言）|
| 架構缺陷無路可退 | 高（死胡同）| 低（Arch Rollback）|
| 輸出解析崩潰 | 中（分隔符被汙染）| 低（Write 工具寫檔 + JSON 審查輸出）|
| 技術棧不匹配 | 高（無檢查機制）| ✅ 低（PM 合理性矩陣 + Manager 雙層 Profile 審查）|
| 未知技術棧品質不佳 | 中（無預警機制）| ✅ 低（tech_stack_familiarity 標注 + 加強審查）|
| 依賴管理衝突 | 中（PG 無法加依賴）| 低（additional_dependencies）|
| 審查卡死無法接續 | 中（只能重跑）| 低（--resume 旗標）|
| Notion 同步失聯 | 中（無法得知）| 低（notion_sync_status）|
| 缺少操作說明 | 中（產出不可用）| ✅ 低（Documentation Agent 自動產出 README.md）|

---

## V3 可考慮的改進方向

| 方向 | 說明 | 優先度 |
|------|------|--------|
| 自訂技術棧模板 | 使用者可提供自訂的 Profile 模板，覆蓋預設值 | 中 |
| 多語言混合專案 | 支援前後端不同語言（如 Java 後端 + React 前端 + Python 資料處理）| 中 |
| 專案模板庫 | 預定義常見專案模板（CRUD API、認證系統、電商等），加速 PM 分析 | 低 |
| 漸進式產出 | 支援先產出核心功能，後續再擴充次要功能（分 Sprint） | 中 |
| 自動化測試執行 | team-build / team-review 時自動執行測試並回報結果（已部分實作） | 低 |
| Error Code 自動擴充 | 當 Reviewer 遇到新類型的錯誤，自動提案新增 Error Code | 低 |
| 多資料庫支援 | 同一專案使用多個資料庫（如 MySQL + Redis + Elasticsearch） | 中 |
| CI/CD 整合 | 產出 GitHub Actions / GitLab CI 配置檔 | 低 |
