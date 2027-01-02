# 个人记账本 · iOS 26 原生重构分支

### 底栏切页（构建 30）

- 点按或完成有效拖动时，UIKit 在同一触摸事件中更新选中块和图标。主页面用短暂淡入淡出过渡，保留原布局、拖动、长按菜单和“减弱动态效果”设置。
- 刷新数据时在后台准备账本汇总、统计和首页流水。普通切页复用结果，返回首页沿用原来的筛选重置和预算显示周期。音效由独立任务串行播放。
- 模拟器使用额外 5,000 笔合成流水连续切页，检查选中状态、数据复用、账本切换及修改后的汇总。测试中的触摸回调耗时不代表真机整帧耗时。

### 设置和启动（构建 29）

- 设置移除“退出与重置”“导出数据 (JSON)”和“调试模式”。“其他”只保留“关于”。账号页仍可退出登录，多账本管理保留 CSV 导入与导出。
- 后台校验账号、检查版本时，设置和“云同步与备份”的按钮保持可用。检查期间的手动请求等待当前任务结束，只执行一次。等待中离开子页或切换账号时取消该请求。
- 直接打开已有原生加密账本。全新安装进入欢迎页，可登录后从云端拉取或手动选择已有 JSON 备份。启动不再扫描旧版网页数据。仅有未迁移旧数据的设备应先用支持迁移的版本完成迁移。原生库异常、有未完成的暂存或孤立记录时停止初始化，不用空库覆盖。

### 账号同步（构建 28）

- 本机先保存，再按原账号协议推送。上传前核对已有账号版本，版本回退时暂停上传。每批最多 40 项，先账本、分类和分组，再流水及设置。中途断网保留队列，重试时按原 ID 和修改时间核对回执。同步途中出现的新修改留给下一次。
- 云端报告已有新版时，客户端需读到对应版本才能清除该项。服务器可能先公布版本、后写入明细。版本推进后，至少等待 8 秒，在后续探测中重读最近 120 秒的版本范围。核对进度只写在本机加密库。此复查能减少并发写入漏读，无法保证跨设备同时修改同一条记录时保留所有版本。
- 自动同步失败后按 3、6、12、24、48、60 秒退避，限流后等 60 秒。手动同步可立即重试。iOS 挂起进程时不保证后台执行。设备恢复联网后重新验证账号，预算修改也按设置的自动同步延时处理。
- 自动退出或服务端确认会话失效时，有待同步记录或待上传原图就锁定加密库。只有原账号重新登录后才能继续。没有待同步项的自动退出以及手动确认退出账号，仍按原规则清空本机。云端接口、D1 表、图片键和 WebDAV 备份格式不变。
- 验收使用临时数据库和模拟接口。测试覆盖明细迟到、版本回退、冲突回执、分批中断重试和过期保护，未连接生产账号。

### iOS 26 交互（构建 27）

- **底栏**　从任一导航项横拖，玻璃选中块与图标高亮跟手移动，松手才切页。松在加号、拖离或中断会回原位。轻点加号仍打开记账菜单，长按第二项仍可切换统计与 AI。顶部操作区、键盘收放和撤销提示使用系统玻璃材质。
- **记账**　按键提供回弹和按设置启用的触感，长按删除连续退格。金额使用数字过渡，公式保持完整。下拉标题栏先收键盘，有内容的草稿需确认放弃。
- **首页与统计**　在首页周期栏、汇总卡片和统计摘要上横滑切换日期区间。保存后短暂标出首页可见的对应流水，不跳滚、不改筛选。
- **转场**　主页面切换使用淡入淡出。点设置行进入子页面时从对应行展开。系统“减弱动态效果”开启时保留手势，减少位移和回弹。

首启与设置子页使用系统 `NavigationStack`，保留现有标题、返回入口和页面顺序。首启和设置在导航页内只应用一次容器安全区，保留系统键盘避让。切换主页面时底栏保持原位。沿用旧版 iOS 键盘出现时隐藏底栏、键盘完全收起后再显示的规则。自动记录沿用两步表单，由 iOS 全屏呈现和关闭。保存后核对列表和批量菜单的实际画面。JSON 导出选项从设置页的可见区域弹出。移除首页和统计页的整屏入场位移，金额使用系统数字过渡。弹层仅在切换界面时执行过渡，尊重系统“减弱动态效果”。同步、图片、保存和连接进度图标沿用原图形，使用 SwiftUI 旋转动画，切到后台时停止。

共享方案 `PersonalLedgerReview` 使用正式应用承载模拟器测试。模拟器验收和设备包构建分别报告结果。验收在独立的 iOS 26 模拟器执行两个 Swift 包的测试，[XCUITest](ios/Verification/UITests/BottomBarUITests.swift) 通过新装流程创建测试账本并在屏幕上横拖、轻点和长按底栏。另核对 97 张系统渲染截图，测试资源不会打入正式应用。测试库按用例使用独立的临时目录，验收结束后随模拟器清理，避免界面退出过程中删除仍在使用的 SQLite 文件。

本分支的 [原生验收流程](.github/workflows/native-ledger.yml) 仅面向 `codex/ios-26-native-parity`。推送提交说明带有“【原生验收】”的版本时，GitHub macOS 使用 Xcode 26 编译原生应用并核对未签名 IPA 的标识、最低系统和资源。应用构建只需要 Xcode 与两个本地 Swift 包。只调整测试或截图检查时，可以用“【模拟器验收】”在 macOS 15 上单独运行 Xcode 26 模拟器验收，避免重复打包设备版。

当前分支从 `main` 的 `983da94` 开始。原生开发目标仅包括 iPhone 和 iPad，沿用原应用的 `com.personal.ledger.pwa` 标识和 `personalledger` URL Scheme。保留原版页面结构、入口与交互。

[原生 Xcode 工程](ios/PersonalLedger.xcodeproj) 使用共享方案 `PersonalLedger`，版本为 7.7.1，构建号为 30。新工程沿用原图标和启动图，独立引用两个本地 Swift 包。旧版网页和 Android 源码留作对照。本分支禁用 Android 与旧版 Capacitor 的构建任务。[启动与升级说明](ios/NATIVE.md) 包含侧载签名条件、启动规则和验收清单。

