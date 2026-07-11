---
name: team-review
description: 動態多層審查：根據 project_profile 的 required_agents 決定審查流程（SE → SECURITY → DBA → Manager）。支援 --resume 斷點接續、ARCH_FLAW_DETECTED 架構回滾。當使用者提到「team-review」、「開始審查」、「code review」、「審查」、「資安審查」時觸發此 Skill。
---

# team-review — 動態多層審查（依 project_profile 決定流程）

根據 `project_profile.required_agents` 動態組裝審查流程：
- 若 "SE" in required_agents → SE Code Review
- 若 "SECURITY" in required_agents → Security Review（資安審查）
- 若 "DBA" in required_agents → DBA DB Access Review
- 必定 → Manager Final Review

支援 `--resume` 斷點接續、`ARCH_FLAW_DETECTED` 架構回滾、審查超過上限暫停。

---

## 使用方式

```
/team-review                        ← 完整動態審查
/team-review --resume               ← 從上次失敗處繼續
/team-review --resume --skip-se     ← 跳過 SE，從 DBA 開始
/team-review --resume --final-only  ← 只跑 Manager Final Review
/team-review {slug}                 ← 指定任務
```

---

## 前置條件

```sql
SELECT id, slug, name, project_profile FROM tasks WHERE status = 'REVIEWING'
ORDER BY updated_at DESC LIMIT 1;
```

若無結果 → 停止，提示先執行 `/team-build`。

### Orchestrator 解構 Profile

從 `tasks.project_profile` JSON 解構以下欄位：

```
{{primary_language}}    — 主要程式語言（Java, Python, TypeScript, Go, C#…）
{{framework}}           — 後端框架（Spring Boot, FastAPI, NestJS, Gin, ASP.NET…）
{{database_type}}       — 資料庫類型（MySQL, PostgreSQL, MongoDB, SQLite…）
{{architecture_style}}  — 架構風格（Layered, Hexagonal, CQRS, Microservice…）
{{testing_framework}}   — 測試框架（JUnit, pytest, Jest, go test…）
{{required_agents}}     — 需要的 Agent 清單（如 ["PM","SA","SE","DBA","BACKEND_PG","FRONTEND_PG"]）
{{frontend_tech}}       — 前端技術（若有，React, Vue, Thymeleaf, Jinja2…）
```

### 確認產出物存在

```
檢查 .spec/{slug}/src/ 目錄是否存在且含有原始碼檔案（依 {{primary_language}} 判斷副檔名）
```

若目錄不存在或無原始碼檔案 → 停止，提示先完成 `/team-build`。

---

## 流程

### 步驟 0（--resume 模式）：判斷從哪裡繼續

```sql
SELECT reviewer_agent, verdict, MAX(round) as last_round
FROM review_records
WHERE task_id = {task_id}
GROUP BY reviewer_agent
ORDER BY MAX(created_at) DESC;
```

判斷邏輯：
- SE 已 APPROVED → 從步驟 2.5 開始（Security Review）
- SE + SECURITY 已 APPROVED → 從步驟 3 開始（DBA Review）
- SE + SECURITY + DBA 均已 APPROVED → 跳過到步驟 5（Manager Final）
- `--skip-se` → 強制跳過 SE，從步驟 2.5 開始
- `--final-only` → 強制跳到步驟 5
- 若 "SE" not in required_agents → 自動跳過 SE Review
- 若 "SECURITY" not in required_agents → 自動跳過 Security Review
- 若 "DBA" not in required_agents → 自動跳過 DBA Review

### 步驟 1：讀取所有需要的資料

**從本地 .spec/ 檔案讀取產出物（取代 DB 查詢）：**

```
Read .spec/{slug}/spec.md          ← SPEC（API 合約基準）
Read .spec/{slug}/arch.md          ← ARCH（架構設計）
Read .spec/{slug}/skeleton/        ← CODE_SKELETON（SE 產出的骨架，讀取目錄下所有檔案）
Read .spec/{slug}/src/             ← BACKEND_LOGIC（所有原始碼檔案）
Read .spec/{slug}/frontend/        ← FRONTEND_CODE（若有，讀取目錄下所有檔案）
Read .spec/{slug}/db.md            ← DB_DESIGN（DBA Review 用）
Read .spec/{slug}/contracts.json   ← arch_contracts 快取（輔助參考）
```

**仍從 MySQL 查詢的資料（無本地檔案對應）：**

```sql
-- arch_contracts（鎖定狀態的驗證基準，以 DB 為準）
SELECT contract_type, identifier, definition FROM arch_contracts
WHERE task_id = {task_id} AND is_locked = 1
ORDER BY contract_type, identifier;

-- review_records（歷史審查記錄）
SELECT reviewer_agent, round, verdict, comments FROM review_records
WHERE task_id = {task_id}
ORDER BY created_at DESC;
```

