-- ============================================================
-- AI Agent 團隊系統 — MySQL Schema
-- 資料庫：agent_team
-- 版本：2.0（多技術棧支援）
-- 對應規格：spec/01_foundation.md, spec/03_message_protocol.md,
--           spec/07_risk_and_improvements.md
-- ============================================================

CREATE DATABASE IF NOT EXISTS agent_team
    CHARACTER SET utf8mb4
    COLLATE utf8mb4_unicode_ci;

USE agent_team;

-- ============================================================
-- Table 1：tasks — 任務主表
-- 每次執行 /team-start 時建立一筆記錄
-- V2：改用 project_profile JSON 欄位，支援多技術棧
-- ============================================================
CREATE TABLE IF NOT EXISTS tasks (
    id                  BIGINT          AUTO_INCREMENT PRIMARY KEY,
    slug                VARCHAR(100)    NOT NULL UNIQUE        COMMENT '任務識別碼，kebab-case，如 leave-management',
    name                VARCHAR(255)    NOT NULL               COMMENT '任務名稱（使用者輸入）',
    status              VARCHAR(30)     NOT NULL DEFAULT 'REQUIREMENTS'
                                                              COMMENT 'REQUIREMENTS | SA_DESIGNING | DEVELOPING | REVIEWING | DONE | ABORTED',
    project_profile     JSON            NOT NULL               COMMENT 'Project Profile（技術棧、架構風格、所需 Agent），由 PM 產出',
    spec_source         VARCHAR(500)    DEFAULT NULL           COMMENT 'SPEC 檔案來源路徑（若使用 --spec 模式）',
    notion_page_id      VARCHAR(100)    DEFAULT NULL           COMMENT '同步後的 Notion 頁面 ID',
    notion_sync_status  VARCHAR(20)     NOT NULL DEFAULT 'PENDING'
                                                              COMMENT 'PENDING | SUCCESS | FAILED',
    created_at          DATETIME        NOT NULL DEFAULT NOW(),
    updated_at          DATETIME        NOT NULL DEFAULT NOW() ON UPDATE NOW()
) COMMENT = '任務主表，每個開發任務一筆記錄';


-- ============================================================
-- project_profile JSON 欄位結構說明
-- ============================================================
-- {
--   "project_type": "web-app | cli-tool | library | api-service | desktop-app",
--   "primary_language": "java | python | typescript | powershell | csharp | go",
--   "framework": "spring-boot | fastapi | express | nextjs | none",
--   "database": { "needed": true, "type": "mysql | postgres | mssql | oracle | mongodb | none" },
--   "frontend": { "needed": true, "tech": "react | vue | angular | jsp | svelte | none" },
--   "build_tool": "maven | gradle | npm | pip | dotnet | none",
--   "architecture_style": "layered | modular | script-collection | microservices",
--   "testing_framework": "junit | pytest | jest | pester | none",
--   "required_agents": ["PM", "SA", "SE", "DBA", "PG", "FRONTEND_PG"]
-- }
--
-- 讀取範例：
--   SELECT JSON_UNQUOTE(JSON_EXTRACT(project_profile, '$.primary_language')) AS lang FROM tasks WHERE id = ?;
--   SELECT JSON_EXTRACT(project_profile, '$.database.needed') AS db_needed FROM tasks WHERE id = ?;
--   SELECT JSON_CONTAINS(project_profile, '"DBA"', '$.required_agents') AS has_dba FROM tasks WHERE id = ?;


