# Step 6：試跑情境與驗收
## 目標

定義 9 個手動試跑情境，驗證整個 team-workflow Skill 套件在各種技術棧與情況下的行為是否符合預期。

> **注意：** 這裡沒有 pytest，改為「人工試跑腳本」——每個情境描述如何操作、預期看到什麼輸出。

---

## 試跑前置準備

### 環境設定

```bash
# 1. 確認 Claude Code 已登入訂閱
# 2. 設定 Agent Teams 環境變數（team-build 需要）
export CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1

# 3. 準備一個測試用的空專案目錄
mkdir ~/test-project && cd ~/test-project
git init
echo "# Test Project" > README.md
```

### 確認 Skill 已安裝

```bash
ls ~/.claude/commands/
# 應看到：team-start.md team-design.md team-build.md team-review.md team-run.md team-status.md team-sync.md
```

---

## 情境 1：Happy Path — Java Web App（MySQL）

**目的：** 驗證傳統 Java Web App 完整流程從頭到尾正常執行

**執行步驟：**

```
步驟 1：
/team-start "建立員工請假管理系統，支援請假申請、主管審批、假期餘額查詢"

→ PM 自動分析需求，產出 profile.json 和 frd.md
→ profile.json 應包含：
    project_type = "web-app"
    primary_language = "java"
    framework = "spring-boot"
    database.type = "mysql"
    frontend.needed = true
    required_agents = ["PM", "SA", "DBA", "SE", "PG", "FRONTEND_PG"]

步驟 2：等待 PM + Manager 完成
→ 觀察：.spec/leave-management/profile.json 是否建立
→ 觀察：.spec/leave-management/frd.md 是否建立
→ 觀察：frd.md 末尾是否有 Manager 審查意見（APPROVED）

步驟 3：
/team-design

→ 等待 SA + Manager 完成
→ 觀察：spec.md + arch.md 是否建立

步驟 4：
/team-build

→ 等待 DBA + SE（並行）+ PG + Frontend PG 完成
→ 觀察：db.md + db.sql 是否存在
→ 觀察：src/ 下是否有後端程式碼骨架
→ 觀察：前端程式碼是否產出

步驟 5：
/team-review

→ 等待 SE + DBA + Manager 三層審查
→ 觀察：review_records 是否有三個區塊
```

**驗收清單：**

```
.spec/leave-management/
├── profile.json       ✓ 包含完整的 Project Profile
│                      ✓ primary_language = "java"
│                      ✓ framework = "spring-boot"
│                      ✓ database.type = "mysql"
│                      ✓ required_agents 包含所有必要角色
├── frd.md             ✓ 包含 FR-001 ~ FR-00N，每個有驗收條件
│                      ✓ Manager 審查：APPROVED
├── spec.md            ✓ 包含所有 API 端點定義
│                      ✓ Manager 審查：APPROVED
├── arch.md            ✓ 包含完整模組清單和介面定義
├── contracts.json     ✓ 包含所有架構契約
├── db.md              ✓ 使用 MySQL 語法（VARCHAR, AUTO_INCREMENT, NOW()）
├── db.sql             ✓ 可在 MySQL 執行的 DDL
├── files.md           ✓ 所有產出檔案清單
└── log.md             ✓ 記錄每個階段

src/ 下：
├── pom.xml            ✓ 包含 mysql-connector-j 依賴
├── *Controller.java   ✓ 有 API 文件註解，方法有骨架
├── *Service.java      ✓ Interface 定義
├── *ServiceImpl.java  ✓ 業務邏輯實作，有交易管理（@Transactional）
├── *Repository.java   ✓ 有自訂查詢方法
├── *Entity.java       ✓ ORM 映射正確
└── *Test.java         ✓ 單元測試

MySQL 記錄：
├── tasks              ✓ status = 'DONE'
│                      ✓ project_profile JSON 完整
├── spec_artifacts     ✓ FRD + SPEC + ARCH + DB_DESIGN + DDL + BACKEND_LOGIC
├── arch_contracts     ✓ 全部 is_locked = 1
└── review_records     ✓ SE + DBA + MANAGER 記錄
```

---

## 情境 2：Happy Path — CLI 工具（無資料庫）

**目的：** 驗證無資料庫的 CLI 工具完整流程，確認動態組隊正確排除不需要的 Agent

**執行步驟：**