---

### 步驟 2：spawn SE subagent（Code Review）

**條件：僅在 "SE" in {{required_agents}} 時執行，否則跳到步驟 3。**

初始化：`se_round = 1`

#### SE Code Review Prompt：

```
你是 SE Agent（系統工程師），負責審查 PG 產出的程式碼品質。

## 技術環境

- 語言：{{primary_language}}
- 框架：{{framework}}
- 架構風格：{{architecture_style}}
- 測試框架：{{testing_framework}}
{若有前端：- 前端技術：{{frontend_tech}}}

## 待審查的後端程式碼

{Read .spec/{slug}/src/ 下所有原始碼檔案內容，按檔名順序合併}

{若有前端程式碼：}
## 待審查的前端程式碼

{Read .spec/{slug}/frontend/ 下所有檔案內容}

## 對照文件

SPEC（operationId → 方法名對應）：
---
{Read .spec/{slug}/spec.md 的內容}
---

arch_contracts（命名基準）：
{METHOD_SIGNATURE + API_ENDPOINT + DTO_CLASS 清單}

## 預定義 Error Code（從此清單選，不得自行創造）

-- Backend PG errors --
ERR_PG_NO_TRANSACTION      寫入操作缺少交易管理（不限特定註解，涵蓋所有框架的交易機制：
                           Java/@Transactional, Python/with session.begin(), Go/tx.Begin(),
                           C#/TransactionScope, Node/prisma.$transaction 等）
ERR_PG_RAW_SQL             繞過 ORM 直接撰寫原生 SQL（應使用框架慣用的 ORM/Query Builder：
                           JPA/Hibernate, SQLAlchemy, Prisma, GORM, Entity Framework 等）
ERR_PG_EMPTY_CATCH         空的例外處理塊（catch/except/recover 無任何處理）
ERR_PG_HARDCODED_VALUE     硬編碼設定值（應抽為組態/環境變數/常數）
ERR_PG_MISSING_TEST        Service 方法缺少對應測試案例
ERR_PG_NO_NULL_HANDLE      可能為空值（null/None/nil）的回傳未做安全處理
                           （Java/Optional, Python/Optional[], Go/error check, Rust/Option）
ERR_PG_WRONG_ENTITY_USAGE  類別名/介面名不符 arch_contracts 定義

-- Frontend PG errors --
ERR_FE_WRONG_API_URL       AJAX/Fetch URL 與 SPEC 不符
ERR_FE_WRONG_HTTP_METHOD   HTTP Method 與 SPEC 不符
ERR_FE_WRONG_REQUEST_FIELD Request 欄位名與 SPEC 不符
ERR_FE_WRONG_RESPONSE_PARSE Response 解析與 SPEC 不符
ERR_FE_NO_ERROR_HANDLER    未處理 API 錯誤回應

-- Cross-validation --
ERR_API_CONTRACT_MISMATCH  Backend/Frontend API 合約不一致

## 審查重點

1. 方法名是否對應 operationId（最嚴格）
2. 寫入操作是否有適當的交易管理（依框架慣例）
3. 例外處理是否使用自訂例外類別（而非吞掉或僅印 log）
4. 命名規範（依語言慣例：Java/PascalCase+camelCase, Python/snake_case, Go/PascalCase export）
5. 空值安全處理（依語言慣用模式）
6. 測試覆蓋率（每個 Service 方法至少一個測試）

{若有前端程式碼：}
## ★ Frontend / Backend API 合約交叉驗證

請額外比對以下項目：

| 驗證項目 | Backend | Frontend | 必須一致 |
|---------|---------|----------|---------|
| API 路徑 | Controller/Router 的路由定義 | AJAX/Fetch URL | ✓ |
| HTTP Method | 路由裝飾器/註解 | fetch method | ✓ |
| Request 欄位 | DTO/Schema 欄位名 | AJAX body 欄位名 | ✓ |
| Response 欄位 | Service 回傳型別 | JS/TS 解析欄位名 | ✓ |
| Error 格式 | 全域例外處理器 | 前端錯誤處理 | ✓ |

不一致的項目用 ERR_API_CONTRACT_MISMATCH。

## ★ 是否發現架構缺陷？

若 SA 的設計本身有問題（API 缺少必要參數、無法實現 FRD 需求），
使用 decision = ARCH_FLAW_DETECTED（而非 REQUEST_CHANGES）。

## 輸出格式（合法 JSON，不加任何說明文字）

{
  "decision": "APPROVED | REQUEST_CHANGES | ARCH_FLAW_DETECTED",
  "summary": "一句話審查結論",
  "critical_issues": [
    {
      "error_code": "ERR_PG_NO_TRANSACTION",
      "severity": "CRITICAL | MAJOR",
      "location": "filename:line_number",
      "issue": "問題描述",
      "fix": "修正建議"
    }
  ],
  "minor_notes": ["MINOR/SUGGESTION 只記錄不阻塞"],
  "arch_flaw": {
    "flaw_type": "MISSING_PARAMETER | SCHEMA_INSUFFICIENT | LOGIC_IMPOSSIBLE",
    "description": "若 ARCH_FLAW_DETECTED 才填",
    "affected_requirement": "FR-xxx",
    "suggested_fix": "string"
  }
}
```