-- ============================================================
-- Table 2：spec_artifacts — 規格文件
-- 所有 Agent 產出的文字內容（Markdown / YAML / SQL / 程式碼）
-- LONGTEXT 最大 4GB，足夠存放任何規格文件
-- ============================================================
CREATE TABLE IF NOT EXISTS spec_artifacts (
    id              BIGINT          AUTO_INCREMENT PRIMARY KEY,
    task_id         BIGINT          NOT NULL                   COMMENT '關聯任務',
    artifact_type   VARCHAR(30)     NOT NULL                   COMMENT 'FRD | SPEC | ARCH | DB_DESIGN | DDL | CODE_SKELETON | BACKEND_LOGIC | FRONTEND_CODE',
    content         LONGTEXT        NOT NULL                   COMMENT '完整 Markdown / YAML / SQL / 程式碼內容',
    version         INT             NOT NULL DEFAULT 1         COMMENT '版本號，每次修改遞增',
    status          VARCHAR(20)     NOT NULL DEFAULT 'DRAFT'   COMMENT 'DRAFT | APPROVED | SUPERSEDED',
    created_by      VARCHAR(20)     NOT NULL                   COMMENT 'PM | SA | DBA | SE | BACKEND_PG | FRONTEND_PG',
    chunk_id        INT             DEFAULT NULL               COMMENT 'Backend PG 分批產出用（Per-Service/Module Chunking）',
    created_at      DATETIME        NOT NULL DEFAULT NOW(),

    FOREIGN KEY (task_id) REFERENCES tasks(id) ON DELETE CASCADE,
    INDEX idx_task_type_version (task_id, artifact_type, version),
    INDEX idx_task_type_status  (task_id, artifact_type, status)
) COMMENT = '所有 Agent 產出的規格文件，LONGTEXT 存全文';


-- ============================================================
-- Table 3：arch_contracts — 架構契約
-- ★ 防止「合不起來」的核心機制
-- SA 完成且 Manager 核准後，Orchestrator 解析 ARCH 內容，
-- 將所有模組名稱、函式簽名、API 端點鎖定到此表。
-- 後續 Agent 必須嚴格使用這些定義，不得自行更改。
-- V2：新增通用 contract_type（MODULE_INTERFACE, FUNCTION_SIGNATURE, DATA_MODEL）
-- ============================================================
CREATE TABLE IF NOT EXISTS arch_contracts (
    id              BIGINT          AUTO_INCREMENT PRIMARY KEY,
    task_id         BIGINT          NOT NULL                   COMMENT '關聯任務',
    contract_type   VARCHAR(30)     NOT NULL
                                                              COMMENT 'ENTITY_CLASS | REPOSITORY_CLASS | SERVICE_INTERFACE | METHOD_SIGNATURE | FUNCTION_SIGNATURE | MODULE_INTERFACE | DTO_CLASS | API_ENDPOINT | DATA_MODEL',
    identifier      VARCHAR(200)    NOT NULL                   COMMENT '類別名/模組名/函式名/方法簽名',
    definition      TEXT            DEFAULT NULL               COMMENT '完整定義（含路徑、套件、參數型別）',
    owner_agent     VARCHAR(20)     NOT NULL DEFAULT 'SA'      COMMENT '定義此契約的 Agent',
    is_locked       TINYINT(1)      NOT NULL DEFAULT 0         COMMENT '0=未鎖定, 1=已鎖定（Manager 核准後設為 1）',
    created_at      DATETIME        NOT NULL DEFAULT NOW(),

    FOREIGN KEY (task_id) REFERENCES tasks(id) ON DELETE CASCADE,
    UNIQUE KEY uq_task_contract (task_id, contract_type, identifier(150)),
    INDEX idx_task_locked (task_id, is_locked)
) COMMENT = '架構契約，SA 定義後 Manager 核准即鎖定，下游 Agent 必須遵守';


-- ============================================================
-- Table 4：review_records — 審查記錄
-- 記錄每次 Manager / SE / DBA 的審查結果
-- ============================================================
CREATE TABLE IF NOT EXISTS review_records (
    id                  BIGINT          AUTO_INCREMENT PRIMARY KEY,
    task_id             BIGINT          NOT NULL               COMMENT '關聯任務',
    reviewer_agent      VARCHAR(20)     NOT NULL               COMMENT 'MANAGER | SE | SECURITY | DBA',
    target_artifact     VARCHAR(30)     NOT NULL               COMMENT '被審查的 artifact 類型',
    round               INT             NOT NULL DEFAULT 1     COMMENT '審查輪次',
    verdict             VARCHAR(30)     NOT NULL               COMMENT 'APPROVED | APPROVED_WITH_COMMENTS | REJECTED | ARCH_FLAW_DETECTED',
    comments            TEXT            DEFAULT NULL           COMMENT '審查意見（JSON 格式的 critical_issues 陣列）',
    required_changes    TEXT            DEFAULT NULL           COMMENT '必須修改的項目清單',
    arch_flaw_detail    TEXT            DEFAULT NULL           COMMENT 'ARCH_FLAW_DETECTED 時填入，JSON 格式',
    created_at          DATETIME        NOT NULL DEFAULT NOW(),

    FOREIGN KEY (task_id) REFERENCES tasks(id) ON DELETE CASCADE,
    INDEX idx_task_agent_round (task_id, reviewer_agent, round)
) COMMENT = '每次審查結果記錄，支援 ARCH_FLAW_DETECTED 架構回滾';