```
步驟 1：
/team-start --spec path/to/cli-spec.md

→ PM 讀取 SPEC，產出 Profile：
    project_type = "cli-tool"
    primary_language = "powershell"
    framework = "none"
    database.needed = false
    frontend.needed = false
    build_tool = "none"
    architecture_style = "script-collection"
    testing_framework = "pester"
    required_agents = ["PM", "SA", "SE", "PG"]

步驟 2：等待 PM + Manager 完成
→ 觀察：profile.json 中 database.needed = false
→ 觀察：required_agents 不包含 "DBA" 和 "FRONTEND_PG"

步驟 3：
/team-design

→ SA 設計模組結構（無 API 端點，改為 CLI 指令介面）
→ arch.md 應包含：模組定義、指令介面、參數規格
→ contracts.json 使用 MODULE_INTERFACE / FUNCTION_SIGNATURE（非 OOP 類型）
→ 不應出現 RESTful API 相關內容

步驟 4：
/team-build

→ 只有 SE + PG 被 spawn（無 DBA、無 Frontend PG）
→ 觀察：不產出 db.md / db.sql
→ 觀察：產出 PowerShell 腳本檔案（.ps1）
→ 觀察：跳過編譯驗證（build_tool = none）

步驟 5：
/team-review

→ SE Review + Manager Final Review（無 DBA Review）
→ review_records 只有 SE + Manager 兩個區塊
```

**驗收清單：**

```
.spec/{slug}/
├── profile.json       ✓ database.needed = false
│                      ✓ frontend.needed = false
│                      ✓ primary_language = "powershell"
│                      ✓ architecture_style = "script-collection"
│                      ✓ required_agents = ["PM", "SA", "SE", "PG"]
├── frd.md             ✓ 功能需求以 CLI 指令為單位
├── spec.md            ✓ 指令介面定義（非 API 端點）
├── arch.md            ✓ 模組結構（非 Controller/Service 分層）
├── contracts.json     ✓ MODULE_INTERFACE + FUNCTION_SIGNATURE
├── files.md           ✓ 產出檔案清單
└── log.md             ✓ 記錄「跳過 DBA」「跳過 Frontend PG」

src/ 下：
├── *.ps1              ✓ PowerShell 腳本
├── *.Tests.ps1        ✓ Pester 測試
└── 無 db.sql          ✓ 未產出資料庫相關檔案
```

---

## 情境 3：Happy Path — Python API（PostgreSQL）

**目的：** 驗證 Python 技術棧完整流程，確認非 Java 技術棧的正確產出

**執行步驟：**

```
步驟 1：
/team-start "建立 REST API 服務，管理書籍資料 CRUD，使用 Python FastAPI 和 PostgreSQL"

→ PM 產出 Profile：
    project_type = "api-service"
    primary_language = "python"
    framework = "fastapi"
    database.type = "postgres"
    database.needed = true
    frontend.needed = false
    build_tool = "pip"
    architecture_style = "layered"
    testing_framework = "pytest"
    required_agents = ["PM", "SA", "DBA", "SE", "PG"]

步驟 2：等待 PM + Manager 完成
→ 觀察：profile.json 中技術棧為 python + fastapi + postgres

步驟 3：
/team-design

→ SA 設計 RESTful API 架構
→ arch.md 使用 Python 慣例（snake_case 命名、module 結構）
→ 分層：Router → Service → Repository → Model

步驟 4：
/team-build

→ DBA 產出 PostgreSQL DDL（SERIAL, TIMESTAMP, TEXT）+ SQLAlchemy Model 定義
→ SE 產出 requirements.txt + router + service 骨架
→ PG 實作業務邏輯
→ pip install 驗證通過

步驟 5：
/team-review

→ SE + DBA + Manager 三層審查
→ SE 使用通用 Error Code（ERR_PG_NO_TRANSACTION 涵蓋 session.begin() 等）
```

**驗收清單：**

```
.spec/{slug}/
├── profile.json       ✓ primary_language = "python"
│                      ✓ framework = "fastapi"
│                      ✓ database.type = "postgres"
├── db.md              ✓ 使用 PostgreSQL 語法（SERIAL, TIMESTAMP, TEXT）
├── db.sql             ✓ 可在 PostgreSQL 執行的 DDL
├── arch.md            ✓ 使用 Python 模組結構（router / service / model）
│                      ✓ snake_case 命名慣例
├── contracts.json     ✓ ENTITY_CLASS + SERVICE_INTERFACE + METHOD_SIGNATURE
└── log.md             ✓ 記錄每個階段

src/ 下：
├── requirements.txt   ✓ 包含 fastapi, uvicorn, sqlalchemy, psycopg2 等
├── *_router.py        ✓ FastAPI Router 定義
├── *_service.py       ✓ 業務邏輯（使用 SQLAlchemy Session + transaction）
├── *_model.py         ✓ SQLAlchemy Model
└── *_test.py          ✓ pytest 測試
```

