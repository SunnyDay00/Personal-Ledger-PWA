# LedgerUI · 首页与液态玻璃底栏

依据 iOS 7.7.1（23）对应的 `983da94` 开发，支持 iOS 26 及以上的 iPhone 和 iPad。目录与 `../LedgerCore` 平级。该包当前未接管旧工程，未编译、签名、运行或制作截图。

## 已写入源码的范围

| 原版依据 | 对应原生文件 | 核对重点 |
| --- | --- | --- |
| `ios/App/App/NativeBottomBarPlugin.swift`、`components/Layout.tsx` | `LedgerShell`、`NativeBottomBar` | 保留原 UIKit 视图类和菜单。五等分，高 64，宽至多 440 且不超过安全区宽减 32，距宿主下边 24。轻点加号打开两项菜单，长按第二槽切换统计和 AI。 |
| `HomeView.tsx`、`CloudSyncButton.tsx` | `HomeHeader`、`HomeView` | 顶栏高为顶部安全区加 56，账本名宽度至多 120。选择、预算、搜索、云状态顺序不变。日期在周期上方，三张卡间距 12，圆角 16。普通本开启预算才显示进度，买卖本显示卖出、买入、利润。 |
| `HomeView.tsx`、`utils.ts`、`services/ledgerUtils.ts` | `HomeData`、`HomeProjection`、`HomeDay` | 从本机读取账本、分类、流水及已缓存汇率。筛选只影响列表和每日小计。日期正序为最新在上，金额排序跨日。卖出利润按交易时间核算，买入行的已卖数量按全部明确分配累计。 |
| `HomeView.tsx`、`ui/Toast.tsx`、`services/feedback.ts` | `HomeBatchView`、`LedgerHomeModel`、`HomeFeedback` | 行内删除，批量确认，分类前 15 项五列，昨天／今天／明天和备注，4 秒撤销，回到流水后高亮 2.2 秒。切账本时清空多选，避免修改其他账本的记录。 |
| `components/ui/Icon.tsx`、`constants.ts`、`index.css` | `OriginalStyle`、`Resources/Lucide.json` | 依据项目锁定版本的 Lucide 几何数据绘制 246 个名称和别名，覆盖 13 组 176 个分类图标。资源随附上游许可。 |
| `components/BudgetModal.tsx` | `BudgetView`、`LedgerBudget` | 首页显示周期和正在修改的目标周期相互独立。原版默认编辑月目标，有效输入即时保存，清空后失焦为 0。取消、完成均关闭且保留改动。按缓存汇率显示和换回人民币。 |
| `components/SearchModal.tsx`、`services/searchHistory.ts` | `SearchView`、`SearchControls`、`SearchQuery` | 关键词、日期、类型、金额、图片、账本范围、分类及分类组。输入法组词期间暂停记忆，提交、清除输入、关闭或停止输入 650 毫秒时记忆，去重后最多 10 条。 |
| `components/ImagePreview.tsx`、`services/imageService.ts` | `AttachmentViewer`、`AttachmentReader` | 加载、失败、等比显示、前后循环和关闭。按原顺序跳过失败项，页码分母按原始键数。保留搜索页上下文。 |

## 接入边界

- 应用在完成本机迁移核对并激活数据库后创建并持有 `LedgerHomeModel(database:)`，传给 `LedgerShell(model:page:overlay:)`。首页直接处理预算、搜索和图片。首启、统计、AI、账本、设置页面，以及新增、编辑和同步日志弹层，仍需由宿主提供。搜索点行会传原记录给编辑入口，关闭时回到原搜索。编辑页尚未实现。
- 有效预算输入按顺序写入本机设置和原有待同步队列。账本选择、统计模式、搜索历史仅写设备偏好。搜索的日期边界沿用原版日期字符串的 UTC 零点，行内日期按本地时区显示。金额筛选严格比较本位币原值，结果按各自账本币种显示。原版金额条件和账本范围会激活筛选，但不计入数字徽标。
- 浏览附件先读待传原图和缓存。仅在缺少本机图片且原账号会话有效时按已有接口读取，返回数据不覆盖并发保存的本机原图。原服务端接口、存储方式、对象键及账号同步协议未变。此阶段未连接真实服务。
- 原生玻璃保留在原位置。原页其他模糊背景使用 SwiftUI 系统材质。批量操作层位于底栏上方。字体、模糊、弹层层级、日期选择器、键盘、窄屏和 iPad 旋转仍需实际对照。

## 首页验收入口

`Tests/LedgerUITests/HomeReview.swift` 内的 `HomeReview.testHomeAndOverlaysOnDevice` 供后续获准构建时使用。它要求有前台窗口的 iOS 26 测试宿主，缺少窗口时跳过。测试将 `HomeReview.json` 和仓库原有小图标载入临时加密库，走正式迁移、账本模型、SwiftUI 首页和 UIKit 底栏。样本只随测试目标提供，不使用真实账号。

| 顺序 | 场景 | 核对内容 |
| --- | --- | --- |
| 01、02 | 普通本浅色、深色 | 2026 年 10 月，收入 100，支出 30，结余 70，预算剩余 5，进度橙色。 |
| 03 | 预算设置 | 标题、取消与完成、首页周期、目标周期、支出预算和收入目标、阈值。 |
| 04 | 搜索 | 空输入时展示咖啡和通勤两条本机历史。 |
| 05 | 从搜索打开图片 | 图片、页码与关闭按钮，关闭后搜索仍在。 |
| 06 | 买卖本 | 卖出 127.40，买入 202，利润 26.40，无预算卡，底栏实例不变。 |

测试运行后将窗口图片作为 XCTest 附件保存。与原版比对时使用同一设备、字号、账本和日期。窗口截图无法代替真机的动态玻璃和手势核对。当前没有执行此测试，没有截图或视觉验收结论。

## 离线核对

以下命令在原仓库根目录执行，读取保留的原版源文件。第二项还需要原项目已有的 Node 依赖与 Python fontTools。iOS 运行时无需这些工具。

```sh
python3 ios/LedgerUI/Verification/check_parity.py
python3 ios/LedgerUI/Verification/icons.py
python3 ios/LedgerUI/Verification/check_home_overlays.py
```

通过 6 项首页与底栏对照、7 项弹层与样本核对、11 项 LedgerCore 数据与存储检查，另已比对矢量资源。Swift Testing 和 XCTest 用例均未运行。以上结果不能证明 Swift 类型检查、原机视觉或升级已通过。
