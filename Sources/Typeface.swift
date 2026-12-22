enum BodyFace: String, CaseIterable, Identifiable {
    case kai, ming, genryu, wenkai, zhuque, serif, sung, iansui, huninn, hei
    var id: String { rawValue }
    var title: String {
        switch self {
        case .kai: return "全字齊楷"
        case .ming: return "一點明體"
        case .genryu: return "源流明體 TC · 丹版"
        case .wenkai: return "霞鶩文楷 TC"
        case .zhuque: return "朱雀仿宋"
        case .serif: return "思源宋體 TC"
        case .sung: return "昭源宋體"
        case .iansui: return "芫荽"
        case .huninn: return "粉圓"
        case .hei: return "昭源黑體"
        }
    }
    var resources: [String] {
        let base = ["InkLeaf", "InkLeafExt"]
        switch self {
        case .kai: return base
        case .ming: return ["InkColumnOne"] + base
        case .genryu: return ["InkRiverTC"] + base
        case .wenkai: return ["InkCloudTC"] + base
        case .zhuque: return ["InkVermilion"] + base
        case .serif: return ["InkSerifTC"] + base
        case .sung: return ["InkHarborSerif"] + base
        case .iansui: return ["InkHerb"] + base
        case .huninn: return ["InkPearl"] + base
        case .hei: return ["InkHarborSans"] + base
        }
    }
}