---

## 情境 4：模糊需求處理

**目的：** 驗證 PM 遇到模糊需求時不中斷，而是做合理假設並預設技術棧

**執行步驟：**

```
/team-start "做一個系統"
```

**預期行為：**

```
✓ PM 不中斷流程，不回問使用者
✓ PM 根據需求推導合理的 Project Profile
✓ ★ profile.json 預設為 Java 17 + Spring Boot + Maven + MySQL（因未指定語言）
✓ frd.md 的「假設條件」區塊包含至少 3 個假設
  例如：「假設這是一個 Web 系統」「假設需要使用者登入」
✓ profile.json 技術棧選擇合理且相容
✓ Manager 審查時可能 REQUEST_CHANGES，要求 PM 補充更具體的功能描述
✓ PM 第二輪修改後，補充更多假設或從「系統」推導合理功能
✓ 流程不卡死，最多 2 輪後呈現給使用者確認
```

**驗收點：**
- frd.md 有產出（不是空白）
- profile.json 有產出，預設使用 java + spring-boot + mysql
- 假設條件區塊包含具體假設，而非「需求不明確」
- 不出現「我需要更多資訊才能繼續」的停止訊息

---

## 情境 5：Manager 打回需求，PM 修改

**目的：** 驗證審查迴圈正常運作

**設定方式（模擬 Manager 嚴格審查）：**

在 `team-start.md` 的 Manager Prompt 中，測試時臨時加入：
```
審查此次需求時，必須找到至少一個 REQUEST_CHANGES 的理由（用於測試）。
```

**執行步驟：**

```
/team-start "建立使用者管理系統（CRUD）"
```

**預期行為：**

```
輪次 1：
  ✓ PM 產出 frd.md + profile.json（第一版）
  ✓ Manager 審查：REQUEST_CHANGES（帶具體修改要求）
  ✓ review_records 寫入 Manager 審查記錄
  ✓ error_library 更新對應的 error_code occurrence_count
  ✓ PM 自動修改，產出 frd.md（第二版，覆蓋更新）
  ✓ Manager 重審：APPROVED
  ✓ log.md 記錄「PM 審查輪次：2」
```

**驗收點：**
- frd.md 只有一份（PM 覆蓋修改，不產出多個版本）
- review_records 有第 1 輪 REQUEST_CHANGES + 第 2 輪 APPROVED
- error_library 中對應的 error_code occurrence_count 已增加
- log.md 記錄了修改輪次

---

## 情境 6：動態組隊驗證

**目的：** 驗證 required_agents 不同時，team-build 和 team-review 正確調整行為

**執行步驟（分三個子情境）：**

```
情境 6A：CLI 工具（無資料庫、無前端）

Profile：
  required_agents = ["PM", "SA", "SE", "PG"]

/team-build 預期行為：
  ✓ 只 spawn SE + PG
  ✓ 不 spawn DBA（無資料庫）
  ✓ 不 spawn Frontend PG（無前端）
  ✓ 不產出 db.md / db.sql
  ✓ 跳過編譯驗證（若 build_tool = none）

/team-review 預期行為：
  ✓ 只有 SE Review + Manager Final Review
  ✓ 不出現 DBA Review 區塊
```

```
情境 6B：全端 Web App（含資料庫 + 前端）

Profile：
  required_agents = ["PM", "SA", "DBA", "SE", "PG", "FRONTEND_PG"]

/team-build 預期行為：
  ✓ spawn DBA + SE（並行）
  ✓ spawn PG（後端業務邏輯）
  ✓ spawn Frontend PG（前端頁面）
  ✓ 產出完整的前後端程式碼

/team-review 預期行為：
  ✓ SE Review + DBA Review + Manager Final Review
  ✓ 前後端 API 合約交叉驗證
```

