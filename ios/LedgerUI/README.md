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

## 接入边界

- 应用在完成本机迁移核对并激活数据库后，创建并持有 `LedgerHomeModel(database:)`。把该实例传入 `LedgerShell(model:page:overlay:)`。本包没有迁移启动、自动激活或网络请求。
- 页面构造器需提供首启、统计、AI、账本和设置。弹层构造器需提供新增、编辑、预算、搜索、同步日志和图片预览。当前保留这些入口与参数，未实现对应目标页面。后续由宿主提供联网和同步状态，完成外部变更后调用 `refresh()`。当前没有启动同步服务。
- 本机偏好只更新原有两个键。账目操作使用 `LedgerCore` 的本机事务与原格式待同步队列。提交和撤销前复核原记录。记录若已变更则拒绝旧操作。服务端表、对象键、API、旧版工程和工作流未变。
- 原生玻璃保留在原位置。原页其他模糊背景使用 SwiftUI 系统材质。实际模糊、字体、窄屏、深浅色、屏幕旋转、手势与键盘遮挡仍需逐项对照原版。批量操作层放在底栏上方，局部弹层与底栏的层级尚待原机核对。

## 离线核对

以下命令在原仓库根目录执行，读取保留的原版源文件。第二项还需要原项目已有的 Node 依赖与 Python fontTools。iOS 运行时无需这些工具。

```sh
python3 ios/LedgerUI/Verification/check_parity.py
python3 ios/LedgerUI/Verification/icons.py
```

初次核对通过 6 项源码比较及矢量资源比对。另有 11 项 LedgerCore 数据与存储离线检查通过。Swift Testing 用例已编写，未运行。以上结果不能证明 Swift 类型检查、原机视觉或升级已通过。