-- ============================================================
-- Table 5：iteration_log — 狀態流轉記錄
-- 追蹤任務在各階段的流轉歷程，便於除錯和審計
-- ============================================================
CREATE TABLE IF NOT EXISTS iteration_log (
    id              BIGINT          AUTO_INCREMENT PRIMARY KEY,
    task_id         BIGINT          NOT NULL                   COMMENT '關聯任務',
    from_status     VARCHAR(30)     NOT NULL                   COMMENT '轉換前狀態',
    to_status       VARCHAR(30)     NOT NULL                   COMMENT '轉換後狀態',
    triggered_by    VARCHAR(30)     NOT NULL                   COMMENT 'PM | MANAGER | SA | DBA | SE | BACKEND_PG | FRONTEND_PG | ARCH_ROLLBACK | SYSTEM',
    note            VARCHAR(500)    DEFAULT NULL               COMMENT '補充說明',
    created_at      DATETIME        NOT NULL DEFAULT NOW(),

    FOREIGN KEY (task_id) REFERENCES tasks(id) ON DELETE CASCADE,
    INDEX idx_task_created (task_id, created_at)
) COMMENT = '任務狀態流轉記錄，完整追蹤 SDLC 歷程';


-- ============================================================
-- Table 6：error_library — 錯誤學習庫
-- ★ 越用越聰明：跨任務共用，記錄每個角色的常見錯誤
-- UNIQUE KEY 用 error_code（標準化代碼），避免 LLM 每次
-- 文字不同導致比對失敗（見 spec/07_risk_and_improvements.md）
-- V2：Error Code 改為通用版（不限定特定語言/框架）
-- ============================================================
CREATE TABLE IF NOT EXISTS error_library (
    id                  BIGINT          AUTO_INCREMENT PRIMARY KEY,
    agent_type          VARCHAR(20)     NOT NULL               COMMENT 'PM | SA | SE | SECURITY | QA | DBA | BACKEND_PG | FRONTEND_PG',
    error_code          VARCHAR(50)     NOT NULL               COMMENT '標準化代碼，如 ERR_PG_NO_TRANSACTION',
    error_pattern       VARCHAR(300)    NOT NULL               COMMENT '人類可讀的錯誤描述',
    prevention          TEXT            NOT NULL               COMMENT '預防方法，注入下次 subagent 的 Prompt',
    example             TEXT            DEFAULT NULL           COMMENT '具體範例（來源任務的情境）',
    source_task_slug    VARCHAR(100)    DEFAULT NULL           COMMENT '首次出現的任務 slug',
    occurrence_count    INT             NOT NULL DEFAULT 1     COMMENT '累積發生次數',
    last_seen           DATETIME        NOT NULL DEFAULT NOW() COMMENT '最後一次發生時間',

    UNIQUE KEY uq_agent_code (agent_type, error_code),
    INDEX idx_agent_count (agent_type, occurrence_count DESC)
) COMMENT = '跨任務錯誤學習庫，每次審查被拒絕後自動累加';