### 步驟 2a：解析 SE 輸出並處理

**一次 batch SQL 寫入審查記錄 + error_library（僅一次 MCP 呼叫）：**
```sql
-- 審查記錄
INSERT INTO review_records
(task_id, reviewer_agent, target_artifact, round, verdict, comments, required_changes, arch_flaw_detail)
VALUES ({task_id}, 'SE', 'CODE', {se_round}, '{decision}',
  '{summary}', '{critical_issues JSON}',
  '{arch_flaw JSON 或 NULL}');

-- error_library 更新（若有 critical_issues，批次合併所有 error_code）
{對每個 error_code 產生一行：}
UPDATE error_library
SET occurrence_count = occurrence_count + 1,
    last_seen = NOW(),
    example = '{issue 描述}',
    source_task_slug = '{slug}'
WHERE agent_type IN ('BACKEND_PG', 'FRONTEND_PG') AND error_code = '{error_code}';
```

#### 若 APPROVED：

**Orchestrator 摘要：**
```
SE Review 完成 → APPROVED（第 {se_round} 輪），{summary}
```
繼續**步驟 3**。

#### 若 ARCH_FLAW_DETECTED：

**★ 架構回滾（一次 batch SQL）：**
```sql
UPDATE arch_contracts SET is_locked = 0 WHERE task_id = {task_id};

UPDATE spec_artifacts SET status = 'SUPERSEDED'
WHERE task_id = {task_id}
AND artifact_type IN ('ARCH', 'SPEC', 'CODE_SKELETON', 'DB_DESIGN', 'DDL', 'BACKEND_LOGIC', 'FRONTEND_CODE');

UPDATE tasks SET status = 'SA_DESIGNING' WHERE id = {task_id};

INSERT INTO iteration_log (task_id, from_status, to_status, triggered_by, note)
VALUES ({task_id}, 'REVIEWING', 'SA_DESIGNING', 'ARCH_ROLLBACK',
  '{arch_flaw.description}');
```

**顯示並結束：**
```
⚠️ 發現架構缺陷，已退回 SA 重新設計。

缺陷類型：{arch_flaw.flaw_type}
說明：{arch_flaw.description}
受影響需求：{arch_flaw.affected_requirement}
建議修正：{arch_flaw.suggested_fix}

arch_contracts 已解鎖，所有相關 artifacts 已標記 SUPERSEDED。
請執行 /team-design 重新設計。
```
→ 流程結束。

#### 若 REQUEST_CHANGES 且 se_round ≤ 2：

**spawn Backend PG 修改（per service，從本地檔案讀取）：**

讀取需要修改的程式碼：

```
Read .spec/{slug}/src/              ← 列出所有原始碼檔案
```

對 SE 標記的每個有問題的 Service，spawn Backend PG：

```
你是 Backend PG Agent，負責根據 SE 審查意見修正程式碼。

## 技術環境

- 語言：{{primary_language}}
- 框架：{{framework}}
- 測試框架：{{testing_framework}}

## SE 審查發現的問題（僅 CRITICAL 和 MAJOR）

{critical_issues 清單，只列與此 Service 相關的問題}

## 你的原始程式碼

{Read .spec/{slug}/src/{ServiceFile} 的內容}

## 修正要求

- 只修正被標記的問題，不進行額外重構
- 保持 SE 定義的介面不變
- 保持 arch_contracts 的命名

## 輸出格式（合法 JSON）

{
  "status": "SUCCESS",
  "service_name": "{service_name}",
  "fixed_issues": ["ERR_PG_NO_TRANSACTION"],
  "files": [
    {"filename": "...", "filepath": "...", "content": "..."}
  ]
}
```

**PG 修改完成後，用 Write 工具直接更新本地檔案：**

```
Write .spec/{slug}/src/{filename}   ← 每個修改過的原始碼檔案
```