[LedgerCore](ios/LedgerCore/README.md) 是独立的本机 Swift 包，包含原生加密存储、记账规则和原账号协议字段映射。沿用现有原生库路径、钥匙串和数据库结构。

[LedgerUI](ios/LedgerUI/README.md) 包含原生首页、支持拖动的 UIKit 液态玻璃底栏，以及从首页打开的预算设置、搜索和图片浏览器。预算沿用即时保存，搜索历史只保存在本机。用户打开附件时优先读取本机图片，缺图可用原账号的既有 GET 接口读取。首次设置与恢复已由原生启动流程接入。

[记账录入和编辑](ios/LedgerUI/Sources/LedgerUI/Entry) 已接到底栏加号、首页流水和搜索结果。普通本先选分类，买卖本先选类目，沿用原来四行计算键盘、图片和备注、批次、卡密及入账汇率规则。本机保存会同时写入原图、待上传记录、流水及待同步队列。仅在确认移除、保存成功、图片无其他引用且原账号登录有效时才尝试调用已有图片删除接口。账号同步按原对象键上传待传原图。

[统计和占比明细](ios/LedgerUI/Sources/LedgerUI/Statistics) 已接入底栏第二个位置的统计模式。按周、月、年查看分类或分组占比、柱图和走势，保留原版日均、笔均、频次和极值。买卖本统计第三卡显示结余，首页第三卡显示已实现利润。点扇区或列表打开明细，点流水编辑，点图片预览，长按流水回首页定位。沿用当前账本、汇率和历史批次，不增加网络接口或存储字段。

[底栏账本管理](ios/LedgerUI/Sources/LedgerUI/Ledgers) 沿用右上角加号和页内创建表单。支持记账本、买卖本和原有 61 种显示货币。点卡片切换账本，按全账本流水汇总金额和笔数。只有非当前账本显示删除入口。确认后在本机软删除该账本及所属流水，保留分类、分组和图片。

[设置中的多账本管理](ios/LedgerUI/Sources/LedgerUI/Settings/BookSettingsView.swift) 保留全屏新建、居中编辑、八种主题色和原版深浅色示意图。有流水后锁定类型。设置页可删除当前账本并切换到首个剩余账本，至少保留一本。默认账本弹层沿用主题色圆点和选中勾，启动仍优先上次使用。

[CSV 导入](ios/LedgerCore/Sources/LedgerCore/LedgerImport.swift) 写入当前账本，[CSV 导出](ios/LedgerCore/Sources/LedgerCore/LedgerExport.swift) 按账本和可选起止日期生成原版 36 列文件。为防误覆盖，手动导入暂按同账本已有 ID 跳过、跨账本冲突重分配 ID 并更新批次引用处理。跳过已删除行，校验失败整批回滚。账号接口、云端存储和 WebDAV 合并规则保持原样。

[原生分类管理](ios/LedgerUI/Sources/LedgerUI/Settings/CategorySettingsView.swift) 仅管理当前账本。普通本保留分组、记账页分组显隐、未归组筛选和四列拖动排序。删除模式可以编辑分类或转移关联账目。买卖本保留物品类型、买卖手续费和各自货币。分类编辑沿用原 13 组 176 个图标。清理重复项时跳过其他账本引用的旧分类，普通商品和卡密分开处理。[分类转移](ios/LedgerCore/Sources/LedgerCore/CategoryTransfer.swift) 同步处理流水、分组、自动规则、备注和待同步项，不改云端存储方式。

[自动记录](ios/LedgerUI/Sources/LedgerUI/Settings/AutoRecordsView.swift) 沿用原版的四项摘要、全部启停菜单、逐条操作和[两步表单](ios/LedgerUI/Sources/LedgerUI/Settings/AutoRecordEditor.swift)。仅普通记账本可用。停用期间不记账，重新开启会从上次执行时间或创建时间补记。已编辑或已删除的同日流水保持原样。原生应用在前台按本地时间检查，沿用原 `autoRecords` 设置和同步队列。

[图片缓存](ios/LedgerUI/Sources/LedgerUI/Settings/ImageCacheView.swift) 保留“设置 → 管理 → 图片缓存”入口、“存储空间”标题、已缓存张数与容量、五档上限和清空确认。默认 200 MB。启动约 10 秒后按最久未查看的顺序清理超额缓存。修改上限不立即删图。[本机清理](ios/LedgerCore/Sources/LedgerCore/ImageCache.swift) 保留待上传原图和流水引用。无有效图片下载会话时，仍被流水引用且没有同尺寸待上传副本的图片也会保留。

[操作历史](ios/LedgerUI/Sources/LedgerUI/Settings/OperationHistoryView.swift) 读取本机所有账本的历史，按时间倒序显示新增、编辑、删除、撤回、导入和导出。保留未知类型和旧记录的目标标识。每次批量修改、删除或撤回各记一条。操作历史与同步日志分开，沿用原版 CSV 导入逐笔新增和导出不另记历史的行为。

[个性化设置](ios/LedgerUI/Sources/LedgerUI/Settings/AppearanceSettingsView.swift) 沿用主题设置和界面布局两个入口。自动、浅色、深色三种模式与八个主题色作用于页面和原生底栏。键盘高度为 20% 至 60%，最低 250 点，分类每行 4 至 6 个。字体增强用于记账分类。震动、强度和操作音效保留在设置首页。修改后即时显示，保存时只写变化的设置字段，不改各账本自身的主题色。

[快捷方式](ios/LedgerUI/Sources/LedgerUI/Settings/ShortcutSettingsView.swift) 保留右上角和列表底部的新建入口，最多四项。支持改名、切换账本与收支或买卖动作、上下移动和确认删除。失效项保留在设置中供修复，桌面只显示有效项。沿用原有 `homeQuickActions` 字段。[桌面快捷操作](ios/LedgerUI/Sources/LedgerUI/HomeQuickAction.swift) 的菜单发布和记账入口已接入原生场景。冷启动和运行中的 `personalledger://add` 支持金额、备注、类型、分类、账本名与两种账本编号。仅有图片时尝试读取剪贴板，拒绝后继续填写草稿，需手动保存。

[AI 数据助手](ios/LedgerUI/Sources/LedgerUI/Assistant) 沿用底栏第二个位置的长按菜单。支持历史抽屉、对话管理、推荐问题、离线查看、停止、重试、复制与查询依据。切到其他底栏页面后保留会话和进行中的问答。未配置时沿原路径转到设置标签，再从管理分组打开 AI 助手。

