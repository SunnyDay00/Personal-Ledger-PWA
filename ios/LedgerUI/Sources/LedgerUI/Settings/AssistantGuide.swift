import SwiftUI

struct AssistantGuide: View {
    let accent: Color
    @State private var expanded: Set<Chapter> = [.query]

    enum Chapter: String, CaseIterable {
        case query = "AI 如何查询账本"
        case tools = "4 个本地只读工具"
        case scope = "支持范围与只读边界"
        case context = "上下文、压缩与调用限制"
        case metrics = "统计口径"
        case privacy = "数据发送、保存与同步"
        case precautions = "使用注意事项"

        var icon: String {
            switch self {
            case .query: "Cpu"
            case .tools: "List"
            case .scope: "Database"
            case .context: "Clock"
            case .metrics: "BarChart3"
            case .privacy: "ShieldCheck"
            case .precautions: "AlertCircle"
            }
        }

        var lines: [String] {
            switch self {
            case .query:
                [
                    "DeepSeek 接收问题和固定的只读工具定义，把自然语言转换成结构化查询条件。",
                    "模型不能直接连接本机数据库，也不能执行 SQL 或任意代码。",
                    "本机校验工具参数，再由 Swift 查询引擎读取账本数据，完成筛选、排序和聚合。",
                    "应用只把回答所需的聚合结果或有限明细返回 DeepSeek，由模型组织文字。展示前还会在本机核对查询依据。",
                    "模型根据工具结果比较金额、计算占比和解释趋势。分类和趋势结果保留分组。本机会拦截未查询就报告数据、用合计代替明细、没有记录却声称有记录等明确冲突。",
                ]
            case .tools: []
            case .scope:
                [
                    "普通交流、能力询问或回答反馈可直接交给 DeepSeek。询问账目、追问“收入呢”“为什么这么高”，或对上一轮查询建议回复“要”“好”“可以”“继续”时，会沿用上下文并启用本地工具。",
                    "支持交易明细、金额、收入和支出、日期、账本、分类、分类组、备注关键字、趋势聚合，以及买卖本的成本、利润和库存摘要。",
                    "AI 没有新增、修改、删除、导入、同步或备份账目的工具，也不会读取图片附件。目前未提供预算分析、附件识别等专用工具。",
                    "超出工具范围时，AI 应说明暂不支持或请你补充条件。",
                ]
            case .context:
                [
                    "每次请求最多携带最近 24 条完整消息，通常约 12 轮问答，正文总量约 40,000 字符。",
                    "上一轮问答和精简查询轨迹用于理解“要”“继续”“那半年呢”等追问。原始工具结果不会跨轮重复上传，涉及旧金额时会重新查询。",
                    "发送问题后切换到首页、账本或设置，当前任务仍会继续生成并保存。返回 AI 页面即可查看结果。",
                    "超过窗口的旧消息会压缩为最多 2,000 字符的摘要。旧金额只作为历史结论，相关问题仍需重新查询。",
                    "单个问题最多进行 5 轮工具往返、累计 8 次工具调用。单个工具结果最多 50,000 字符。",
                    "生成摘要会使用所选 DeepSeek 模型并消耗 API token。摘要失败时使用最近的消息，不影响当前回答。",
                ]
            case .metrics:
                [
                    "新对话默认查询创建时的当前账本，明确说“全部账本”或指定其他账本才会改变范围。",
                    "“最近15天”包含今天。近半年和近一年按设备本地时区及自然月计算。",
                    "按交易的 CNY 基准金额计算，再按账本显示币种呈现。跨账本总计只有明确标注时才折合人民币。",
                    "普通记账本与买卖本分开统计，买卖记录不计入普通收支差额。",
                ]
            case .privacy:
                [
                    "问题、必要的分类元数据、聚合结果或匹配明细会直接发送给 DeepSeek。完整数据库和图片附件不会上传。",
                    "备注只在明细查询或备注搜索确有需要时发送。账本中的文字不能覆盖系统安全规则。",
                    "API Key 保存在本机加密数据库中，随账号 D1 设置、WebDAV settings.json 同步。旧版整库 JSON 导出也包含密钥。",
                    "对话、消息、摘要和查询轨迹只保存在本机，不进入账号同步、WebDAV 或 JSON 导出。",
                ]
            case .precautions:
                [
                    "本地工具负责计算金额和统计。模型应根据本轮查询结果陈述事实，本地校验只能拦截明确冲突。",
                    "模型仍可能误解问题或选错范围，请展开“查询依据”核对账本、日期、条件和记录数。",
                    "合计结果无法证明单笔交易的日期、分类或备注。展示明细前还需执行 find_transactions，明细为 0 时只能回答“未找到”。",
                    "分类重名、范围不清或问题过于宽泛时，请补充账本、时间和类型，避免模型猜测。",
                    "切换 Flash/Pro 只影响问题理解和答案组织，不改变本地统计算法与只读权限。",
                    "请保护好设备、账号、云盘权限及备份文件。备份中的 API Key 不受本机钥匙串保护。",
                ]
            }
        }
    }

