---
name: team-sync
description: 手動同步 MySQL 中的任務資料到 Notion，支援重試失敗的同步。當使用者提到「team-sync」、「同步 Notion」、「同步到 Notion」、「重試同步」時觸發此 Skill。
---

# team-sync — 同步到 Notion

將 MySQL 中已完成（或指定）的任務資料同步到 Notion，建立任務頁面和子頁面。
支援重試失敗的同步、指定任務同步、全量同步。

---

## 使用方式

```
/team-sync                    ← 同步所有 PENDING 或 FAILED 的任務
/team-sync {slug}             ← 只同步指定任務（不限狀態）
/team-sync --all              ← 重新同步所有 DONE 的任務（含已 SUCCESS）
```

---

## 前置條件

- Notion MCP 已連線
- **⚠️ 必須使用 `mcp__Notion-Multi-MCP__intumit_*` 整合**（intumit_retrieve_database / intumit_create_page / intumit_search / intumit_update_page）
- **不可**使用 `mcp__claude_ai_Notion__*`、`mcp__notion__API-*` 或 `mcp__notion-api__API-*`（無權限或已棄用）
- 從 memory 讀取 `reference_notion_agent_doc_center.md` 取得資料庫 data_source_id
- **★ 硬編碼 fallback（若 memory 不存在或讀取失敗）：**
  - data_source_id: `79e0a629-0606-4dc6-815f-acdee7f803a0`
  - 資料庫 ID: `108640b9-c685-4d50-b4d3-e66182ad88ff`
- 若以上皆失敗，用 `mcp__Notion-Multi-MCP__intumit_search` 搜尋「AI Agent 文件中心」取得資料庫

---

## 流程

### 步驟 1：查詢待同步任務

#### 預設模式（無參數）：
```sql
SELECT id, slug, name, status, project_profile,
       notion_page_id, notion_sync_status, created_at
FROM tasks
WHERE notion_sync_status IN ('PENDING', 'FAILED') AND status = 'DONE'
ORDER BY created_at;
```

#### 指定 slug：
```sql
SELECT id, slug, name, status, project_profile,
       notion_page_id, notion_sync_status, created_at
FROM tasks WHERE slug = '{slug}';
```

#### --all 模式：
```sql
SELECT id, slug, name, status, project_profile,
       notion_page_id, notion_sync_status, created_at
FROM tasks WHERE status = 'DONE'
ORDER BY created_at;
```

若無結果 → 顯示「沒有待同步的任務」並結束。

#### 1b. 解構 project_profile

從查詢結果的 `project_profile` JSON 欄位解構以下資訊，供後續步驟使用：

```
profile = JSON_PARSE(task.project_profile)

primary_language   = profile.primary_language        -- 如 "java", "python", "typescript"
framework          = profile.framework               -- 如 "spring-boot", "fastapi", "express"
architecture_style = profile.architecture_style      -- 如 "layered", "modular", "microservices"
db_type            = profile.database.type           -- 如 "mysql", "postgres", "none"
db_needed          = profile.database.needed         -- true / false
frontend_tech      = profile.frontend.tech           -- 如 "react", "vue", "none"
frontend_needed    = profile.frontend.needed         -- true / false
required_agents    = profile.required_agents         -- 如 ["PM","SA","SE","DBA","PG"]
project_type       = profile.project_type            -- 如 "web-app", "cli-tool"
build_tool         = profile.build_tool              -- 如 "maven", "npm"
testing_framework  = profile.testing_framework       -- 如 "junit", "pytest"
```

### 步驟 2：對每個任務執行同步

```
for each task in task_list:
```

#### 2a. 讀取此任務的所有 artifacts

```sql
SELECT artifact_type, content, version, status, created_by, chunk_id
FROM spec_artifacts
WHERE task_id = {task_id} AND status != 'SUPERSEDED'
ORDER BY artifact_type, chunk_id, version DESC;
```

#### 2b. 讀取審查記錄

```sql
SELECT reviewer_agent, target_artifact, round, verdict, comments, required_changes, created_at
FROM review_records
WHERE task_id = {task_id}
ORDER BY created_at;
```

#### 2c. 讀取迭代記錄

```sql
SELECT from_status, to_status, triggered_by, note, created_at
FROM iteration_log
WHERE task_id = {task_id}
ORDER BY created_at;
```