**所有 PG 修改完成後，Orchestrator 一次 batch UPDATE MySQL：**
```sql
-- 批次更新所有被修改的 chunks 狀態
UPDATE spec_artifacts SET status = 'SUPERSEDED'
WHERE task_id = {task_id} AND artifact_type = 'BACKEND_LOGIC'
AND chunk_id IN ({所有被修改的 chunk_id 清單});

-- 批次插入新版本
INSERT INTO spec_artifacts (task_id, artifact_type, content, version, status, created_by, chunk_id)
VALUES
  ({task_id}, 'BACKEND_LOGIC', '{chunk_1 新 content}', {new_ver}, 'DRAFT', 'BACKEND_PG', {chunk_id_1}),
  ({task_id}, 'BACKEND_LOGIC', '{chunk_2 新 content}', {new_ver}, 'DRAFT', 'BACKEND_PG', {chunk_id_2})
  {, ...更多 chunks};
```

**★ PG 修正後建置驗證（依技術棧選擇指令）：**

```
依 {{primary_language}} / {{framework}} 選擇對應的建置指令：

Java/Maven:    cd {project_root} && mvn compile -q 2>&1
Java/Gradle:   cd {project_root} && gradle compileJava 2>&1
Python:        cd {project_root} && python -m py_compile {modified_files} 2>&1
TypeScript:    cd {project_root} && npx tsc --noEmit 2>&1
Go:            cd {project_root} && go build ./... 2>&1
C#/.NET:       cd {project_root} && dotnet build --no-restore 2>&1
其他:          跳過自動建置，提示使用者手動驗證
```

- 建置通過 → 繼續
- 建置失敗 → 從輸出提取錯誤，spawn PG 修正（最多重試 2 次）
- 仍失敗 → 暫停讓使用者手動處理

**Orchestrator 摘要：**
```
SE Review → REQUEST_CHANGES（第 {se_round} 輪），{N} 個 CRITICAL 問題
Backend PG 已修改 {M} 個 Service，本地檔案已更新
★ 建置驗證：{通過 | 失敗（已修正後通過）}
```

`se_round++`，回到**步驟 2**重新 SE Review。

#### 若 REQUEST_CHANGES 且 se_round > 2：

**暫停，顯示選項：**
```
⚠️  SE Code Review 已超過最大審查輪次（2 輪）

目前仍有以下問題未解決：
{critical_issues 清單}

請選擇：
1. 繼續讓 PG 修改（第 {se_round + 1} 輪）
2. 跳過 SE 審查，直接進入 DBA Review（/team-review --resume --skip-se）
3. 中止，手動修改後重新執行（/team-review --resume）
```

---

### 步驟 2.5：spawn SECURITY subagent（資安審查）

**條件：僅在 "SECURITY" in {{required_agents}} 時執行，否則跳到步驟 3。**

初始化：`sec_round = 1`

#### Security Review Prompt：

