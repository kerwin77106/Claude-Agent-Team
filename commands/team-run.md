---
name: team-run
description: 一鍵執行完整流程，自動依序執行 team-design → team-build → team-review，中間不暫停。當使用者提到「team-run」、「一鍵到底」、「全部執行」、「繼續跑完」時觸發此 Skill。
---

# team-run — 一鍵完整執行

自動偵測任務當前狀態，依序執行剩餘的 Skill 直到完成：
`team-design` → `team-build` → `team-review`

---

## 使用方式

```
/team-run                    ← 自動偵測最新任務，從當前狀態繼續
/team-run {slug}             ← 指定任務
/team-run --from design      ← 強制從 design 開始
/team-run --from build       ← 強制從 build 開始
/team-run --from review      ← 強制從 review 開始
```

---

## 流程

### 步驟 1：偵測任務當前狀態

```sql
SELECT id, slug, name, status, project_profile
FROM tasks
WHERE status NOT IN ('DONE', 'ABORTED')
ORDER BY updated_at DESC LIMIT 1;
```

若無結果 → 提示先執行 `/team-start`。

從 `project_profile` JSON 解構顯示資訊：

```sql
SELECT
  JSON_UNQUOTE(JSON_EXTRACT(project_profile, '$.primary_language')) AS primary_language,
  JSON_UNQUOTE(JSON_EXTRACT(project_profile, '$.framework'))       AS framework,
  JSON_UNQUOTE(JSON_EXTRACT(project_profile, '$.database.type'))   AS database_type,
  JSON_EXTRACT(project_profile, '$.required_agents')               AS required_agents
FROM tasks
WHERE id = {task_id};
```

根據 `status` 決定從哪個階段開始：

| status | 從哪裡開始 |
|--------|-----------|
| SA_DESIGNING | team-design → team-build → team-review |
| DEVELOPING | team-build → team-review |
| REVIEWING | team-review |

顯示：
```
🚀 team-run 自動模式

📋 任務：{slug}（task_id={task_id}）
📍 當前狀態：{status}
🔧 技術棧：{primary_language} + {framework}
🗄️  資料庫：{database_type || "無"}
👥 Agent 組隊：{required_agents}
📝 接下來將自動執行：{剩餘步驟清單}

開始執行...
```

### 步驟 2：執行 team-design（若需要）

**完全按照 `team-design.md` 的流程執行**，包含：
- 查詢 error_library → 注入 SA Prompt
- spawn SA subagent → SPEC + ARCH
- 解析 SA 輸出 → INSERT spec_artifacts + arch_contracts
- spawn Manager subagent（架構審查）
- APPROVED → 鎖定 arch_contracts
- REQUEST_CHANGES → 自動回 SA 修改（最多 2 輪）
- 超過 2 輪 → 暫停，等使用者介入（中斷 team-run）

完成後顯示摘要（一行）：
```
✅ [1/3] team-design 完成 → SPEC {N} 個 API + ARCH {M} 個類別，arch_contracts 已鎖定
```

### 步驟 3：執行 team-build（若需要）

**完全按照 `team-build.md` 的全部步驟執行（步驟 1 ~ 步驟 11，不可省略任何步驟）**，包含：
- 確認 arch_contracts 已鎖定（步驟 1~3）
- 查詢 error_library → 注入 DBA / SE Prompt（步驟 4）
- DBA + SE 並行（或依序 fallback）（步驟 4）
- 一致性驗證（步驟 5）
- Backend PG **平行 fan-out**（依 arch_contracts 拆 chunk，一次平行 spawn；步驟 6~7）
- Frontend PG（若 `JSON_EXTRACT(project_profile, '$.frontend.needed') = true`）（步驟 8）
- compile + test 驗證（步驟 8.5）
- 🧪 QA 獨立驗證（步驟 8.7，若 required_agents 含 QA）
- ⚠️ **spawn Documentation Agent 產出 README.md 操作說明文件（步驟 9，不可跳過）**
- 更新任務狀態 DEVELOPING → REVIEWING（步驟 10）

**不顯示「確認開始？[Y/n]」**，直接執行（因為使用者已選擇一鍵到底）。

完成後顯示摘要：
```
✅ [2/3] team-build 完成 → DBA {N} 表 + SE {M} 檔 + Backend PG {K} chunks{+ Frontend PG {J} 頁}
     mvn compile ✅ + mvn test {✅ 全通過 | ⚠️ N 失敗}
     📖 README.md 操作說明文件已產出
```

### 步驟 4：執行 team-review（若需要）

**完全按照 `team-review.md` 的步驟 0 ~ 步驟 5a 執行**，包含：
- SE Code Review（含 Frontend 交叉驗證）
- Security Review（步驟 2.5，若 required_agents 含 SECURITY）
- REJECTED → 自動 spawn PG 修改（最多 2 輪）
- DBA DB Access Review
- Manager Final Review
- APPROVED → UPDATE status=DONE

> ⚠️ **注意**：team-review 的步驟 5b（Notion 同步）由下方步驟 4.5 獨立執行，team-review 階段不執行 Notion 同步。