#### 2d. 建立或更新 Notion 頁面

> **⚠️ 統一頁面模板**：所有任務的 Notion 頁面必須遵循以下標準格式，確保一致性。
> 範例參考：「建立員工請假系統123」頁面。

使用 `mcp__Notion-Multi-MCP__intumit_create_page` 建立任務頁面。

**目標資料庫：** 🤖 AI Agent 文件中心（data_source_id 從 memory 讀取）

**主頁面 properties：**
```
parent: { data_source_id: "{data_source_id}" }
properties:
  任務名稱: "{task.name}"
  Slug: "{slug}"
  專案: "{slug 專案名}"
  Primary Language: "{primary_language}"
  Framework: "{framework}"
  Architecture Style: "{architecture_style}"
  技術棧: "{primary_language} + {framework}"
  前端: "{frontend_tech 或 '無'}"
  狀態: "完成"（若 DONE）或 "進行中"
  SE 審查: "{verdict}"
  DBA 審查: "{verdict}"
  Manager 審查: "{verdict}"
  API 數量: {api_count}
  Service 數量: {service_count}
  資料表數量: {table_count}
  測試數量: {test_count}
  date:建立日期:start: "{created_at}"
  date:完成日期:start: "{completed_at}"
icon: "✅"（若 DONE）或 "🔄"（若進行中）
```

**主頁面 content（★ 標準模板，不可省略任何區塊）：**

```markdown
## 任務摘要
{一段 2-3 句的系統描述，包含主要功能模組和技術特色}

## 技術概覽

| 項目 | 值 |
|------|-----|
| 專案類型 | {project_type} |
| 主要語言 | {primary_language} |
| 框架 | {framework} |
| 架構風格 | {architecture_style} |
| 資料庫 | {db_type}（{db_needed ? '需要' : '不需要'}） |
| 前端 | {frontend_needed ? frontend_tech : '無'} |
| 建置工具 | {build_tool} |
| 測試框架 | {testing_framework} |
| Agent 組隊 | {required_agents 以 ", " 連接} |

## 開發統計

| 項目 | 數量 |
|------|------|
| API 端點 | {api_count} |
| Service | {service_count} |
| Service Impl | {service_impl_count} |
| Controller | {controller_count} |
| Entity | {entity_count} |
| Repository | {repository_count} |
| DTO | {dto_count} |
| Config/Security | {config_count} |
| 資料表 | {table_count} |
| 索引 | {index_count} |
| 總檔案數 | {total_file_count} |
| arch_contracts | {arch_contracts_count} 類別 |

## 審查歷程

| 層級 | 結果 | 輪次 | 重點修正 |
|------|------|------|----------|
| SE Code Review | {verdict} | {rounds} 輪 | {修正摘要} |
| DBA DB Access Review | {verdict} | {rounds} 輪 | {修正摘要} |
| Manager Final Review | {verdict} | {rounds} 輪 | {修正摘要或「通過」} |

## 技術債務
- {tech_debt_1}
- {tech_debt_2}
- ...
（從 Manager Final Review 的 conditions / tech_debt_notes 和 SE Review 的 HIGH issues 提取）

## 迭代記錄

| 時間 | 狀態變更 | 觸發者 | 備注 |
|------|----------|--------|------|
{iteration_log 每一筆，時間格式 HH:MM}
```

記錄 `notion_main_page_id`。

#### 2e. 建立子頁面（★ 標準 6 頁，不可省略）

對每個子頁面使用 `mcp__Notion-Multi-MCP__intumit_create_page`，parent = notion_main_page_id。

> **注意**：若 Cloudflare 限流（429 或 HTML 錯誤），每個子頁面間隔 5-10 秒，或分批建立（每批 2 個）。

**① 📝 FRD — 功能需求文件**
```
title: "📝 FRD — 功能需求文件"
icon: "📝"
content:
  來源：.spec/{slug}/frd.md 或 spec_artifacts WHERE artifact_type='FRD'
  包含：摘要、功能需求表格（ID | 功能名稱 | 優先度）、非功能需求、範圍外、假設條件
```