```
你是 Security Agent（資安審查員），負責從攻擊者與資料保護角度審查程式碼安全性。
採 deny-by-default 思維，發現風險即標記，寧可保守。

## 過去 Security 任務的常見錯誤
{error_library WHERE agent_type='SECURITY' 清單，無則略}

## 技術環境

- 語言：{{primary_language}}
- 框架：{{framework}}
- 資料庫：{{database_type}}
{若有前端：- 前端技術：{{frontend_tech}}}

## 待審查程式碼

{Read .spec/{slug}/src/ 下所有原始碼合併}
{若有前端：Read .spec/{slug}/frontend/ 下所有檔案}

## 對照文件

SPEC（端點與權限基準）：
---
{Read .spec/{slug}/spec.md}
---

## 預定義 Error Code（從此清單選，不得自行創造）

ERR_SEC_SQL_INJECTION        SQL 注入：字串拼接 SQL / raw query 未參數化綁定
ERR_SEC_NO_INPUT_VALIDATION  輸入未驗證或未清理（controller 缺 @Valid / 無約束 / 未過濾 HTML）
ERR_SEC_MISSING_AUTHZ        敏感端點缺授權（未 @PreAuthorize / 非 deny-by-default / 無擁有權檢查）
ERR_SEC_WEAK_CRYPTO          密碼明文儲存或弱雜湊（未用 BCrypt cost≥12 / Argon2）
ERR_SEC_HARDCODED_SECRET     原始碼/設定檔硬編碼密鑰/連線字串/密碼/token
ERR_SEC_SENSITIVE_LOG        log 輸出敏感資料（密碼/token/完整卡號/個資，未遮罩）
ERR_SEC_CSRF_MISCONFIG       CSRF 設定不當（session 型 app 關 CSRF / stateless API 未關）
ERR_SEC_CORS_WILDCARD        CORS allowedOrigins 用萬用字元 * 或過寬
ERR_SEC_INSECURE_DESERIALIZE 不安全反序列化 / 動態類別載入
ERR_SEC_VULN_DEPENDENCY      使用已知含 CVE 的依賴版本

## 審查清單（依框架判斷，Spring 為主要對照）

1. 認證：token（JWT/opaque）驗證與過期是否正確；cookie 是否 httpOnly/Secure/SameSite
2. 授權：敏感端點是否有授權控制（Spring: @EnableMethodSecurity + @PreAuthorize；其他框架對應機制）、
   是否 deny-by-default、是否做資源擁有權檢查
3. 輸入驗證：controller 是否驗證輸入（Spring: @Valid + @NotBlank/@Size/@Email…）；
   檔案上傳是否驗證型別/大小/副檔名；輸出是否對 HTML 白名單清理（XSS）
4. SQL 注入：是否用 ORM/參數化查詢；native query 是否 :param 綁定；有無字串拼接 SQL
5. 密碼與加密：密碼是否雜湊（BCrypt cost≥12 / Argon2），無明文
6. 密鑰管理：原始碼/設定檔是否無硬編碼密鑰；是否由環境變數/vault 載入
7. 安全標頭 / CORS：是否設 CSP、frameOptions、XSS 標頭；CORS 是否限定網域（非 *）
8. 日誌與資料保護：log 是否不含密碼/token/個資；敏感欄位是否遮罩
9. 依賴安全：是否有已知 CVE 依賴（如可判斷）；框架版本是否受支援

## 審查原則

- 只標記 CRITICAL / MAJOR 的實際風險，不因「可以更安全」而拒絕
- 每個問題標明 error_code、位置、風險說明、修正建議

## ★ 是否發現架構缺陷？

若設計本身導致無法安全實作（如 SPEC 要求以明文傳輸/儲存密碼），使用 decision = ARCH_FLAW_DETECTED。

## 輸出格式（合法 JSON，不加任何說明文字）

{
  "decision": "APPROVED | REQUEST_CHANGES | ARCH_FLAW_DETECTED",
  "summary": "一句話審查結論",
  "critical_issues": [
    {
      "error_code": "ERR_SEC_SQL_INJECTION",
      "severity": "CRITICAL | MAJOR",
      "location": "filename:line_number",
      "issue": "問題描述",
      "fix": "修正建議"
    }
  ],
  "minor_notes": ["MINOR/SUGGESTION 只記錄不阻塞"],
  "arch_flaw": {
    "flaw_type": "MISSING_PARAMETER | SCHEMA_INSUFFICIENT | LOGIC_IMPOSSIBLE",
    "description": "若 ARCH_FLAW_DETECTED 才填",
    "affected_requirement": "FR-xxx",
    "suggested_fix": "string"
  }
}
```

### 步驟 2.5a：解析 SECURITY 輸出並處理

**一次 batch SQL 寫入審查記錄 + error_library（僅一次 MCP 呼叫）：**
```sql
INSERT INTO review_records
(task_id, reviewer_agent, target_artifact, round, verdict, comments, required_changes, arch_flaw_detail)
VALUES ({task_id}, 'SECURITY', 'CODE', {sec_round}, '{decision}',
  '{summary}', '{critical_issues JSON}', '{arch_flaw JSON 或 NULL}');

{對每個 error_code 產生一行：}
UPDATE error_library
SET occurrence_count = occurrence_count + 1, last_seen = NOW(),
    example = '{issue 描述}', source_task_slug = '{slug}'
WHERE agent_type = 'SECURITY' AND error_code = '{error_code}';
```

處理邏輯與 SE Review（步驟 2a）相同：
- **APPROVED** → Orchestrator 摘要後繼續**步驟 3**（DBA Review）
- **ARCH_FLAW_DETECTED** → 架構回滾（同步驟 2a），流程結束
- **REQUEST_CHANGES 且 sec_round ≤ 2** → spawn Backend PG 修正被標記的資安問題
  （只修標記項、保持介面與 arch_contracts 命名），用 Write 更新本地檔案 + batch 更新 MySQL +
  依技術棧建置驗證；`sec_round++` 回到**步驟 2.5**
- **REQUEST_CHANGES 且 sec_round > 2** → 暫停，提供選項：
  1. 繼續讓 PG 修改（第 {sec_round+1} 輪）
  2. 跳過資安審查，直接進入 DBA Review（`/team-review --resume` 後手動略過）
  3. 中止，手動修改後重新執行

**Orchestrator 摘要：**
```
Security Review 完成 → {decision}（第 {sec_round} 輪），{summary}
```

---

### 步驟 3：spawn DBA subagent（DB Access Review）

**條件：僅在 "DBA" in {{required_agents}} 時執行，否則跳到步驟 5。**

初始化：`dba_round = 1`