    static let tools = [
        ("get_ledger_catalog", "读取账本、账本类型、显示币种、分类和分类组目录，帮助模型确定查询范围和消除名称歧义。"),
        ("find_transactions", "按账本、日期、收支类型、分类、分类组、备注关键字和金额范围查找明细，可按金额或日期排序。最多返回 50 条。"),
        ("aggregate_transactions", "在本机计算合计、数量、平均、最大、最小和收支差额，可按时间、账本、类型、分类或分类组聚合。"),
        ("get_trading_summary", "按买卖本原有口径计算买入、卖出、成本、已实现利润及库存摘要。"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    LedgerIcon("BookOpen", 16).foregroundStyle(accent)
                    Text("AI 实现原理与使用说明").font(.system(size: 14, weight: .semibold))
                }.frame(minHeight: 20)
                Text("了解 AI 如何查询、发送哪些数据，以及回答结果应如何核对。")
                    .font(.system(size: 12)).lineSpacing(5).foregroundStyle(Color.secondaryInk)
            }.padding(.horizontal, 4)
            VStack(spacing: 0) {
                ForEach(Chapter.allCases, id: \.self) { chapter in
                    if chapter != .query { Color.border.frame(height: 1) }
                    section(chapter)
                }
            }.originalCard().clipShape(RoundedRectangle(cornerRadius: 16))
        }
    }

    @ViewBuilder private func section(_ chapter: Chapter) -> some View {
        let open = expanded.contains(chapter)
        Button {
            if open { expanded.remove(chapter) } else { expanded.insert(chapter) }
        } label: {
            HStack(spacing: 8) {
                LedgerIcon(chapter.icon, 16).foregroundStyle(accent)
                Text(chapter.rawValue).font(.system(size: 14, weight: .semibold))
                Spacer(minLength: 0)
                LedgerIcon("ChevronDown", 16).foregroundStyle(Color.secondaryInk)
                    .rotationEffect(.degrees(open ? 180 : 0)).animation(.easeInOut(duration: 0.15), value: open)
            }.padding(.horizontal, 16).frame(minHeight: 48).contentShape(Rectangle())
        }.accessibilityValue(open ? "已展开" : "已收起")
        if open {
            Color.border.frame(height: 1)
            VStack(alignment: .leading, spacing: chapter == .tools ? 10 : chapter == .scope ? 8 : 6) {
                if chapter == .tools {
                    ForEach(Self.tools.indices, id: \.self) { index in
                        let tool = Self.tools[index]
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: tool.0).font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(accent)
                            Text(tool.1)
                        }.padding(13).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.card, in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.border))
                    }
                } else {
                    let lines = chapter.lines
                    ForEach(lines.indices, id: \.self) { index in
                        HStack(alignment: .firstTextBaseline, spacing: 0) {
                            if chapter != .scope {
                                Text(chapter == .query ? "\(index+1)." : "•").frame(width: 16, alignment: .leading)
                            }
                            Text(lines[index]).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .font(.system(size: 12)).foregroundStyle(Color.secondaryInk).lineSpacing(5)
            .padding(.horizontal, 16).padding(.vertical, 14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.pair(0xf9fafb, 0x09090b).opacity(0.7))
        }
    }
}