```
情境 6C：純 API 服務（含資料庫、無前端）

Profile：
  required_agents = ["PM", "SA", "DBA", "SE", "PG"]

/team-build 預期行為：
  ✓ spawn DBA + SE（並行）
  ✓ spawn PG（後端業務邏輯）
  ✓ 不 spawn Frontend PG
  ✓ 不產出前端程式碼

/team-review 預期行為：
  ✓ SE Review + DBA Review + Manager Final Review
  ✓ 不出現前端相關審查
```

**驗收點：**
- 三個子情境中，team-build 只 spawn profile.json 中 required_agents 列出的 Agent
- 不存在於 required_agents 中的 Agent 不被呼叫，也不產出對應的產物
- review_records 的審查記錄與 required_agents 一致

---

## 情境 7：PG 被 SE 審查打回並修正

**目的：** 驗證 SE Code Review → PG 修改 → SE 重審的迴圈

**設定方式：**

在 `team-build.md` 的 PG Prompt 中，測試時臨時加入：
```
（測試用）產出業務邏輯時，故意在寫入操作上不加交易管理。
```

**執行步驟：**

```
# 完成到 /team-build 後
/team-review
```

**預期行為：**

```
輪次 1：
  ✓ SE 審查：REQUEST_CHANGES
  ✓ review_records 包含 CRITICAL 問題：
    error_code = "ERR_PG_NO_TRANSACTION"
    「寫入操作缺少交易管理」（通用描述，不限特定框架註解）
  ✓ PG 自動修改：加上適當的交易管理機制
    （Java/@Transactional, Python/session.begin(), TypeScript/prisma.$transaction 等）
  ✓ 修正後建置驗證（依技術棧）

輪次 2：
  ✓ SE 重審：APPROVED
  ✓ review_records 追加第 2 輪 APPROVED
  ✓ 流程繼續進入 DBA Review（若 required_agents 包含 DBA）
```

**驗收點：**
- review_records 有「第 1 輪：REQUEST_CHANGES」+ 「第 2 輪：APPROVED」
- error_library 中 ERR_PG_NO_TRANSACTION 的 occurrence_count 已增加
- 最終程式碼有正確的交易管理
- review_records 的 SE 區塊不超過 2 輪就通過

---

## 情境 8：審查超過上限，升級人工介入

**目的：** 確認審查迴圈不會無限循環，超過上限正確暫停

**設定方式：**

在 `team-review.md` 的 SE Review Prompt 中，測試時加入：
```
（測試用）無論程式碼品質如何，都回傳 REQUEST_CHANGES，共 3 次。
```

**執行步驟：**

```
/team-review
```

**預期行為：**

```
輪次 1：SE 審查 → REQUEST_CHANGES
  → PG 修改

輪次 2：SE 審查 → REQUEST_CHANGES（第 2 次）
  → PG 修改

輪次 3：SE 審查 → REQUEST_CHANGES（第 3 次，超過上限）
  → 系統暫停，顯示以下訊息：

  ─────────────────────────────────────────
  ⚠️  SE Code Review 已超過最大審查輪次（2 輪）

  目前仍有以下問題未解決：
  {critical_issues 清單}

  請選擇：
  1. 繼續讓 PG 修改（第 3 輪）
  2. 跳過 SE 審查，直接進入 DBA Review
  3. 中止，手動修改後重新執行 /team-review
  ─────────────────────────────────────────
```

**驗收點：**
- 確實在第 3 次 REQUEST_CHANGES 後暫停，不繼續迴圈
- 暫停訊息包含具體的問題清單
- 提供使用者三個明確選項

---

## 情境 9：--spec 模式（★ V2 新增）

**目的：** 驗證 SPEC 檔案模式，PM 能從檔案中解析需求和技術棧

**準備 SPEC 檔案：**

建立 `~/test-spec.md`：
```markdown
# 圖書管理 API

## 技術需求
- 語言：Python 3.11
- 框架：FastAPI
- 資料庫：PostgreSQL 15
- 無前端畫面

## 功能需求
1. 書籍 CRUD
2. 作者管理
3. 書籍搜尋（依標題、作者、ISBN）
4. 借閱記錄管理
```

**執行步驟：**