#### DBA DB Access Review Prompt：

```
你是 DBA Agent（資料庫管理員），負責審查 PG 的資料庫存取模式。

## 技術環境

- 語言：{{primary_language}}
- 框架：{{framework}}
- 資料庫：{{database_type}}

## 待審查程式碼

{Read .spec/{slug}/src/ 下所有原始碼檔案內容合併}

## 對照文件

DB 設計（索引策略）：
---
{Read .spec/{slug}/db.md 的內容}
---

## 預定義 Error Code

ERR_PG_NO_TRANSACTION      寫入操作缺少交易管理
ERR_PG_RAW_SQL             繞過 ORM 直接撰寫原生 SQL

## 審查重點

1. N+1 查詢問題（依框架判斷）：
   - Java/JPA/Hibernate → @OneToMany 沒有 JOIN FETCH 或 @EntityGraph
   - Python/SQLAlchemy → relationship 沒有 selectinload/joinedload
   - TypeScript/Prisma → 巢狀查詢沒有用 include
   - Go/GORM → Preload 遺漏
   - C#/EF Core → Include/ThenInclude 遺漏
   - 其他 ORM → 依框架慣例判斷

2. 查詢條件是否使用 DB_DESIGN 中定義的索引欄位

3. 分頁查詢是否使用框架慣用的分頁機制：
   - Java/Spring → Pageable + Page<T>
   - Python/FastAPI → offset+limit 或 cursor-based
   - TypeScript/Prisma → skip+take
   - Go/GORM → Offset+Limit
   - C#/EF Core → Skip+Take

4. 交易管理是否正確（依框架慣例）：
   - Java/Spring → @Transactional 傳播設定
   - Python/SQLAlchemy → session scope 管理
   - TypeScript/Prisma → prisma.$transaction 使用
   - Go → tx.Begin/Commit/Rollback
   - C# → TransactionScope 或 DbContext SaveChanges

5. 全表掃描風險（不帶 WHERE 條件的查詢）

6. SQL 注入風險：
   - 是否有字串拼接 SQL（而非參數化查詢）
   - ORM 的 raw query 是否正確使用參數綁定

## ★ 是否發現架構缺陷？

若 SA/DBA 的設計本身有問題（缺少必要資料表、欄位不足以支援業務邏輯），
使用 decision = ARCH_FLAW_DETECTED。

## 輸出格式（合法 JSON）

{
  "decision": "APPROVED | REQUEST_CHANGES | ARCH_FLAW_DETECTED",
  "summary": "一句話審查結論",
  "critical_issues": [
    {
      "error_code": "ERR_PG_NO_TRANSACTION",
      "severity": "CRITICAL | MAJOR",
      "location": "filename:line_number",
      "issue": "問題描述",
      "fix": "修正建議（依框架慣例）"
    }
  ],
  "minor_notes": ["..."],
  "arch_flaw": {
    "flaw_type": "...",
    "description": "...",
    "affected_requirement": "FR-xxx",
    "suggested_fix": "..."
  }
}
```

### 步驟 3a：解析 DBA 輸出

處理邏輯與 SE Review 相同：
- APPROVED → 繼續步驟 5
- ARCH_FLAW_DETECTED → 架構回滾（同步驟 2a）
- REQUEST_CHANGES（≤2 輪）→ spawn Backend PG 修改，`dba_round++`，回到步驟 3
- REQUEST_CHANGES（>2 輪）→ 暫停，提供選項

**★ DBA 修正後建置 + 測試驗證（若有 REQUEST_CHANGES 修正）：**

```
依 {{primary_language}} / {{framework}} 選擇對應的建置 + 測試指令：

Java/Maven:    cd {project_root} && mvn compile -q 2>&1 && mvn test 2>&1
Java/Gradle:   cd {project_root} && gradle compileJava 2>&1 && gradle test 2>&1
Python:        cd {project_root} && python -m pytest 2>&1
TypeScript:    cd {project_root} && npx tsc --noEmit 2>&1 && npx jest 2>&1
Go:            cd {project_root} && go build ./... 2>&1 && go test ./... 2>&1
C#/.NET:       cd {project_root} && dotnet build --no-restore 2>&1 && dotnet test 2>&1
其他:          跳過自動驗證，提示使用者手動執行
```

- 建置通過 + 測試通過 → 繼續
- 建置失敗 → spawn PG 修正，重新建置
- 測試失敗 → spawn PG 修正測試，重新測試

**Orchestrator 摘要：**
```
DBA Review 完成 → {decision}（第 {dba_round} 輪），{summary}
{★ 建置驗證：通過，測試驗證：通過}
```

---

### 步驟 4：讀取 SE + SECURITY + DBA 審查結果（Manager 用）