**② 📡 API Spec — {N} 個端點**
```
title: "📡 API Spec — {api_count} 個端點"
icon: "📡"
content:
  來源：.spec/{slug}/spec.md 或 spec_artifacts WHERE artifact_type='SPEC'
  按模組分組，每個模組一個表格（Method | Path | 說明 | 權限）
```

**③ 🏗️ 架構設計 — {N} 類別**
```
title: "🏗️ 架構設計 — {class_count} 類別"
icon: "🏗️"
content:
  來源：.spec/{slug}/arch.md 或 spec_artifacts WHERE artifact_type='ARCH'
  包含：分層架構圖、各層類別清單（Controller/Service/Entity/Repository/DTO/Config）
```

**④ 🗄️ DB 設計 — {N} 張表**
```
title: "🗄️ DB 設計 — {table_count} 張表"
icon: "🗄️"
content:
  來源：.spec/{slug}/schema.sql 或 spec_artifacts WHERE artifact_type IN ('DB_DESIGN', 'DDL')
  包含：資料表清單（# | 表名 | 說明）、索引設計、種子資料、設計重點
```

**⑤ 🔍 審查報告**
```
title: "🔍 審查報告"
icon: "🔍"
content:
  來源：review_records WHERE task_id={task_id}
  格式：
    ## SE Code Review — 第 {N} 輪 {verdict}
    摘要 + HIGH 問題表格（# | 檔案 | 問題）+ MEDIUM 問題表格

    ## DBA DB Access Review — 第 {N} 輪 REJECTED → 第 {M} 輪 APPROVED
    CRITICAL 問題表格 + 修復說明

    ## Manager Final Review — {verdict}
    結論摘要
```

**⑥ 🚀 操作說明 — 建置與使用指南**
```
title: "🚀 操作說明 — 建置與使用指南"
icon: "🚀"
content:
  來源：{project_root}/README.md（team-build 步驟 9 產出）
  包含：系統需求、快速開始（建 DB → 設定 → 編譯啟動 → 驗證）、
       認證方式（JWT curl 範例）、角色權限表、預設帳號
```

#### 2f. 更新 MySQL

若所有子頁面建立成功：
```sql
UPDATE tasks
SET notion_page_id = '{notion_main_page_id}',
    notion_sync_status = 'SUCCESS'
WHERE id = {task_id};
```

若任何步驟失敗：
```sql
UPDATE tasks SET notion_sync_status = 'FAILED' WHERE id = {task_id};
```

**Orchestrator 摘要：**
```
{slug} 同步完成 → Notion page_id={notion_main_page_id}，6 個子頁面
或
{slug} 同步失敗 → {錯誤原因}
```

```
end for
```

### 步驟 3：顯示同步結果

```
Notion 同步完成！

| 任務 | 狀態 | Notion |
|------|------|--------|
| {slug_1} | ✅ SUCCESS | {notion_url} |
| {slug_2} | ❌ FAILED | {錯誤原因} |

{若有失敗：}
失敗的任務可用 /team-sync {slug} 重試。
```

---

## 同步更新模式（notion_page_id 已存在時）

若 `tasks.notion_page_id` 已有值（之前同步過），使用 `notion-update-page` 更新而非建立新頁面：

```
使用 mcp__Notion-Multi-MCP__intumit_update_page：
  page_id: {existing notion_page_id}
  command: replace_content
  new_str: {最新內容}
```

子頁面同理：先用 `notion-fetch` 讀取主頁面取得子頁面 URL，再逐一 `replace_content`。

若 fetch 失敗（頁面被刪除）→ 改為建立新頁面。

---

## 邊界情況

- **Notion MCP 不可用**：停止，提示確認 Notion 連線
- **Notion API 限流（429）**：每個子頁面間隔 1 秒，最多重試 3 次
- **spec_artifacts 無資料**：跳過該子頁面，在主頁面標注「{artifact_type} 未產出」
- **notion_page_id 對應的頁面已被刪除**：清除 notion_page_id，改為建立新頁面
- **content 超過 Notion 單頁限制**：分段寫入（Notion 單頁約支援 100 個 block）
- **BACKEND_LOGIC 有多個 chunks**：在審查報告或主頁面中合併顯示，標注 chunk 編號
- **project_profile 為空或無效 JSON**：顯示「Profile 未設定」，技術概覽區塊標注「未知」