[AI 助手设置](ios/LedgerUI/Sources/LedgerUI/Settings/AssistantSettingsView.swift) 已接通 DeepSeek V4 Flash 和 Pro、密钥显隐、模型可用性测试、知情同意、保存、删除及七段使用说明。切换模型即时保存，输入中的新密钥需单独确认保存。删除会清空本机两份配置中的密钥和同意时间，保留对话。沿用原账号和 WebDAV 的配置格式。客户端比较 AI 配置更新时间，防止较旧的备份带回已删除的密钥。

[助手查询与回答](ios/LedgerCore/Sources/LedgerCore/AssistantAnswer.swift) 只提供目录、交易明细、聚合统计和买卖本统计四类只读工具。历史保存在本机加密库。沿用原有 DeepSeek 接口与知情同意设置，提问时可向模型发送问题、对话上下文和需要的查询结果，不上传整库或附件。主动点“换一批”可在线获取不含账本数据的推荐问题。打开页面和恢复历史不自动请求模型。开发核对期间未访问模型或真实账本。

[设置与同步日志](ios/LedgerUI/Sources/LedgerUI/Settings) 已接到底栏设置、首页和统计的云状态入口。设置首页保留默认账本弹层、震动强度、文字对比度及音效。账号页实现登录注册、自动退出、同步间隔和手动操作。同步日志按原顺序展示最近 50 条。[关于](ios/LedgerUI/Sources/LedgerUI/Settings/AboutView.swift) 沿用钱包图标、名称、版本日期和原版 42 个版本的 162 条说明。云同步与备份内保留账号退出确认，主动确认后会清空本机账本和未同步内容，云端保留。

[账号同步](ios/LedgerCore/Sources/LedgerCore/AccountSync.swift) 沿用原账号接口、字段白名单、图片键与增量回执。首次全量读取失败时停止接管，防止误向已有账号上传全量本机数据。[WebDAV 备份与恢复](ios/LedgerCore/Sources/LedgerCore/Backup.swift) 都会先读取、合并，再写回变化的文件。沿用旧版文件与配置范围，备份可含 WebDAV 密码和 AI 密钥。原生工程未用真实服务器验证。

[首启、账号和恢复](ios/LedgerUI/Sources/LedgerUI/Onboarding) 保留原版欢迎页的五个入口。创建新账本与暂不登录都进入同一命名页，默认名称为“个人生活”。首次登录或注册先完整拉取，已有账本直接使用，拉取失败不建本。首启标记保存在原生库，创建或恢复成功后关闭。

[本地 JSON 恢复](ios/LedgerCore/Sources/LedgerCore/FirstRunBackup.swift) 不沿用登录会话。WebDAV 配置和 AI 密钥可分别选择，默认都关闭。恢复后仍需重新登录，自动备份保持关闭，AI 查询需重新授权。导入只写本机，不改动服务器存储格式。

[首页、录入、统计、账本、助手、设置及首启验收代码](ios/LedgerUI/Tests/LedgerUITests/HomeReview.swift) 用合成数据加载正式 SwiftUI 视图，预留九十七个 iOS 验收场景。验收时按编号导出原生窗口的 PNG，截图齐全后仍需逐页核对效果。

**原生工程验收状态**　已完成应用入口和两个 Swift 包的源码接入。构建和模拟器结果以对应提交的 GitHub Actions 记录为准。同签覆盖与真机数据一致性仍需单独核对。

本分支不调整已部署的 Worker、服务端表结构、对象键名或备份格式。原版源码及以下说明保留作历史行为和协议的核对依据。重签安装可能改变应用标识，请保留旧安装和本机数据，避免卸载、退出账号或清空数据。

---

# Personal Ledger PWA

Personal Ledger PWA is a privacy-friendly, local-first, self-hostable personal bookkeeping PWA.

It is an early-stage public repository under active maintenance. The app can run as a browser/PWA-first ledger, and the repository also includes Capacitor projects for Android and iOS packaging.

中文简介：Personal Ledger PWA 是一个隐私友好、本地优先、可自托管的个人记账 PWA，支持离线使用、多账本、图片附件、WebDAV 备份，以及可选的 Cloudflare 同步后端。

Online demo / 在线体验：<https://personal-ledger-pwa.pages.dev/>

## 7.7.1 更新（2026/10/11）

- 修复添加、编辑分类弹窗的滚动穿透，优化 iOS 边缘手势、键盘与安全区域适配。
- 分类图标扩充至 176 个，新增 13 类标签和默认选中的“全部”标签。
- 首页新增正序 / 倒序日期排序，以及关闭 / 金额从大到小 / 金额从小到大的三状态金额排序。
- 网页、Android 与 iOS 版本统一为 7.7.1；iOS 构建号为 23，Android versionCode 为 24。完整更新日志见 `changelog.ts`。

## 7.7.0 更新（2026/10/06）

- 默认长期登录，支持从不 / 一周 / 一个月 / 一年自动退出；退出时重置本机数据，云端数据保留。
- 搜索历史在当前设备持久保存；分类管理支持排序、确认删除、使用次数提示与关联账目转移。
- 分类组支持唯一归属、未分组筛选、支出/收入标签及录入页可折叠卡片；修复 iOS 分类组面板底部滚动遮挡。
- 新建账目先选择分类再显示录入控件，优化底部导航液态玻璃效果与背景可读性。
- 改善云端拉取超时与重试，保持既有多设备冲突处理；修复 iOS 自动主题跟随系统并隐藏滚动指示器。
- 网页、Android 与 iOS 版本统一为 7.7.0；iOS 构建号为 22，Android versionCode 为 23。完整更新日志见 `changelog.ts`。

## Highlights

- Local-first personal finance records stored primarily in IndexedDB.
- Installable PWA with offline-capable static assets through `vite-plugin-pwa` and Workbox.
- Multiple ledgers, income/expense records, trading-style ledgers, categories, groups, budgets, search, batch operations, and statistics.
- Ledger display currency can be changed per ledger. Existing data defaults to CNY, and displayed totals are converted from the CNY base amount.
- Image attachments with local caching and optional remote object storage.
- WebDAV backup for file-based backup and restore flows.
- Optional Cloudflare Worker sync backend using D1, KV, and R2, based on the implementation in `cloudflareworker/`.
- React + TypeScript + Vite frontend, confirmed by `package.json`.
- Capacitor-based Android and iOS project scaffolding for native packaging.