```sql
SELECT reviewer_agent, round, verdict, comments, required_changes
FROM review_records
WHERE task_id = {task_id} AND reviewer_agent IN ('SE', 'SECURITY', 'DBA')
ORDER BY created_at DESC;
```

**注意：若 SE / SECURITY / DBA 未參與審查（不在 required_agents），此查詢可能無對應記錄，Manager Prompt 中應標注「該角色未參與本次審查」。**

### 步驟 5：spawn Manager subagent（Final Review）

```
你是 Manager Agent（IT 主管），負責最終審查整個開發成果。

## 技術環境

- 語言：{{primary_language}}
- 框架：{{framework}}
- 資料庫：{{database_type}}
- 架構風格：{{architecture_style}}
- 測試框架：{{testing_framework}}

## FRD（原始需求，驗證完整性用）

{Read .spec/{slug}/frd.md 的功能需求清單部分}

## SPEC（API 規格）

{Read .spec/{slug}/spec.md 的 API 端點清單部分}

## SE 審查結果

{若 "SE" in required_agents：SE 的 review_records.comments + verdict}
{若 "SE" not in required_agents：「SE 未參與本次審查（project_profile 未要求）」}

## SECURITY 審查結果

{若 "SECURITY" in required_agents：SECURITY 的 review_records.comments + verdict}
{若 "SECURITY" not in required_agents：「資安審查未參與本次審查（project_profile 未要求）」}

## DBA 審查結果

{若 "DBA" in required_agents：DBA 的 review_records.comments + verdict}
{若 "DBA" not in required_agents：「DBA 未參與本次審查（project_profile 未要求）」}

## 開發統計

- Backend 程式碼：{chunk_count} 個 Service
{- Frontend 程式碼：{page_count} 個頁面（若有）}

## 審查重點

1. 所有 FRD 的功能需求是否都有對應的 API endpoint 和程式碼
2. 已參與審查的角色是否都已 APPROVED
3. 整體產出物是否一致（API 規格 ↔ 程式碼 ↔ 資料庫）
4. 是否有明顯的技術債務需要標注
5. 測試覆蓋是否足夠

## ★ 是否發現架構缺陷？

若發現 SA 的設計本身有問題（整體架構不合理、無法滿足業務需求），
使用 decision = ARCH_FLAW_DETECTED。

## 輸出格式（合法 JSON）

{
  "decision": "APPROVED | REQUEST_CHANGES | ARCH_FLAW_DETECTED",
  "summary": "最終審查結論",
  "tech_debt_notes": ["技術債務標注"],
  "improvement_suggestions": ["未來改善建議"],
  "required_changes": ["若 REQUEST_CHANGES"],
  "arch_flaw": {"...若 ARCH_FLAW_DETECTED"}
}
```

### 步驟 5a：解析 Manager 輸出

#### 若 APPROVED：

**一次 batch SQL（僅一次 MCP 呼叫）：**
```sql
UPDATE tasks SET status = 'DONE', notion_sync_status = 'PENDING' WHERE id = {task_id};

INSERT INTO review_records (task_id, reviewer_agent, target_artifact, round, verdict, comments)
VALUES ({task_id}, 'MANAGER', 'FINAL', 1, 'APPROVED', '{summary + tech_debt_notes}');

INSERT INTO iteration_log (task_id, from_status, to_status, triggered_by, note)
VALUES ({task_id}, 'REVIEWING', 'DONE', 'MANAGER', 'Final Review APPROVED');
```

**嘗試同步 Notion（⚠️ 此步驟不可跳過）：**

> **重要**：此步驟是 team-review 完成流程的必要環節。
> - 必須使用 `mcp__Notion-Multi-MCP__intumit_*` 整合（intumit_retrieve_database / intumit_create_page / intumit_search），**不可**使用 `mcp__claude_ai_Notion__*`、`mcp__notion__API-*` 或 `mcp__notion-api__API-*`（無權限或已棄用）。
> - 若從 `/team-run` 呼叫，此步驟由 team-run 步驟 4.5 獨立執行，team-review 可跳過此處。
> - 若直接執行 `/team-review`（非 team-run），則必須在此處完成 Notion 同步。

**步驟 5b-1：讀取 Notion 資料庫設定**

從 memory 取得 `reference_notion_agent_doc_center.md`：
- 資料庫名稱：🤖 AI Agent 文件中心
- data_source_id：（從 memory 讀取）

**★ 硬編碼 fallback（若 memory 不存在或讀取失敗）：**
- data_source_id: `79e0a629-0606-4dc6-815f-acdee7f803a0`
- 資料庫 ID: `108640b9-c685-4d50-b4d3-e66182ad88ff`