-- ============================================================
-- 初始化：預載標準化 Error Code（通用版，不限定特定語言/框架）
-- ============================================================
INSERT INTO error_library (agent_type, error_code, error_pattern, prevention, occurrence_count)
VALUES
    -- PM Agent
    ('PM', 'ERR_PM_VAGUE_CRITERIA',     '驗收條件模糊（無法測試）',          '每個需求至少 2 個可測試的驗收條件，避免「系統應友好」這類描述', 0),
    ('PM', 'ERR_PM_MISSING_SCOPE_OUT',  '未定義範圍外功能',                  '明確列出 Out of Scope，防止需求邊界不清', 0),
    ('PM', 'ERR_PM_NO_ASSUMPTION',      '未列出假設條件',                    '需求不明確時必須列出假設，不得中斷流程', 0),
    ('PM', 'ERR_PM_WRONG_PROFILE',      'Project Profile 技術棧不合理',      '確認語言+框架相容、required_agents 與 database/frontend 需求一致', 0),

    -- SA Agent
    ('SA', 'ERR_SA_NO_OPERATION_ID',    'API endpoint 缺少唯一識別',         '每個 endpoint 必須有 operationId 或唯一函數名，SE 據此生成方法名稱', 0),
    ('SA', 'ERR_SA_INCOMPLETE_RESPONSE','Response schema 不完整',            '每個 endpoint 必須定義成功和錯誤回應格式', 0),
    ('SA', 'ERR_SA_WRONG_HTTP_METHOD',  'HTTP Method 不符 RESTful 慣例',     '查詢用 GET，新增用 POST，更新用 PUT，刪除用 DELETE', 0),
    ('SA', 'ERR_SA_MISSING_MODULE',     '架構缺少必要模組/類別定義',         '依 FRD 功能逐一確認每個模組/類別都有定義', 0),
    ('SA', 'ERR_SA_PROFILE_MISMATCH',   '設計不符 Project Profile 技術棧',   '設計必須嚴格遵守 profile.json 指定的語言、框架和架構風格', 0),

    -- SE Agent
    ('SE', 'ERR_SE_WRONG_DEPENDENCY',   '專案設定檔依賴與技術棧不符',       '確認 database.type 和 framework 後選擇正確的驅動和依賴', 0),
    ('SE', 'ERR_SE_NO_DOC_ANNOTATION',  '缺少 API 文件註解',               '所有 API 入口必須有文件註解（依框架慣例）', 0),
    ('SE', 'ERR_SE_INCOMPLETE_SKELETON','骨架不完整，方法體非 TODO placeholder', '骨架方法體統一用 TODO placeholder（依語言慣例的拋出方式）', 0),

    -- DBA Agent
    ('DBA', 'ERR_DBA_WRONG_SYNTAX',     'DDL 語法與目標資料庫不符',          '確認 database.type 後使用對應語法（NVARCHAR/VARCHAR/VARCHAR2 等）', 0),
    ('DBA', 'ERR_DBA_MISSING_INDEX',    '缺少查詢必要的索引',               '針對每個查詢的 WHERE/ORDER BY 欄位設計索引', 0),
    ('DBA', 'ERR_DBA_WRONG_MODEL_NAME', '模型名稱不符 arch_contracts',       '從 arch_contracts 查詢鎖定的 ENTITY_CLASS/DATA_MODEL 名稱，嚴格使用', 0),
    ('DBA', 'ERR_DBA_ORM_MISMATCH',     'ORM 映射不符框架慣例',              '依 framework 使用對應 ORM（JPA/SQLAlchemy/Prisma 等）', 0),

    -- Backend PG Agent（通用版）
    ('BACKEND_PG', 'ERR_PG_NO_TRANSACTION',    '寫入操作缺少交易管理',              '所有寫入操作必須包裹在交易中（依框架慣例）', 0),
    ('BACKEND_PG', 'ERR_PG_RAW_SQL',           '直接寫 SQL 未用 ORM/Repository',   '業務邏輯應使用 ORM/Repository 方法，不直接寫 raw SQL', 0),
    ('BACKEND_PG', 'ERR_PG_EMPTY_CATCH',       '空的錯誤處理塊',                   '不使用空的 catch/except，至少記錄 log 或拋出自訂例外', 0),
    ('BACKEND_PG', 'ERR_PG_HARDCODED_VALUE',   '硬編碼設定值',                     '設定值使用環境變數或框架的設定管理機制', 0),
    ('BACKEND_PG', 'ERR_PG_MISSING_TEST',      '函數/方法缺少測試',               '每個核心函數/方法至少一個測試案例', 0),
    ('BACKEND_PG', 'ERR_PG_UNHANDLED_ERROR',   '錯誤未處理',                       '所有可能失敗的操作必須有錯誤處理', 0),
    ('BACKEND_PG', 'ERR_PG_WRONG_NAMING',      '命名不符 arch_contracts',          '從 arch_contracts 確認名稱後再使用', 0),

    -- Frontend PG Agent
    ('FRONTEND_PG', 'ERR_FE_WRONG_API_URL',        'API URL 與 spec 不符',              'URL 嚴格依照 spec.md 的 path，包含大小寫', 0),
    ('FRONTEND_PG', 'ERR_FE_WRONG_HTTP_METHOD',     'HTTP Method 與 spec 不符',          'fetch/axios 的 method 必須與 spec.md 一致', 0),
    ('FRONTEND_PG', 'ERR_FE_WRONG_REQUEST_FIELD',   'Request 欄位名與 spec 不符',        'Request body 欄位名必須與 spec.md requestBody schema 一致', 0),
    ('FRONTEND_PG', 'ERR_FE_WRONG_RESPONSE_PARSE',  'Response 欄位解析與 spec 不符',     '解析欄位名必須與 spec.md response schema 一致', 0),
    ('FRONTEND_PG', 'ERR_FE_NO_ERROR_HANDLER',      '未處理 API 錯誤回應',              '依 Error Handler 定義的格式處理 error.code + error.message', 0),

    -- Cross-validation
    ('SE', 'ERR_API_CONTRACT_MISMATCH', 'Backend/Frontend API 合約不一致',  'SE Review 時交叉比對 Backend 和 Frontend 的 API 欄位名', 0),

    -- SECURITY Agent（資安審查員）
    ('SECURITY', 'ERR_SEC_SQL_INJECTION',       'SQL 注入風險（字串拼接查詢）',        '使用 ORM/參數化查詢，native query 用 :param 綁定，禁止字串拼接 SQL', 0),
    ('SECURITY', 'ERR_SEC_MISSING_AUTHZ',       '敏感端點缺少授權控制',                '敏感端點加授權（@PreAuthorize 等），採 deny-by-default，做資源擁有權檢查', 0),
    ('SECURITY', 'ERR_SEC_HARDCODED_SECRET',    '硬編碼密鑰/連線字串/密碼',            '密鑰改由環境變數/vault 載入，不進原始碼與設定檔', 0),
    ('SECURITY', 'ERR_SEC_SENSITIVE_LOG',       'log 輸出敏感資料',                    '不記錄密碼/token/個資/完整卡號，敏感欄位遮罩', 0),
    ('SECURITY', 'ERR_SEC_NO_INPUT_VALIDATION', '輸入未驗證或未清理',                  'controller 加輸入驗證（@Valid 等），輸出對 HTML 做白名單清理防 XSS', 0),
    ('SECURITY', 'ERR_SEC_WEAK_CRYPTO',         '密碼明文儲存或弱雜湊',                '密碼用 BCrypt(cost≥12) 或 Argon2，不明文儲存', 0),
    ('SECURITY', 'ERR_SEC_CORS_WILDCARD',       'CORS 使用萬用字元或過寬',             'allowedOrigins 限定具體網域，正式環境禁止 *', 0),

    -- QA Agent（測試工程師）
    ('QA', 'ERR_QA_MISSING_ACCEPTANCE_TEST', '驗收條件缺少對應測試',              'FRD 每條驗收條件都要有可追溯（FR-xxx）的測試案例', 0),
    ('QA', 'ERR_QA_NO_BOUNDARY_TEST',        '缺少邊界/錯誤路徑測試',            '每個 API 涵蓋正常、邊界值、錯誤/例外、權限失敗路徑', 0),
    ('QA', 'ERR_QA_MOCK_ONLY',               '只用 mock 未做整合測試',          '整合/持久層測試用真實依賴（Testcontainers 等），不只靠 mock', 0),
    ('QA', 'ERR_QA_LOW_COVERAGE',            '測試覆蓋率不足',                  '整體（單元+整合）覆蓋率目標 ≥80%（若工具可量測）', 0)

ON DUPLICATE KEY UPDATE error_pattern = VALUES(error_pattern);


-- ============================================================
-- 驗證查詢（建立完成後可執行確認）
-- ============================================================
-- SHOW TABLES;
-- SELECT table_name, table_comment FROM information_schema.tables WHERE table_schema = 'agent_team';
-- SELECT agent_type, COUNT(*) as code_count FROM error_library GROUP BY agent_type ORDER BY agent_type;
