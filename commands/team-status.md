---
name: team-status
description: 查看 AI Agent 團隊的任務狀態、各階段完成度、審查記錄。當使用者提到「team-status」、「任務狀態」、「查看進度」、「team 狀態」時觸發此 Skill。
---

# team-status — 任務狀態查看

從 MySQL 讀取任務資料，顯示各階段完成度、審查結果、錯誤學習記錄。

---

## 使用方式

```
/team-status              ← 顯示所有任務
/team-status {slug}       ← 查看指定任務詳情
/team-status --errors     ← 查看錯誤學習庫
```

---

## 流程

### 無參數：顯示所有任務總覽

執行以下 SQL（使用 `mcp__dbhub__execute_sql`）：

```sql
SELECT
    t.id,
    t.slug,
    t.name,
    t.status,
    JSON_UNQUOTE(JSON_EXTRACT(t.project_profile, '$.primary_language')) AS lang,
    JSON_UNQUOTE(JSON_EXTRACT(t.project_profile, '$.framework')) AS framework,
    t.notion_sync_status,
    t.created_at,
    (SELECT COUNT(*) FROM spec_artifacts sa WHERE sa.task_id = t.id AND sa.artifact_type = 'FRD' AND sa.status = 'APPROVED') AS frd_ok,
    (SELECT COUNT(*) FROM arch_contracts ac WHERE ac.task_id = t.id AND ac.is_locked = 1) AS contracts_locked,
    (SELECT COUNT(*) FROM spec_artifacts sa WHERE sa.task_id = t.id AND sa.artifact_type = 'BACKEND_LOGIC') AS backend_chunks,
    (SELECT COUNT(*) FROM review_records rr WHERE rr.task_id = t.id AND rr.reviewer_agent = 'MANAGER' AND rr.verdict = 'APPROVED' AND rr.target_artifact = 'FINAL') AS final_approved
FROM tasks t
ORDER BY t.id DESC;
```

格式化顯示：

```
📋 AI Agent 團隊 — 任務總覽

| # | Slug | 狀態 | 技術棧 | FRD | Contracts | Backend | Final | Notion |
|---|------|------|--------|-----|-----------|---------|-------|--------|
| 1 | leave-management | DEVELOPING | Java + Spring Boot | ✅ | 🔒 12 | 2 chunks | - | PENDING |
| 2 | user-management | DONE | TypeScript + NestJS | ✅ | 🔒 8 | 3 chunks | ✅ | SUCCESS |
```

### 指定 slug：顯示詳細資訊

```sql
-- 任務基本資訊
SELECT
    t.*,
    JSON_UNQUOTE(JSON_EXTRACT(t.project_profile, '$.primary_language')) AS lang,
    JSON_UNQUOTE(JSON_EXTRACT(t.project_profile, '$.framework')) AS framework,
    JSON_UNQUOTE(JSON_EXTRACT(t.project_profile, '$.database.type')) AS db_type,
    JSON_UNQUOTE(JSON_EXTRACT(t.project_profile, '$.architecture_style')) AS architecture_style,
    JSON_UNQUOTE(JSON_EXTRACT(t.project_profile, '$.required_agents')) AS required_agents
FROM tasks t
WHERE t.slug = '{slug}';

-- 所有 artifacts
SELECT artifact_type, version, status, created_by, chunk_id,
       LENGTH(content) AS content_length, created_at
FROM spec_artifacts
WHERE task_id = (SELECT id FROM tasks WHERE slug = '{slug}')
ORDER BY artifact_type, chunk_id, version;

-- arch_contracts
SELECT contract_type, COUNT(*) AS count, SUM(is_locked) AS locked
FROM arch_contracts
WHERE task_id = (SELECT id FROM tasks WHERE slug = '{slug}')
GROUP BY contract_type;

-- 審查記錄
SELECT reviewer_agent, target_artifact, round, verdict, created_at
FROM review_records
WHERE task_id = (SELECT id FROM tasks WHERE slug = '{slug}')
ORDER BY created_at;

-- 狀態流轉
SELECT from_status, to_status, triggered_by, note, created_at
FROM iteration_log
WHERE task_id = (SELECT id FROM tasks WHERE slug = '{slug}')
ORDER BY created_at;
```

格式化顯示：

```
📋 任務詳情：{slug}

## 基本資訊
| 項目 | 值 |
|------|-----|
| Task ID | {id} |
| 名稱 | {name} |
| 狀態 | {status} |
| 技術棧 | {lang} + {framework} |
| 資料庫 | {db_type || "無"} |
| 架構風格 | {architecture_style} |
| Agent 組隊 | {required_agents} |

## 產出物

| 類型 | 版本 | 狀態 | 產出者 | 大小 |
|------|------|------|--------|------|
| FRD | v1 | APPROVED | PM | 3.2 KB |
| SPEC | v1 | APPROVED | SA | 8.5 KB |
| ARCH | v1 | APPROVED | SA | 4.1 KB |
| DB_DESIGN | v1 | DRAFT | DBA | 2.8 KB |
| BACKEND_LOGIC (chunk 1) | v1 | DRAFT | BACKEND_PG | 5.4 KB |
| BACKEND_LOGIC (chunk 2) | v1 | DRAFT | BACKEND_PG | 4.2 KB |

## arch_contracts

| 類型 | 數量 | 已鎖定 |
|------|------|--------|
| ENTITY_CLASS | 3 | 3 🔒 |
| SERVICE_INTERFACE | 2 | 2 🔒 |
| METHOD_SIGNATURE | 8 | 8 🔒 |
| DTO_CLASS | 6 | 6 🔒 |
| API_ENDPOINT | 5 | 5 🔒 |

## 審查記錄

| 審查者 | 對象 | 輪次 | 結論 | 時間 |
|--------|------|------|------|------|
| MANAGER | FRD | 1 | ✅ APPROVED | 2026-03-25 10:05 |
| MANAGER | ARCH | 1 | ✅ APPROVED | 2026-03-25 10:15 |
| SE | CODE | 1 | ❌ REJECTED | 2026-03-25 10:30 |
| SE | CODE | 2 | ✅ APPROVED | 2026-03-25 10:35 |

## 狀態流轉

| 時間 | 轉換 | 觸發者 | 備注 |
|------|------|--------|------|
| 10:00 | IDLE → REQUIREMENTS | SYSTEM | 任務建立 |
| 10:05 | REQUIREMENTS → SA_DESIGNING | MANAGER | FRD 通過 |
| 10:15 | SA_DESIGNING → DEVELOPING | MANAGER | ARCH 通過 |
```

### --errors：顯示錯誤學習庫

```sql
SELECT agent_type, error_code, error_pattern, prevention,
       occurrence_count, source_task_slug, last_seen
FROM error_library
WHERE occurrence_count > 0
ORDER BY occurrence_count DESC, last_seen DESC;
```

格式化顯示：

```
📚 錯誤學習庫

| 次數 | Agent | Error Code | 錯誤描述 | 來源任務 |
|------|-------|------------|---------|---------|
| 3 | BACKEND_PG | ERR_PG_NO_TRANSACTIONAL | 寫入操作缺少 @Transactional | leave-management |
| 2 | SA | ERR_SA_NO_OPERATION_ID | endpoint 缺少 operationId | user-management |
```
