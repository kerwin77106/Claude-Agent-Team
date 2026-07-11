# team-workflow 強化計畫（簡化版）：自動平行開發 + QA + 資安

> 狀態：**待使用者確認**（尚未修改任何指令檔）
> 目標 repo：`C:\Users\User\Desktop\Kerwin\crazyproject\Agent Team`（source，改完需重裝 plugin 生效）
>
> 本版已移除：❌ git worktree、❌ Integrator 角色、❌ 新舊專案合併策略區分
> 原因：使用者實際用的是 `/workflows` 共用目錄平行（git 乾淨），非 git worktree；
> Integrator 唯一用途是合併 worktree，無 worktree 即多餘。

---

## 一、需求（使用者確認過的）

1. 把「手動派多個 subagent 平行開發」整合進 team-build，變成內建自動流程。
2. 平行採 **共用目錄模式**（`/workflows` 風格：進度可視、檔案直接落在專案目錄、git 不留分支/commit）。
3. 新增兩個角色：**QA / 資安審查員**。
4. 保留 team-build 原有治理：arch_contracts 鎖定、自動拆 chunk、error_library 學習、三層審查。

---

## 二、核心設計：自動平行（共用目錄）+ 治理

team-build 第二輪（PG 實作）現況偏「分批序列」spawn。改為：
**依鎖定的 arch_contracts 自動拆 chunk → 一次平行 fan-out 全部 PG（共用同一專案目錄）→ 統一驗證。**

- 一致性由 **arch_contracts 鎖定**保證（各 PG 吃同一份介面/類別/方法簽名，產出不會分歧）
- chunk 依 SERVICE_INTERFACE / MODULE_INTERFACE 自動不重疊拆分 → 平行寫檔天生少衝突
- 共用檔案（pom.xml 等依賴）由 orchestrator 事後統一整併（沿用現有邏輯）
- **不建 git 分支、不開 worktree、不需合併步驟** → 與使用者 `/workflows` 習慣一致

---

## 三、具體修改範圍

### 1. `commands/team-build.md`（主要）

**(A) 改寫「步驟 7：PG 平行實作」**
- 依 architecture_style 自動拆 chunk（沿用現有規則）
- **一次平行 spawn 全部 chunk 的 PG**（單一訊息多 Agent 呼叫 / Agent Teams），取代現行「分批序列」
- 所有 PG 共用同一專案目錄，各自負責不重疊的 service/module 檔案
- 進度以 orchestrator 摘要逐一回報（維持現有摘要格式）

**(B) 新增「步驟 8.7：QA 獨立驗證」**（在 8.5 編譯/測試後）
- spawn **QA** agent：讀 SPEC + FRD + 已實作程式，設計獨立整合 / 黑箱測試，
  涵蓋每個 API 的正常 / 邊界 / 錯誤路徑，執行並回報
- 失敗 → 記錄，交 `/team-review` 處理，**不阻塞**進入 REVIEWING

**(C) 邊界情況**
- Agent Teams 未啟用 → 退回序列（現有邏輯保留）
- 某 chunk 失敗 → 重新 spawn 該 chunk（現有邏輯保留）

### 2. `commands/team-review.md`
- 審查鏈插入資安：**SE → SECURITY → DBA → Manager**
- 新增資安審查段：SQL/XSS/命令 injection、authn/authz、硬編碼密鑰/連線字串、
  敏感資料 log、不安全反序列化、依賴已知漏洞
- 寫入 `review_records`（`reviewer_agent='SECURITY'`）

### 3. `commands/team-start.md`（PM 組隊邏輯）
- `required_agents` 可選集合新增 `"QA"`、`"SECURITY"`
- PM 判定預設：有測試框架 → 納入 QA；有 DB 或對外 API → 建議納入 SECURITY

### 4. `spec/02_agent_design.md` + `spec/05_agent_implementation.md`
- 新增兩個角色定義與完整 prompt persona：QA、SECURITY

### 5. `sql/01_create_schema.sql`
- **無需改結構**（`agent_type`、`reviewer_agent` 為 `VARCHAR(20)` 無 ENUM/CHECK 限制）
- 更新欄位註解（列出 QA / SECURITY）
- 可選：INSERT error_library 種子（QA / SECURITY 常見錯誤各 1~2 筆）

### 6. `README.md`
- 角色數 7 → 9（新增 QA、SECURITY），流程圖與角色表更新

---

## 四、交付步驟

1. 於 source repo 修改上述檔案
2. `git commit`（**不 push**，等使用者確認）
3. 使用者重裝 / 更新 plugin：
   `/plugin marketplace update claude-agent-team` → 或重裝 `team-workflow@claude-agent-team`
4. 建議：先用一個測試任務跑 `/team-build`，確認平行 fan-out + QA + 資安審查全流程

---

## 五、風險與備援

- **Agent Teams 未啟用** → 自動退回序列執行（現有邏輯），功能不中斷
- **平行寫檔衝突** → 因 chunk 依介面不重疊拆分 + 共用檔由 orchestrator 統一整併，風險低
- **plugin 更新覆蓋** → 改的是 source repo 並重裝，變更持久