完成後顯示摘要：
```
✅ [3/4] team-review 完成 → SE ✅{ 資安 ✅（若有）} DBA ✅ Manager ✅
```

### 步驟 4.5：Notion 同步（★ 獨立步驟，不可跳過）

> **此步驟是 team-run 的必要頂層步驟，不可省略、不可跳過、不可合併到其他步驟。**
> 即使 team-review 已完成，仍必須執行此步驟。

**4.5-1：讀取 Notion 資料庫設定**

從 memory 讀取 `reference_notion_agent_doc_center.md`，取得：
- data_source_id: `79e0a629-0606-4dc6-815f-acdee7f803a0`（硬編碼 fallback）
- 資料庫名稱：🤖 AI Agent 文件中心

若 memory 不存在，直接使用上方硬編碼的 data_source_id。

用 `mcp__Notion-Multi-MCP__intumit_retrieve_database` 確認資料庫可存取。
- **必須使用 `mcp__Notion-Multi-MCP__intumit_*` 整合**（intumit_retrieve_database / intumit_create_page）
- **不可**使用 `mcp__claude_ai_Notion__*`、`mcp__notion__API-*` 或 `mcp__notion-api__API-*`（無權限或已棄用）

**4.5-2：讀取同步所需資料**

```sql
-- 任務資料
SELECT id, slug, name, project_profile, created_at
FROM tasks WHERE id = {task_id};

-- 所有有效 artifacts
SELECT artifact_type, content, version, status, created_by, chunk_id
FROM spec_artifacts
WHERE task_id = {task_id} AND status != 'SUPERSEDED'
ORDER BY artifact_type, chunk_id, version DESC;

-- 審查記錄
SELECT reviewer_agent, target_artifact, round, verdict, comments, required_changes, created_at
FROM review_records WHERE task_id = {task_id} ORDER BY created_at;

-- 迭代記錄
SELECT from_status, to_status, triggered_by, note, created_at
FROM iteration_log WHERE task_id = {task_id} ORDER BY created_at;
```

同時讀取本地 .spec/ 檔案作為子頁面內容來源：
```
Read .spec/{slug}/frd.md
Read .spec/{slug}/spec.md
Read .spec/{slug}/arch.md
Read .spec/{slug}/db.md
Read .spec/{slug}/schema.sql
Read {project_root}/README.md
```

**4.5-3：建立主頁面 + 6 個子頁面**

**完全按照 `team-sync.md` 步驟 2d ~ 2e 定義的標準模板執行。**
- 用 `mcp__Notion-Multi-MCP__intumit_create_page` 建立主頁面
- 記錄 `notion_main_page_id`
- 建立 6 個子頁面（parent = notion_main_page_id）：
  1. 📝 FRD — 功能需求文件
  2. 📡 API Spec — {N} 個端點
  3. 🏗️ 架構設計 — {N} 類別
  4. 🗄️ DB 設計 — {N} 張表
  5. 🔍 審查報告
  6. 🚀 操作說明 — 建置與使用指南
- 若 Cloudflare 限流，每批間隔 5-10 秒

**4.5-4：更新 MySQL**

若同步成功：
```sql
UPDATE tasks SET notion_sync_status = 'SUCCESS', notion_page_id = '{notion_main_page_id}' WHERE id = {task_id};
```

若同步失敗：
```sql
UPDATE tasks SET notion_sync_status = 'FAILED' WHERE id = {task_id};
```

完成後顯示摘要：
```
✅ [4/4] Notion 同步完成 → page_id={notion_main_page_id}，主頁面 + 6 個子頁面
或
⚠️ [4/4] Notion 同步失敗 → {錯誤原因}，可用 /team-sync {slug} 重試
```

### 步驟 5：最終摘要

```
🎉 全流程完成！

📋 任務：{slug}（task_id={task_id}）
📊 最終狀態：DONE

執行摘要：
  ✅ [1/4] team-design  — SPEC {api_count} 個 API + ARCH {class_count} 個類別
  ✅ [2/4] team-build   — DBA {table_count} 表 + SE {file_count} 檔 + PG {chunk_count} chunks（平行）{+ 🧪 QA {qa_pass}/{qa_total}} + compile ✅ + test ✅ + 📖 README.md
  ✅ [3/4] team-review  — SE({se_rounds}輪){ + 資安({sec_rounds}輪)} + DBA({dba_rounds}輪) + Manager APPROVED + compile ✅ + test ✅
  {✅ [4/4] Notion 同步  — {notion_url} | ⚠️ [4/4] Notion 同步失敗，可用 /team-sync 重試}

可用 /team-status {slug} 查看完整詳情。
```

---

## 中斷處理

若任何步驟遇到需要人工介入的情況（審查超過 2 輪、ARCH_FLAW_DETECTED 等），
team-run 會暫停並顯示：

```
⚠️ team-run 在 {步驟名稱} 階段暫停

原因：{暫停原因}

處理完後可用以下方式繼續：
  /team-run                    ← 自動從暫停處繼續
  /team-run --from {階段}      ← 強制從指定階段開始
```