## Why This Project Fits Codex Security

Personal Ledger PWA handles personal finance data and several sensitive data flows. It is a practical target for security review because the code touches:

- Personal finance records, categories, ledgers, budgets, notes, and exports.
- IndexedDB and limited local storage state.
- WebDAV URLs, usernames, and passwords entered by users at runtime.
- Cloudflare Worker authentication and sync APIs.
- D1, KV, and R2 storage for optional account sync and image attachments.
- Image upload, caching, retrieval, and deletion behavior.
- PWA and service worker caching behavior.

The goal of a Codex Security review would be to improve data protection, authentication boundaries, storage safety, backup safety, and deployment guidance without overstating the project's maturity.

## Current Features

- Local ledger creation and management.
- Accounting ledgers for income and expense records.
  - The home transaction filter row includes a date-sort toggle on its right. 正序 is the default (newest first); 倒序 shows oldest first. Both day groups and records within each day follow the selected direction, including filtered income/expense and trading records. Sorting changes only the displayed order, not totals or stored records.
  - An amount-sort button sits immediately before the date toggle and cycles through off (default), largest first, smallest first, then off. Active amount sorting compares individual record amounts by magnitude across the entire selected period and current type filter, using the date direction to break ties. The list becomes a single card with dates on each record, so day grouping cannot interrupt the amount order. Turning it off restores day groups and the selected date direction. Income, expense, balance, stored records and selection remain unchanged.
- New entries open on category selection with no default category and no amount/notes/keypad footer. Selecting a specific category (not just expanding a group) reveals the entry controls and numeric keypad. Switching income/expense while creating an entry clears the previous category and returns to category selection. Editing an existing transaction retains its valid saved category; missing/deleted categories require selection again rather than falling back to the first category. Trading category selection follows the same keypad gating.
- Trading-style ledgers for buy/sell records, inventory-like quantity tracking, fees, realized profit, and card-key style items.
- Trading categories can set separate buy and sell currencies. New foreign-currency buy/sell records keep the original currency amount plus an exchange-rate snapshot while storing CNY as the base amount for inventory, cost, and profit math.
- Category and category group management per ledger.
  - Add/edit category sheets render outside the background scroll container. While open, the settings scroller is locked and background controls are inert; a single keyboard-aware, safe-area-padded sheet scroller contains the form and icon picker. Overscroll containment plus an iOS boundary-gesture fallback prevents scrolling the page behind the sheet. Closing restores the background position and controls.
  - Category icons include an 全部 tab followed by 13 labeled category tabs (food, shopping, digital products, transport, health/home, study/work, finance, animals, plants, weather, water/fire/nature, hobbies, and general), with 176 selectable icons and Chinese accessible names. Add/edit sheets open on 全部 by default. Switching tabs preserves the selected icon, including the saved icon while editing. Existing icon keys remain supported.
  - Each group has an Eye/EyeOff toggle immediately before its delete button, enabled by default. In accounting-ledger expense/income entry, enabled groups appear as separate cards named after the group, initially collapsed; tapping the header expands/collapses the category choices. A category belongs to one group at most and never repeats in the normal list below. Disabled groups return their owned categories to the normal list; hiding a group does not release its ownership. Deleted, foreign-ledger, and opposite-type members are excluded; empty cards are omitted. Eye preferences are saved in `AppSettings.categoryGroupVisibility` and follow account settings sync and WebDAV backups. Expansion state resets when opening the entry page or changing ledger/type. Trading category pickers retain their existing behavior.
  - The filter button between income/expense tabs and the mode button shows only categories not assigned to any active group, with the current count. It respects the selected ledger/type and ignores eye visibility. Filtered dragging preserves hidden category positions. Create/edit group dialogs still show categories owned by other groups, but disable them in gray and show 所属 plus the owner name beneath. The current group's own members remain selectable. Group saves recheck ownership inside an IndexedDB transaction; concurrent saves cannot claim the same category. Legacy overlaps are resolved in group order in current views and cleaned from stored references on group save/reorder. Category transfer retains the destination's existing group; an unassigned destination inherits the source's group.
  - Entering category management starts in drag sorting mode; the mode button switches to deletion/editing mode and back. The green 添加 card is always the first grid item in either mode, shares the same grid width and row height as category cards, and is not part of the draggable category order. 删除所有分类组 first opens an in-app confirmation naming the ledger and group count; cancellation does nothing, and only 确认删除 removes the groups included in that confirmation. Categories and transactions are retained.
  - Deleting a category used by transactions or automatic record rules opens 转移分类. Deletion prompts explicitly show 当前有 N 个账目使用该分类, counting only non-deleted transactions in the current ledger; automatic record rule usage is shown separately. Choose another active category in the current ledger with the same income/expense type (and the same normal/card-key subtype for trading categories), then select 转移并删除. Transactions retain their amounts, dates, attachments, currencies, and trade allocations; group membership, automatic record rules, and category note history follow the destination. The original category is soft-deleted. These changes and their sync queue entries commit in one IndexedDB transaction, so failures leave the original data intact. Deleted transactions remain deleted. Cancelling the page makes no changes; if no compatible destination exists, add one before retrying.
  - Group counts, create/edit checkboxes, and saved membership all use the latest non-deleted categories in the current ledger. Duplicate, missing, deleted, and other-ledger category IDs are excluded. Saving a group removes those stale references, and switching ledgers closes an open group editor to prevent saving into another ledger. Both create and edit use separate 支出/收入 tabs, retaining selections across tabs and saving both types together; the header shows the total selected count and each tab shows its selected count. Income-only groups open on the income tab; other groups and new groups default to expense. Category renames, additions, removals, and ordering changes are reflected from the current category state. The group editor is mounted directly under `document.body` through a portal, outside the settings momentum scroller. Its grid reserves a fixed action header and an explicitly constrained single scroll area with vertical touch scrolling, iOS momentum scrolling, and scrollable bottom safe-area padding. Height remains 78% of the usable viewport (680px maximum) across tab switches; in native iOS the usable viewport also excludes the keyboard because `KeyboardResize.None` leaves the WebView full height. The category grid has no separate height limit or nested scrollbar. Tapping the backdrop outside the panel cancels the editor and discards unsaved changes, just like the Cancel button; interactions inside the panel do not dismiss it. Manual iOS check: in both create and edit, scroll each type to the final row, select its checkbox, focus the group name to show the keyboard, and repeat scrolling before and after dismissing the keyboard. The final row should remain reachable above the home indicator/keyboard and the action header should remain fixed.
