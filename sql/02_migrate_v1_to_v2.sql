-- ============================================================
-- AI Agent 團隊系統 — V1 → V2 遷移腳本
-- 用途：將已有 V1 資料的使用者平滑升級到 V2 Schema
-- 執行前提：已有 V1 的 agent_team 資料庫
-- ============================================================

USE agent_team;

-- ============================================================
-- Step 1：tasks 表 — 新增 project_profile + spec_source
-- ============================================================

-- 先新增欄位（不影響現有資料）
ALTER TABLE tasks
    ADD COLUMN project_profile JSON DEFAULT NULL COMMENT 'Project Profile（技術棧、架構風格、所需 Agent），由 PM 產出'
    AFTER status,
    ADD COLUMN spec_source VARCHAR(500) DEFAULT NULL COMMENT 'SPEC 檔案來源路徑（若使用 --spec 模式）'
    AFTER project_profile;

-- 將現有的 V1 欄位轉換為 project_profile JSON
UPDATE tasks SET project_profile = JSON_OBJECT(
    'project_type', 'web-app',
    'primary_language', 'java',
    'framework', 'spring-boot',
    'database', JSON_OBJECT('needed', TRUE, 'type', db_type),
    'frontend', JSON_OBJECT('needed', CAST(frontend_required AS JSON), 'tech', COALESCE(frontend_tech, 'none')),
    'build_tool', 'maven',
    'architecture_style', 'layered',
    'testing_framework', 'junit',
    'required_agents', CASE
        WHEN frontend_required = 1 THEN JSON_ARRAY('PM', 'SA', 'SE', 'DBA', 'PG', 'FRONTEND_PG')
        ELSE JSON_ARRAY('PM', 'SA', 'SE', 'DBA', 'PG')
    END
)
WHERE project_profile IS NULL;

-- 設為 NOT NULL（轉換完成後）
ALTER TABLE tasks
    MODIFY COLUMN project_profile JSON NOT NULL;

-- 移除 V1 欄位（可選，建議確認遷移成功後再執行）
-- ALTER TABLE tasks
--     DROP COLUMN db_type,
--     DROP COLUMN java_version,
--     DROP COLUMN spring_boot_version,
--     DROP COLUMN frontend_required,
--     DROP COLUMN frontend_tech;


-- ============================================================
-- Step 2：arch_contracts 表 — 新增 owner_agent
-- ============================================================
ALTER TABLE arch_contracts
    ADD COLUMN owner_agent VARCHAR(20) NOT NULL DEFAULT 'SA' COMMENT '定義此契約的 Agent'
    AFTER definition;


-- ============================================================
-- Step 3：error_library — 更新為通用版描述
-- ============================================================

-- 更新 SE 的 Error Code 描述（從 Java-specific 改為通用）
UPDATE error_library SET
    error_pattern = '專案設定檔依賴與技術棧不符',
    prevention = '確認 database.type 和 framework 後選擇正確的驅動和依賴'
WHERE error_code = 'ERR_SE_WRONG_JDBC_DEP';

-- 重命名 error_code（若有使用 Java-specific 的代碼）
UPDATE error_library SET error_code = 'ERR_SE_WRONG_DEPENDENCY'
WHERE error_code = 'ERR_SE_WRONG_JDBC_DEP';

UPDATE error_library SET
    error_pattern = '缺少 API 文件註解',
    prevention = '所有 API 入口必須有文件註解（依框架慣例）'
WHERE error_code = 'ERR_SE_NO_SWAGGER';

UPDATE error_library SET error_code = 'ERR_SE_NO_DOC_ANNOTATION'
WHERE error_code = 'ERR_SE_NO_SWAGGER';

UPDATE error_library SET
    error_pattern = '骨架不完整，方法體非 TODO placeholder',
    prevention = '骨架方法體統一用 TODO placeholder（依語言慣例的拋出方式）'
WHERE error_code = 'ERR_SE_INCOMPLETE_SKELETON';

-- Backend PG 通用化
UPDATE error_library SET
    error_pattern = '寫入操作缺少交易管理',
    prevention = '所有寫入操作必須包裹在交易中（依框架慣例）'
WHERE error_code = 'ERR_PG_NO_TRANSACTIONAL';

UPDATE error_library SET error_code = 'ERR_PG_NO_TRANSACTION'
WHERE error_code = 'ERR_PG_NO_TRANSACTIONAL';

UPDATE error_library SET
    error_pattern = '直接寫 SQL 未用 ORM/Repository',
    prevention = '業務邏輯應使用 ORM/Repository 方法，不直接寫 raw SQL'
WHERE error_code = 'ERR_PG_NATIVE_SQL';

UPDATE error_library SET error_code = 'ERR_PG_RAW_SQL'
WHERE error_code = 'ERR_PG_NATIVE_SQL';

-- 新增 PM Profile 錯誤（V1 沒有）
INSERT IGNORE INTO error_library (agent_type, error_code, error_pattern, prevention, occurrence_count)
VALUES ('PM', 'ERR_PM_WRONG_PROFILE', 'Project Profile 技術棧不合理', '確認語言+框架相容、required_agents 與 database/frontend 需求一致', 0);

-- 新增 SA Profile Mismatch 錯誤
INSERT IGNORE INTO error_library (agent_type, error_code, error_pattern, prevention, occurrence_count)
VALUES ('SA', 'ERR_SA_PROFILE_MISMATCH', '設計不符 Project Profile 技術棧', '設計必須嚴格遵守 profile.json 指定的語言、框架和架構風格', 0);

-- 新增 DBA ORM Mismatch 錯誤
INSERT IGNORE INTO error_library (agent_type, error_code, error_pattern, prevention, occurrence_count)
VALUES ('DBA', 'ERR_DBA_ORM_MISMATCH', 'ORM 映射不符框架慣例', '依 framework 使用對應 ORM（JPA/SQLAlchemy/Prisma 等）', 0);

-- 新增通用 PG 錯誤
INSERT IGNORE INTO error_library (agent_type, error_code, error_pattern, prevention, occurrence_count)
VALUES
    ('BACKEND_PG', 'ERR_PG_UNHANDLED_ERROR', '錯誤未處理', '所有可能失敗的操作必須有錯誤處理', 0),
    ('BACKEND_PG', 'ERR_PG_WRONG_NAMING', '命名不符 arch_contracts', '從 arch_contracts 確認名稱後再使用', 0);


-- ============================================================
-- 驗證遷移結果
-- ============================================================
-- SELECT id, slug, JSON_UNQUOTE(JSON_EXTRACT(project_profile, '$.primary_language')) AS lang FROM tasks;
-- DESCRIBE arch_contracts;
-- SELECT agent_type, error_code FROM error_library ORDER BY agent_type, error_code;
