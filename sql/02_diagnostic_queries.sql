-- ============================================================
-- AI Agent 團隊系統 — 診斷查詢
-- 用途：試跑過程中隨時在 DataGrip 執行，確認每個步驟是否正確
-- ============================================================

USE agent_team;

-- ============================================================
-- 1. 總覽：所有任務的當前狀態
-- 每次試跑的第一個查詢，確認任務存在
-- ============================================================
SELECT
    id,
    slug,
    name,
    status,
    db_type,
    frontend_required,
    frontend_tech,
    notion_sync_status,
    created_at,
    updated_at
FROM tasks
ORDER BY id DESC;


-- ============================================================
-- 2. 指定任務的所有 Artifacts（替換 slug）
-- 驗證每個 Agent 是否有正確產出
-- ============================================================
SELECT
    id,
    artifact_type,
    version,
    status,
    created_by,
    chunk_id,
    LENGTH(content) AS content_length,  -- 內容長度（確認不是空的）
    LEFT(content, 100) AS content_preview,  -- 前 100 字預覽
    created_at
FROM spec_artifacts
WHERE task_id = (SELECT id FROM tasks WHERE slug = 'leave-management')  -- ← 替換 slug
ORDER BY artifact_type, chunk_id, version;


-- ============================================================
-- 3. arch_contracts 狀態（/team-design 後檢查）
-- 確認所有契約是否已鎖定
-- ============================================================
SELECT
    contract_type,
    identifier,
    LEFT(definition, 80) AS definition_preview,
    is_locked,
    created_at
FROM arch_contracts
WHERE task_id = (SELECT id FROM tasks WHERE slug = 'leave-management')  -- ← 替換 slug
ORDER BY contract_type, identifier;

-- 彙總：各類型的契約數量
SELECT
    contract_type,
    COUNT(*) AS count,
    SUM(is_locked) AS locked_count
FROM arch_contracts
WHERE task_id = (SELECT id FROM tasks WHERE slug = 'leave-management')  -- ← 替換 slug
GROUP BY contract_type
ORDER BY contract_type;


-- ============================================================
-- 4. 審查記錄（/team-review 過程中檢查）
-- 確認每輪審查的結論
-- ============================================================
SELECT
    reviewer_agent,
    target_artifact,
    round,
    verdict,
    LEFT(comments, 100) AS comments_preview,
    LEFT(required_changes, 100) AS changes_preview,
    CASE WHEN arch_flaw_detail IS NOT NULL THEN 'YES' ELSE 'NO' END AS has_arch_flaw,
    created_at
FROM review_records
WHERE task_id = (SELECT id FROM tasks WHERE slug = 'leave-management')  -- ← 替換 slug
ORDER BY created_at;


-- ============================================================
-- 5. 狀態流轉記錄（完整時間線）
-- 確認狀態是否按順序流轉
-- ============================================================
SELECT
    from_status,
    to_status,
    triggered_by,
    note,
    created_at
FROM iteration_log
WHERE task_id = (SELECT id FROM tasks WHERE slug = 'leave-management')  -- ← 替換 slug
ORDER BY created_at;

-- 預期的 Happy Path 流轉順序：
-- IDLE → REQUIREMENTS（/team-start）
-- REQUIREMENTS → SA_DESIGNING（Manager APPROVED FRD）
-- SA_DESIGNING → DEVELOPING（Manager APPROVED ARCH）
-- DEVELOPING → REVIEWING（/team-build 完成）
-- REVIEWING → DONE（Manager Final APPROVED）


-- ============================================================
-- 6. 錯誤學習庫（確認是否有新學到的錯誤）
-- ============================================================
SELECT
    agent_type,
    error_code,
    error_pattern,
    occurrence_count,
    source_task_slug,
    last_seen
FROM error_library
WHERE occurrence_count > 0
ORDER BY occurrence_count DESC, last_seen DESC;


-- ============================================================
-- 7. 各階段完成度檢查（一次看完）
-- ============================================================
SELECT
    t.slug,
    t.status,
    -- /team-start 完成？
    (SELECT COUNT(*) FROM spec_artifacts sa WHERE sa.task_id = t.id AND sa.artifact_type = 'FRD' AND sa.status = 'APPROVED') AS frd_approved,
    -- /team-design 完成？
    (SELECT COUNT(*) FROM spec_artifacts sa WHERE sa.task_id = t.id AND sa.artifact_type = 'SPEC' AND sa.status = 'APPROVED') AS spec_approved,
    (SELECT COUNT(*) FROM spec_artifacts sa WHERE sa.task_id = t.id AND sa.artifact_type = 'ARCH' AND sa.status = 'APPROVED') AS arch_approved,
    (SELECT COUNT(*) FROM arch_contracts ac WHERE ac.task_id = t.id AND ac.is_locked = 1) AS contracts_locked,
    -- /team-build 完成？
    (SELECT COUNT(*) FROM spec_artifacts sa WHERE sa.task_id = t.id AND sa.artifact_type = 'DB_DESIGN') AS db_design_count,
    (SELECT COUNT(*) FROM spec_artifacts sa WHERE sa.task_id = t.id AND sa.artifact_type = 'DDL') AS ddl_count,
    (SELECT COUNT(*) FROM spec_artifacts sa WHERE sa.task_id = t.id AND sa.artifact_type = 'CODE_SKELETON') AS skeleton_count,
    (SELECT COUNT(*) FROM spec_artifacts sa WHERE sa.task_id = t.id AND sa.artifact_type = 'BACKEND_LOGIC') AS backend_chunks,
    (SELECT COUNT(*) FROM spec_artifacts sa WHERE sa.task_id = t.id AND sa.artifact_type = 'FRONTEND_CODE') AS frontend_count,
    -- /team-review 完成？
    (SELECT COUNT(*) FROM review_records rr WHERE rr.task_id = t.id AND rr.reviewer_agent = 'SE' AND rr.verdict = 'APPROVED') AS se_approved,
    (SELECT COUNT(*) FROM review_records rr WHERE rr.task_id = t.id AND rr.reviewer_agent = 'DBA' AND rr.verdict = 'APPROVED') AS dba_approved,
    (SELECT COUNT(*) FROM review_records rr WHERE rr.task_id = t.id AND rr.reviewer_agent = 'MANAGER' AND rr.verdict = 'APPROVED') AS manager_approved,
    -- Notion
    t.notion_sync_status
FROM tasks t
ORDER BY t.id DESC;


-- ============================================================
-- 8. 重置測試資料（試跑前執行）
-- ⚠️ 會清空所有資料，僅限測試環境使用
-- ============================================================
-- SET FOREIGN_KEY_CHECKS = 0;
-- TRUNCATE TABLE iteration_log;
-- TRUNCATE TABLE review_records;
-- TRUNCATE TABLE arch_contracts;
-- TRUNCATE TABLE spec_artifacts;
-- TRUNCATE TABLE tasks;
-- UPDATE error_library SET occurrence_count = 0, example = NULL, source_task_slug = NULL;
-- SET FOREIGN_KEY_CHECKS = 1;
-- SELECT '測試資料已清空' AS result;
