import Foundation

public enum LedgerKind: String, Sendable, CaseIterable {
    case accounting, trading
}

/// Keep the 7.7.1 template order and original icon identifiers, including fallback names.
enum LedgerTemplates {
    typealias Category = (name: String, icon: String, type: String)
    static let accounting: [Category] = [
        ("餐饮", "Coffee", "expense"),
        ("早餐", "Coffee", "expense"),
        ("午餐", "Pizza", "expense"),
        ("晚餐", "Utensils", "expense"),
        ("饮料", "Cup", "expense"),
        ("零食", "IceCream", "expense"),
        ("买菜", "Carrot", "expense"),
        ("外卖", "Truck", "expense"),
        ("购物", "ShoppingBag", "expense"),
        ("日用", "ShoppingBag", "expense"),
        ("数码", "Smartphone", "expense"),
        ("衣服", "Shirt", "expense"),
        ("家居", "Home", "expense"),
        ("美妆", "Smile", "expense"),
        ("电器", "Tv", "expense"),
        ("交通", "Train", "expense"),
        ("打车", "Car", "expense"),
        ("公交", "Bus", "expense"),
        ("地铁", "Train", "expense"),
        ("加油", "Droplet", "expense"),
        ("停车", "MapPin", "expense"),
        ("维修", "Tool", "expense"),
        ("娱乐", "Film", "expense"),
        ("电影", "Film", "expense"),
        ("游戏", "Gamepad", "expense"),
        ("会员", "CreditCard", "expense"),
        ("旅游", "Map", "expense"),
        ("聚会", "Users", "expense"),
        ("宠物", "Github", "expense"),
        ("居住", "Home", "expense"),
        ("房租", "Key", "expense"),
        ("水电", "Zap", "expense"),
        ("宽带", "Wifi", "expense"),
        ("物业", "Shield", "expense"),
        ("话费", "Phone", "expense"),
        ("医疗", "Activity", "expense"),
        ("药品", "Thermometer", "expense"),
        ("体检", "Heart", "expense"),
        ("教育", "Book", "expense"),
        ("书籍", "BookOpen", "expense"),
        ("培训", "PenTool", "expense"),
        ("人情", "Gift", "expense"),
        ("红包", "Gift", "expense"),
        ("礼物", "Gift", "expense"),
        ("请客", "Users", "expense"),
        ("投资", "TrendingUp", "expense"),
        ("理财亏损", "TrendingDown", "expense"),
        ("其他", "MoreHorizontal", "expense"),
        ("丢失", "Frown", "expense"),
        ("工资", "Briefcase", "income"),
        ("兼职", "Clock", "income"),
        ("理财收益", "TrendingUp", "income"),
        ("礼金", "Gift", "income"),
        ("奖金", "Award", "income"),
        ("报销", "FileText", "income"),
        ("其他收入", "PlusCircle", "income"),
    ]
    static let trading: [Category] = [
        ("商品", "Package", "trade"),
        ("原料", "Boxes", "trade"),
        ("其他", "MoreHorizontal", "trade"),
    ]

    static func categories(ledgerID: String, kind: LedgerKind, at time: Int64) -> [LocalEdit] {
        let template = kind == .trading ? trading : accounting
        return template.enumerated().map { index, item in
            let id = UUID().uuidString.lowercased() + "_\(time)_\(index)"
            var values: Fields = [
                "ledgerId": .string(ledgerID), "name": .string(item.name), "icon": .string(item.icon),
                "type": .string(item.type), "order": .number(Decimal(index)), "isCustom": .bool(false),
                "isDeleted": .bool(false), "buyFeeRate": .number(0), "sellFeeRate": .number(0),
            ]
            if kind == .trading {
                values["tradeItemType"] = .string("normal")
                values["buyCurrency"] = .string("CNY")
                values["sellCurrency"] = .string("CNY")
            } else {
                values["createdAt"] = .number(Decimal(time))
            }
            return LocalEdit(.categories, id: id, changes: values)
        }
    }
}