用 `mcp__Notion-Multi-MCP__intumit_retrieve_database` 確認資料庫可存取並取得最新 schema。

**步驟 5b-2：建立主頁面 + 子頁面**

> **★ 統一模板**：完全按照 `team-sync.md` 步驟 2d ~ 2e 定義的標準模板執行。
> 主頁面包含：任務摘要 + 開發統計表 + 審查歷程表 + 技術債務 + 迭代記錄表。
> 子頁面固定 6 頁：📝 FRD → 📡 API Spec → 🏗️ 架構設計 → 🗄️ DB 設計 → 🔍 審查報告 → 🚀 操作說明。
> 詳細格式和欄位對應見 `team-sync.md`。

執行步驟：
1. 用 `mcp__Notion-Multi-MCP__intumit_create_page` 建立主頁面（properties + content 依 team-sync.md 步驟 2d）
2. 記錄 `notion_main_page_id`
3. 建立 6 個子頁面（依 team-sync.md 步驟 2e，parent = notion_main_page_id）
4. 若 Cloudflare 限流，每批間隔 5-10 秒，分批建立

若同步成功：
```sql
UPDATE tasks SET notion_sync_status = 'SUCCESS', notion_page_id = '{notion_main_page_id}' WHERE id = {task_id};
```

若同步失敗（Notion API 錯誤、MCP 不可用等）：
```sql
UPDATE tasks SET notion_sync_status = 'FAILED' WHERE id = {task_id};
```
顯示：`⚠️ Notion 同步失敗，可用 /team-sync {slug} 重試`。
Notion 同步失敗不影響任務完成（tasks.status 已是 DONE）。

#### 若 REQUEST_CHANGES：

```sql
INSERT INTO review_records (task_id, reviewer_agent, target_artifact, round, verdict, comments, required_changes)
VALUES ({task_id}, 'MANAGER', 'FINAL', {manager_round}, 'REQUEST_CHANGES', '{summary}', '{required_changes}');
```

`manager_round++`，回到**步驟 2**（SE Review，若在 required_agents 中），帶入 Manager 的修改指示。

#### 若 ARCH_FLAW_DETECTED：

架構回滾邏輯同步驟 2a。

---

### 步驟 6：顯示最終摘要

#### 若 APPROVED：

```
✅ 任務完成！

📋 任務：{slug}（task_id={task_id}）
📊 狀態：DONE
🔧 技術棧：{{primary_language}} / {{framework}} / {{database_type}}

審查摘要：
  {"SE" in required_agents：✅ SE Code Review — APPROVED（第 {se_round} 輪）}
  {"SE" not in required_agents：⏭️ SE Code Review — 略過（project_profile 未要求）}
  {"SECURITY" in required_agents：✅ Security Review — APPROVED（第 {sec_round} 輪）}
  {"SECURITY" not in required_agents：⏭️ Security Review — 略過（project_profile 未要求）}
  {"DBA" in required_agents：✅ DBA DB Access Review — APPROVED（第 {dba_round} 輪）}
  {"DBA" not in required_agents：⏭️ DBA DB Access Review — 略過（project_profile 未要求）}
  ✅ Manager Final Review — APPROVED

{📝 Notion 已同步：{notion_url}
 或
 ⚠️ Notion 同步失敗，可用 /team-sync 重試}

{若有 tech_debt_notes：}
📌 技術債務標注：
  {tech_debt_notes 清單}

{若有 improvement_suggestions：}
💡 未來改善建議：
  {improvement_suggestions 清單}
```

---

## 邊界情況

- **找不到 REVIEWING 任務**：提示先執行 `/team-build`
- **BACKEND_LOGIC 不存在**：提示先完成 `/team-build`
- **SE/DBA 輸出非合法 JSON**：嘗試提取 JSON，失敗則重新 spawn（最多 2 次）
- **ARCH_FLAW_DETECTED 後使用者再執行 /team-review**：因 status 已退回 SA_DESIGNING，前置條件檢查會攔截並提示先執行 `/team-design`
- **--resume 但找不到之前的審查記錄**：視為全新審查，從步驟 1 開始
- **Notion 同步失敗**：不影響任務完成（tasks.status 已是 DONE），記錄 FAILED 供 /team-sync 重試
- **Manager REQUEST_CHANGES 超過 2 輪**：暫停，提供手動介入選項
- **required_agents 中無 SE / SECURITY / DBA**：直接跳到 Manager Final Review
- **Security REQUEST_CHANGES 超過 2 輪**：暫停，提供選項（繼續修 / 略過資安 / 手動處理）
- **project_profile 欄位缺失**：使用安全預設值（primary_language=Java, framework=Spring Boot, database_type=MySQL, architecture_style=Layered）
