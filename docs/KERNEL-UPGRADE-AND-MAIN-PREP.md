# 内核升级准备 + main 推进准备（2026-12-24）

> 状态：**准备就绪，未执行**。内核未换、main 未动，等用户验收 1.0.7x 后确认再走。

## 一、MyDouyin 内核 edb70b6 兼容检查

目标版本：`edb70b6`（2026-12-24 10:23 +0800，fix(douyin): have the page confirm a search
told "not signed in" (#1093)）。注意本地 mydouyin-upstream 的 HEAD（4038e02，12-23）
比它旧，edb70b6 是已抓取但未合并到本地 main 的对象；升级时以 edb70b6 为准重新拉取。

检查方法：App 侧全部 `/api/v1/...` 字面量（49 条，含多账号 auth、companion、downloads、
plugins/market、douyin/share、danmaku、tvbox、search/suggest、live/comment、play/interact）
逐条对 edb70b6 `internal/core/server.go` 路由表（111 条）。

结论：
- **49/49 路由全部存在**，无删除、无改名。多账号（`auth/{mode}/accounts[/{id}/switch]`）、
  伴侣（`companion/discover|pair|status|sync|activate|saved`）、下载、插件市场、转发分享均在。
- iOS 桥接符号不变：edb70b6 `cmd/ioscore/main.go` 仍导出
  `MyDouyinCoreStart/Stop/Trim/Suspend/Resume/FreeString`，与 `MyDouyinCoreBridge.swift` 用法一致。
- 现行预编译内核是 `core-prebuild-20261223`（codemagic.yaml / build-ipa-prebuild.yml 引用），
  比 edb70b6 旧一天；升级 = 重新编 xcframework 并换预编译 Release，不是改 App 代码。

升级执行步骤（用户确认后）：
1. 手动跑 GitHub Actions「build core + IPA」（build-core-ipa.yml，workflow_dispatch，
   默认 macos-15）——它 checkout `margbug01/MyDouyin` 最新 main 编内核。
   ⚠️ 该 workflow 不锁 commit，跑之前确认上游 main 已包含 edb70b6（或就是想要的版本）。
2. 把新 xcframework 发成新的 `core-prebuild-YYYYMMDD` Release，
   改 codemagic.yaml 与 build-ipa-prebuild.yml 里的下载 URL（workflow 文件需用户在网页端改，
   Muse 的 GitHub App 无 workflows 权限）。
3. Codemagic 出一包真机回归：抖音流/点赞收藏（登录态）、多账号切换、伴侣配对、
   下载、插件市场、直播评论、弹幕、TVBox、搜索联想。
4. 回归不过：URL 改回 `core-prebuild-20261223` 即回滚，App 代码零改动。

风险：edb70b6 本身是登录/风控修复，无已知破坏性变更；真正风险在「上游 main 在跑构建那一刻
又进了新提交」，所以第 1 步要核对 commit。

## 二、main 推进准备（不实际合并）

现状：`main` = 官方 + CI（d7e465a 一线）；`dev` = 全部二开（1.0.77/build 88 及后续）。
用户规则：未经确认不得合并到稳定分支、不得覆盖自定义功能。

推进前置条件（全部满足才动）：
- [ ] 用户真机验收当前 dev 包（侧栏/顶栏/海报/徽章/弹窗/AI 全套）并明确说可以推进
- [ ] Codemagic 构建绿、IPA 可装、GitHub Release 自动上传确认可用
- [ ] 内核升级（上节）单独回归通过——不要和 main 推进挤在同一次变更里

推进方式（确认后执行，二选一，推荐 A）：
- A. 快进：把 main 指针直接快进到验收过的 dev commit（无合并提交、历史干净）。
  前提 main 是 dev 的祖先；若官方 main 已前进，先走 sync/upstream 分支分析再说。
- B. 合并提交：保留分叉历史，适合之后还要长期跟官方 main 对照时。

推进后：
- dev 继续作为日常开发分支；main 只接验收过的快进。
- 上游同步另开 `sync/upstream`：分析 → 编译 → 回归，不带无关重构，不自动合并。
- `Xg-ju/AidenK` 旧仓不删不重置（稳定后再议归档）。

回滚：main 指针指回推进前 commit 即可（推进前先记下旧 main SHA 并写进 Release 说明）。