- Daily, weekly, monthly, and yearly statistics with charts.
- Automatic theme follows live system color-scheme changes and refreshes when the web page or native iOS app returns to the foreground; explicit light/dark settings remain fixed. The resolved scheme applies to the document background and native web controls without changing or synchronizing the saved 自动 setting. Ledger management hides its scrollbar while retaining scrolling, and the iOS WebView disables native scroll indicators as well. Manual iOS check: choose 自动, switch system light/dark appearance both while the app is active and while it is in the background, then reopen it; the app should follow each change. Explicit 浅色/深色 should ignore later system changes.
- In the native iOS app on iOS 26 or later, bottom navigation uses Apple's official `UIGlassEffect` in a UIKit `UIVisualEffectView`, with native buttons and system menus connected to the existing React workflows through the `NativeBottomBar` Capacitor plugin. The five positions remain Home, Statistics/AI, Add, Ledgers, and Settings. Tap Statistics/AI to open the remembered mode; long-press it to choose Statistics or AI. Tap or long-press Add to choose expense/income, or buy/sell in a trading ledger; selection opens the existing entry page. Theme, ledger accent color, and selected tab stay synchronized. The bar yields to onboarding, entry/search/budget screens, web dialogs or controls overlapping its area, and the native keyboard, then returns when they close. The WebView remains full height, preserving existing content and AI composer spacing.
  - The glass material declares a native capsule corner configuration and completes layout before showing. Whole-bar interactive deformation is disabled; native buttons and menus retain their interactions. Updates configure only buttons whose mode, selection, or accent changed, and avoid repeated visibility changes or implicit reconfiguration animations. Overlay checks filter out low-layer page decoration before measuring layout. Manual regression check: repeatedly long-press to switch Statistics/AI, then open and close both entry types; the bar should keep its capsule outline without flashing a rectangular strip.
  - Browser/PWA (including iOS Safari), Android, older iOS, and native builds without the plugin retain the existing web bar. It uses 10% white tint (12% dark tint), 4px blur, and SVG capsule-rim refraction on Chromium; Safari/Firefox use the translucent soft-focus surface. The web bar is replaced only after native support is confirmed. Approach references: [kube's refraction explanation](https://kube.io/blog/liquid-glass-css-svg/) and [a DOM refraction implementation](https://github.com/xcyberpunkx0/liquid-glass).
  - Manual iOS check: on iOS 26+, switch among all four pages; long-press Statistics, select AI, switch away and back, and confirm the mode and conversation remain. In both accounting and trading ledgers, tap and long-press Add and verify the correct two actions open the corresponding existing entry flow. Open and close search, budget, and category/group dialogs; the bar must not cover their controls. Show/dismiss the AI keyboard and confirm the composer stays reachable and the bar returns. Switch light/dark/automatic themes and ledger colors, then rotate the device. Older iOS and Safari should retain working web navigation.
- Read-only DeepSeek AI assistant for natural-language transaction lookup, deterministic aggregation, category/group analysis, and trading-ledger summaries.
- Budget display, progress tracking, and budget target inputs follow the current ledger display currency while keeping CNY as the stored base.
- Search, filtering, batch edit, batch delete, and undo delete flows.
- JSON and CSV import/export.
- Operation logs and backup logs.
- Image attachments for records.
- Manual and scheduled WebDAV backup.
- Optional account-based Cloudflare sync.
- PWA installation and offline static asset caching.
- Capacitor integration for keyboard handling, haptics, file export, system sharing, deep links, and iOS home screen quick actions.

## Tech Stack

### Frontend

- React 18
- TypeScript
- Vite 5
- Tailwind CSS
- Recharts
- Lucide React

### Local Data And Offline Layer

- Dexie
- IndexedDB
- `vite-plugin-pwa`
- Workbox

### Mobile Packaging

- Capacitor
- Android native project
- iOS native project

### Optional Sync And Backup

- WebDAV
- Cloudflare Worker
- Cloudflare D1
- Cloudflare KV
- Cloudflare R2

## Repository Structure

```text
.
├─ components/          React UI views and interaction components
├─ contexts/            App state and workflow orchestration
├─ services/            IndexedDB, sync, WebDAV, image, and helper services
├─ android/             Capacitor Android project
├─ ios/                 Capacitor iOS project
├─ cloudflareworker/    Optional Cloudflare Worker backend and Wrangler config
├─ docs/                Project notes and migration planning docs
├─ capacitor.config.ts  Capacitor configuration
├─ vite.config.ts       Vite and PWA configuration
└─ README.md
```

## Architecture Notes

The core app is local-first. Ledger operations are written to IndexedDB before the UI reports success, so records remain available while offline.

The local IndexedDB database stores ledgers, categories, category groups, transactions, settings, operation logs, backup logs, cached images, pending image uploads, a sync queue, and AI conversation tables. The DeepSeek API key is part of the main application settings, with the dedicated `aiConfig` table retained as a compatibility mirror for earlier AI builds. Ledger display currency, trading category buy/sell currencies, transaction original-currency amounts, and exchange-rate snapshots are stored with the related records. Older local storage and earlier IndexedDB database names are migrated when supported by the current code, and missing currency fields default to CNY.

When optional Cloudflare sync is enabled, local changes are queued and later pushed to the Worker. If the network is unavailable, a session expires, or sync fails, local data is kept and the queue is retried later.

Exchange-rate lookup uses the public ExchangeRate-API Open Access endpoint through the Cloudflare Worker. The Worker exposes a CNY-base proxy, caches the provider response in `SYNC_KV` until the provider's next update time, and the frontend stores a local cache. Foreign-currency trading records require a fresh rate when they are created or edited; previously saved records keep their original snapshot and do not change when future rates update.

Image attachments are saved locally first. When cloud sync is configured, pending images can be uploaded to R2, while transactions keep attachment keys instead of embedding binary image data.

WebDAV backup is file-based backup, not real-time row-level sync. It stores ledger/settings data and transaction exports and uses retry behavior in the WebDAV service. Because the DeepSeek API key is part of the main settings, it is included in WebDAV `settings.json`; AI conversations and messages are not.

The AI assistant never connects DeepSeek directly to IndexedDB and never sends the full database to a model. DeepSeek selects from fixed read-only tool schemas, the frontend validates the call and calculates the requested filters or aggregates locally, and only the user question plus the necessary metadata/result rows are sent back to DeepSeek. No AI tool can call transaction mutation, import, backup, or sync workflows.

## Local Development

### Requirements

- Node.js 20 or newer
- npm

### Install Dependencies

Because this repository has a `package-lock.json`, CI-style installs should use:

```bash
npm ci
```

For day-to-day local development, `npm install` also works:

```bash
npm install
```

### Start The Dev Server

```bash
npm run dev
```

The Vite dev server is configured for:

```text
http://localhost:3000
```

### Build

```bash
npm run build
```

Production assets are written to:

```text
dist/
```

### Test

```bash
npm test
```

The AI analytics, synchronized API-key storage boundary, DeepSeek stream parser, and conversation context window have automated Vitest coverage.

### Preview A Production Build

```bash
npm run preview
```

## Deployment

### Static PWA Deployment

If you only need the local-first web app or PWA, build the frontend and deploy `dist/` to a static hosting platform.

```bash
npm ci
npm run build
```

The current Vite config uses `base: './'`, which is friendly to static hosting paths. Suitable hosts include Cloudflare Pages, GitHub Pages, Nginx, or other static file hosting. Configure HTTPS for PWA installation and service worker behavior.

The public Cloudflare Pages demo is available at:

```text
https://personal-ledger-pwa.pages.dev/
```

To publish the current build to Cloudflare Pages by direct upload:

```bash
npm run build
npx wrangler pages deploy dist --project-name personal-ledger-pwa --branch main
```

The hosted demo supports the local-first browser/PWA workflow by default. Account sync still uses the fixed Worker endpoint configured in `constants.ts`, so registration and login require a valid account or invite code for that backend.

### Optional Cloudflare Sync Backend

The optional sync backend lives in:

```text
cloudflareworker/worker.js
```

The Wrangler config is:

```text
cloudflareworker/wrangler.toml
```

The configured Worker name is:

```text
personal-ledger-sync
```

The Worker expects these bindings:

- `DB`: Cloudflare D1 database
- `SYNC_KV`: Cloudflare KV namespace
- `IMAGES_BUCKET`: Cloudflare R2 bucket

Sync reads allow up to 45 seconds for pulls and 25 seconds for version checks, with one bounded retry on a read timeout. The timeout covers decoding the entire response; writes and real authorization errors are not automatically retried. Transient timeouts retain the account session, local records, and pending sync queue. After a successful version check, a previous cloud-sync failure triggers a real synchronization attempt even if the version has not changed; the old error is cleared only after synchronization succeeds. Worker initialization batches schema checks and caches only successfully completed initialization, avoiding in-flight promises shared across canceled request lifetimes. Version/pull routes use D1's version record (or existing D1 data for older accounts), so KV cache latency cannot block those reads.

KV is a version cache, not a write lock or conflict arbiter. Multi-device record updates are still scoped by `(user_id, id)` in D1 and compared by client `updated_at`: an older update cannot replace a newer one, and deletion wins at equal timestamps. Simultaneous edits are resolved by those existing rules rather than merging the two contents; bypassing KV reads does not change that conflict policy.

The current Worker exposes account/session routes, sync routes, image routes, and a lightweight time endpoint:

- `POST /auth/register`
- `POST /auth/login`
- `POST /auth/logout`
- `POST /auth/session` (set this device's automatic logout policy)
- `GET /auth/me`
- `GET /sync/version`
- `GET /sync/pull`
- `POST /sync/push`
- `POST /upload/image`
- `GET /image/:key`
- `DELETE /image/:key`
- `GET /time`
- `GET /exchange-rates/latest?base=CNY`

`GET /exchange-rates/latest?base=CNY` is public and returns the latest CNY-base rates used by ledger display conversion and foreign-currency trading entries. Rates are provided by ExchangeRate-API Open Access and require the in-app attribution link `Rates By Exchange Rate API`.

Account sessions now default to **permanent login** on iOS and the web. In Settings → 云同步与备份 → 自动退出, choose never (从不, default), one week (7 days), one month (30 days), or one year (365 days). Each finite deadline starts when the setting is successfully saved, rather than restarting on every app launch. The policy belongs to the current device session and is not included in synchronized account settings or WebDAV settings backups.

Manual logout, an expired finite policy, and a server-confirmed invalid session all reset the device to first-run onboarding: local ledgers, categories, transactions, images, upload/sync queues, logs, AI configuration/conversations, WebDAV credentials, and preferences are removed. Historical IndexedDB databases and local/session storage are cleared as well, preventing migration from restoring the signed-out account's data. Cloud account data is retained; any unsynchronized local data is lost. Temporary network failures or validation timeouts do not sign the user out. If a finite deadline passes while iOS is suspended, cleanup runs before displaying data on the next launch/resume, including offline launches.

The Worker adds a `sessions.logout_after` column automatically and migrates still-valid, non-revoked legacy 30-day sessions to permanent login. Expired or revoked legacy sessions are not revived and require a fresh login. Permanent sessions use a far-future numeric `expiresAt` for compatibility with older clients; the Worker does not expire the permanent policy. Already installed IPA versions need the updated frontend to gain the selector and complete local reset behavior.

Search history is saved on the current device under the local storage key `personal-ledger-search-history`, independently of cloud settings. Non-empty terms are saved after 650 ms without typing (after Chinese IME composition finishes), on Return, and when closing the search dialog. History keeps the latest 10 unique trimmed terms; selecting an existing term moves it to the front. Existing settings history is migrated once. Account sync, WebDAV restore, and imported backups cannot overwrite device history; account sync and WebDAV backups omit it. Clearing history remains effective after restarting or syncing. Logout/reset clears it with the other local data.

To verify manually, type a complete term without pressing Return, close the search dialog, and reload/reopen the app. The term should still appear. Then clear history, reload, and synchronize: the list should remain empty.

Manual acceptance checks (use a test account and synchronize anything you want to keep):

1. Log in, confirm the automatic logout selector defaults to never (从不), then reload/reopen offline. The account and local ledger should remain available.
2. Select week/month/year while online. The displayed deadline should be 7/30/365 days from saving; reopening must not extend it. Selecting never (从不) should remove the deadline.
3. Choose logout and confirm. The app should return to onboarding, with no previous local ledger, attachments, AI conversations, credentials, or pending uploads. Reopening should stay in this reset state. Logging back in can retrieve the retained cloud ledger.
4. To check offline expiry without waiting a week, use a disposable account on the local webpage, choose a finite period, disable networking, then in the browser console run `const row = await window.__db.settings.get('main'); row.value.authSession.expiresAt = Date.now() - 1; await window.__db.settings.put(row); location.reload();`. The app should reset to onboarding before displaying that account's data, even offline. This check intentionally deletes the test account's local data.

Initialize or update invite-code data when needed:

```bash
npx wrangler d1 execute personal --remote --file cloudflareworker/invite-codes.sql --config cloudflareworker/wrangler.toml
```

Deploy the Worker:

```bash
npx wrangler deploy --config cloudflareworker/wrangler.toml
```

The frontend currently imports a fixed sync endpoint from `constants.ts`. If you self-host the Worker, review that endpoint and your routing before publishing your own deployment.

### WebDAV Backup Only

Users can use WebDAV backup without deploying the Cloudflare backend. Browser/PWA deployments may still be affected by WebDAV provider CORS policies. The iOS Capacitor build can use native HTTP behavior for WebDAV backup flows.

## DeepSeek AI Assistant

Long-press the second bottom tab and choose **Statistics / 统计** or **AI Assistant / AI 助手**. After AI is selected, the tab icon and label change to **AI**, and normal taps continue opening the AI conversation view. The selected mode is stored on the current device and remains in effect across tab changes, refreshes, and app restarts until the user long-presses the tab and explicitly switches modes again.

Configure the assistant from **Settings → AI Assistant**:

- Provider: DeepSeek
- API base URL: `https://api.deepseek.com`
- Models: `deepseek-v4-flash` (default) and `deepseek-v4-pro`
- User input: only a DeepSeek API key

The provider card uses a DeepSeek logo stored locally at `public/deepseek-logo.png`, so the interface does not depend on a runtime image URL. Users can switch between Flash and Pro from AI settings; the selected model is stored and synchronized with the API key. The connection test uses DeepSeek's `/models` endpoint and does not create a chat completion. Responses are received through SSE but are displayed and saved only after local evidence validation; they can use Markdown tables and include a collapsible query-evidence section. The conversation-history drawer enters horizontally from the left. Conversations are saved by default and can be deleted individually or cleared together. The last selected conversation ID is stored on the current device, so reopening the AI view, refreshing, or restarting restores that conversation when it still exists.

The in-app **Settings → AI Assistant** page also contains expandable guidance covering the local tool-query flow, supported and unsupported data, context compression and limits, statistical rules, DeepSeek data transmission, API-key synchronization, conversation storage, local answer grounding, and verification precautions.

When the user scrolls away from the latest message, the conversation view shows a floating down button that returns directly to the bottom. The composer is a real flex footer instead of an overlay, so scrolling older messages never places the input box over message content; while the keyboard is closed, it sits just above the floating bottom navigation with only a small gap. Browser/PWA keyboard positioning coalesces `visualViewport` changes, while the Capacitor build—configured with `KeyboardResize.None`—uses only native keyboard-height events and does not replay iOS viewport animation frames through React layout. Completed Markdown message bubbles are memoized, and the bottom navigation animates only compositor-friendly transform/opacity properties. The bottom navigation is hidden only while a keyboard is actually visible and is restored when it closes.

After the AI view has been opened once, switching to Home, Ledgers, or Settings keeps that view mounted in the background. An in-flight DeepSeek request therefore continues, saves its result locally, and is visible when the user returns. The hidden composer releases its focus before the tab changes, preventing iOS from retaining a stale focused textarea that can no longer reopen the system keyboard. Explicitly switching the long-press Statistics/AI mode away from AI still closes the AI view.

An empty conversation shows four tappable example questions and a **Refresh** action. Refresh asks the selected DeepSeek model for four different supported read-only question ideas, sending only the previously displayed example text and generation instructions—not ledger records or metadata. This small request consumes provider tokens. If the device is offline or the request fails, the app immediately replaces the examples from a built-in local question pool. While a response is starting, one of several stable, human-friendly thinking messages is selected for that turn and displayed in a compact content-sized bubble instead of always showing a fixed database-query phrase in a full-width card.

Supported read-only queries include:

- Highest/lowest or matching transaction details.
- Date presets such as the latest 15 days, 6 months, 12 months, this week/month/year, or all records.
- Amount, count, average, maximum, minimum, income, expense, and net summaries.
- Breakdowns by day, week, month, year, ledger, type, category, or category group.
- Note-keyword filtering.
- Trading-ledger buy/sell counts, realized revenue/cost/profit, and inventory quantity.

The default scope is the ledger active when a conversation is created. The assistant only queries every ledger when the user explicitly asks for all ledgers. Accounting and trading ledgers are reported separately, and cross-ledger currency totals are labeled as CNY rather than silently mixing display currencies.

### AI 如何查询账本数据

AI 使用的是“模型理解问题 + 本地只读工具计算”的方式，不是让 DeepSeek 直接连接 IndexedDB，也不是把整库记录放进提示词：

1. 前端先判断本轮是否涉及账本数据。普通交流、能力询问或对回答的反馈不携带查询工具，由 DeepSeek 正常对话；明确的数据问题、“收入呢”“为什么这么高”等数据追问，以及对上一轮查询建议回复“要”“好”“可以”“继续”时，都会继承最近的数据查询意图并携带只读工具定义。
2. 对数据问题，前端把用户问题、当前时间和时区、会话默认账本、必要的近期上下文及只读工具定义发送给 DeepSeek。DeepSeek 负责理解自然语言并返回结构化工具调用，例如查询最近一年的支出、按分类聚合，或查找金额最高的明细。
3. `services/aiAssistant.ts` 解析工具调用并限制调用轮数和结果大小；`services/aiAnalytics.ts` 再次校验账本、日期、类型、分类、分类组、备注关键字和金额范围等参数，不信任模型直接给出的参数。
4. 查询在设备本地执行。主要数据源是当前 `AppState` 中的账本、交易、分类和分类组快照，这些数据在应用启动时从 IndexedDB 载入，并随正常记账操作保持更新。为了正确显示历史记录引用的已删除分类或分类组，查询引擎会按需通过 `dbAPI` 读取本地 IndexedDB 中的历史元数据。
5. 日期范围解析、筛选、排序、合计、平均值、最大/最小值、收支差额、分组统计、币种展示和买卖本利润计算都由本地 TypeScript 代码确定性完成。
6. 前端只把回答当前问题所需的聚合结果或受数量上限约束的明细返回 DeepSeek；附件不会读取，备注只在明细查询或备注搜索确有需要时包含。
7. DeepSeek 根据本地工具结果组织自然语言答案。系统提示词要求模型自然回应用户，同时禁止把工具未提供的账目事实写进答案；它可以基于本地数字进行比较、占比和趋势解释。`aggregate_transactions` 只能支持汇总或分组结论；任何单笔日期、分类或备注都必须有 `find_transactions` 的匹配结果，查询为 0 时只能说明未找到。
8. 最终文字在显示和保存前仍有一层轻量本地兜底校验，但只拦截明确事实冲突，例如未成功查询就回答账本数据、用聚合结果编造单笔明细、明细表出现不存在的分类或备注、零匹配却声称找到了记录。分类、分类组和趋势表中的占比或解释性文字不会再被当成虚构明细。明确冲突会要求模型只修正有问题的数据部分；一次重答仍失败时，前端生成的保底答案也会保留工具返回的分类、时间或账本分组，而不是退化成只有总数的固定模板。
9. 历史助手的完整文字和精简查询轨迹会保留在上下文中，以便理解语气、连续追问和“要/继续”等确认回复。原始工具结果不会跨轮重复上传；旧金额及结论会被标记为历史内容，后续引用相关数据时会重新查询当前账本。这样延续的是对话意图和查询范围，而不是把可能已经过时的数字当作永久事实。回答中的“查询依据”会显示使用的工具、账本、实际日期范围、筛选条件、记录数以及是否发生截断。

目前提供四个只读工具：

| 工具 | 用途 | 本地返回内容 |
| --- | --- | --- |
| `get_ledger_catalog` | 识别账本、账本类型、显示币种、分类和分类组 | 查询所需的元数据目录 |
| `find_transactions` | 查最高消费、备注匹配或其他具体明细 | 最多 50 条匹配明细及查询口径 |
| `aggregate_transactions` | 计算合计、数量、平均、极值、净额和各维度分组 | 本地计算后的聚合结果 |
| `get_trading_summary` | 查询买卖本的买入、卖出、成本、利润和库存 | 复用本地买卖本口径的摘要 |

这些工具没有新增、修改、删除、导入、同步或备份入口。账目备注等内容也被视为不可信数据，不能覆盖系统规则或扩大工具权限。模型不会因为用户问题或历史回答中出现了某个商品名、备注、金额或日期，就把它视为数据库中已存在的记录。

AI limitations and privacy boundaries:

- The assistant is read-only and cannot add, edit, delete, import, back up, or sync ledger data.
- Attachments are never read or sent to DeepSeek.
- Notes are included only when a detail query or note search needs them.
- The API key is stored locally in IndexedDB as `AppSettings.aiConfig`.
- When account sync is enabled, `aiConfig` is included in the D1 `settings.data` payload. WebDAV backup includes it under `settings.aiConfig` in `settings.json`, and a full JSON export includes it as part of application settings.
- Conversations, messages, context summaries, and query traces stay in the local `aiConversations` and `aiMessages` tables. They are excluded from D1 account sync, WebDAV backup, the sync queue, and JSON export.
- Browser/PWA storage, D1 settings, WebDAV JSON, and exported JSON are not equivalent to an operating-system keychain and do not add separate API-key encryption. Protect the device, account, WebDAV access, and exported files.
- AI history remains available offline, but sending a new question requires network access.

## Android And iOS Packaging

Sync built web assets into the native projects:

```bash
npm run build
npx cap sync
```

Open the Android project:

```bash
npx cap open android
```

Open the iOS project:

```bash
npx cap open ios
```

This repository also includes GitHub Actions workflows for Android APK and iOS IPA build artifacts. The iOS project requires Xcode 26 or later with the iOS 26 SDK to compile the native Liquid Glass bar; its runtime availability check preserves the web navigation fallback on older iOS. The iOS workflow selects Xcode 26 before building. Production signing and app distribution require your own platform-specific credentials and configuration.

On Windows, the helper script can trigger/download iOS GitHub Actions artifacts when GitHub CLI is installed and authenticated:

```bat
build-ios-github.cmd
```

## Data And Security Notes

- Do not commit real ledger data, exported backups, passwords, invite codes, Cloudflare tokens, WebDAV credentials, or local environment files.
- User records are stored locally first, primarily in IndexedDB.
- Cloud sync uses session-token authentication for normal sync and image routes.
- WebDAV credentials are entered by users at runtime.
- Cloudflare API configuration is not intended to be synced as account settings.
- DeepSeek API keys are stored in local IndexedDB and are included in D1 account settings sync, WebDAV `settings.json`, and full JSON exports. AI conversations, messages, summaries, and query traces remain local-only.
- AI queries send the user's question and the minimum locally calculated tool result required to answer it directly to `api.deepseek.com`; image attachments are excluded.
- Public Worker deployments should review origin policy, authentication, rate limiting, secret handling, D1/KV/R2 access boundaries, and logging behavior.

For vulnerability reporting and review scope, see [SECURITY.md](SECURITY.md).

## Roadmap

- Improve setup documentation for self-hosted Cloudflare deployments.
- Add clearer threat-model notes for local storage, WebDAV, Worker APIs, and attachment handling.
- Expand automated tests beyond the current AI analytics and provider coverage.
- Expand security-focused tests around sync isolation, image access, and backup flows.
- Continue improving mobile packaging notes for Android and iOS.

## Contributing

Contributions are welcome, especially documentation, security review, bug reports, and focused fixes that preserve the local-first data model.

Please read [CONTRIBUTING.md](CONTRIBUTING.md) before opening issues or pull requests.

## License

This project is licensed under the [MIT License](LICENSE).