```
步驟 1：
/team-start --spec ~/test-spec.md

→ PM 讀取 SPEC 檔案內容
→ PM 解析出技術棧：python + fastapi + postgres
→ PM 產出 profile.json：
    project_type = "api-service"
    primary_language = "python"
    framework = "fastapi"
    database.type = "postgres"
    database.needed = true
    frontend.needed = false
    required_agents = ["PM", "SA", "DBA", "SE", "PG"]
→ PM 產出 frd.md：包含 SPEC 中列出的所有功能需求

步驟 2：等待 PM + Manager 完成
→ 觀察：profile.json 的技術棧來自 SPEC 檔案指定（非預設 Java）
→ 觀察：frd.md 的功能需求對應 SPEC 的功能清單
→ 觀察：Manager 審查 Profile 合理性
```

**驗收清單：**

```
.spec/{slug}/
├── profile.json       ✓ primary_language = "python"（來自 SPEC 指定）
│                      ✓ framework = "fastapi"（來自 SPEC 指定）
│                      ✓ database.type = "postgres"（來自 SPEC 指定）
│                      ✓ frontend.needed = false（SPEC 明確說無前端）
│                      ✓ required_agents 不含 FRONTEND_PG
├── frd.md             ✓ 包含：書籍 CRUD、作者管理、搜尋、借閱記錄
│                      ✓ 每個功能有驗收條件
│                      ✓ Manager 審查：APPROVED
└── log.md             ✓ 記錄 SPEC 檔案來源路徑

MySQL：
├── tasks.spec_source  ✓ 記錄 SPEC 檔案路徑
└── tasks.project_profile ✓ 技術棧來自 SPEC 解析
```

---

## 試跑結果記錄表

每次試跑後在此記錄結果：

| 情境 | 日期 | 結果 | 問題記錄 |
|------|------|------|---------|
| 1. Happy Path — Java Web App (MySQL) | - | - | - |
| 2. Happy Path — CLI 工具（PowerShell, 無資料庫）| - | - | - |
| 3. Happy Path — Python API (PostgreSQL) | - | - | - |
| 4. 模糊需求處理（預設 Java + Spring Boot）| - | - | - |
| 5. Manager 打回 PM | - | - | - |
| 6a. 動態組隊 — CLI 工具 | - | - | - |
| 6b. 動態組隊 — 全端 Web App | - | - | - |
| 6c. 動態組隊 — 純 API 服務 | - | - | - |
| 7. SE 打回 PG（通用 Error Code）| - | - | - |
| 8. 審查超過上限 | - | - | - |
| 9. --spec 模式（SPEC 檔案解析）| - | - | - |

---

## 效能基準（預期耗時）

在 Claude Code 訂閱環境下，Happy Path 的預期耗時：

| 階段 | 預期時間 |
|------|---------|
| /team-start（PM + Manager）| 1-2 分鐘 |
| /team-design（SA + Manager）| 2-3 分鐘 |
| /team-build（DBA + SE 並行 + PG）| 5-8 分鐘 |
| /team-review（SE + DBA + Manager）| 3-5 分鐘 |
| **全程 Happy Path** | **~15 分鐘** |
| **全程 /team-run 一鍵到底** | **~12 分鐘**（省去使用者等待）|

> **備註：** CLI 工具等無資料庫的專案，team-build 階段因跳過 DBA，預期耗時可縮短 1-2 分鐘。

---

## 驗收條件

- [ ] 情境 1 Java Web App 全程完成，profile.json 正確識別技術棧，所有 .spec/ 檔案格式正確
- [ ] 情境 2 CLI 工具全程完成，動態組隊正確跳過 DBA 和 Frontend PG，產出 PowerShell 腳本
- [ ] 情境 3 Python API 全程完成，產出符合 Python/FastAPI/PostgreSQL 慣例
- [ ] 情境 4 PM 不中斷流程，未指定語言時預設 Java + Spring Boot，profile.json 技術棧合理
- [ ] 情境 5 審查迴圈正常運作，review_records 正確記錄，error_library 更新
- [ ] 情境 6 三個子情境的動態組隊行為均正確（spawn 的 Agent 與 required_agents 一致）
- [ ] 情境 7 PG 修改後通過 SE 重審，交易管理正確加上，Error Code 為通用版
- [ ] 情境 8 超過上限時正確暫停，提供使用者選項
- [ ] 情境 9 --spec 模式能正確讀取 SPEC 檔案，PM 解析出技術棧並產出合理的 Profile
- [ ] 至少覆蓋 3 種不同技術棧（Java、Python、PowerShell）的完整流程驗證
- [ ] /team-run 一鍵到底模式在至少 1 個情境中驗證通過
- [ ] /team-status 在完成任務後能正確顯示所有資訊
