enum BodyFace: String, CaseIterable, Identifiable {
    case kai, ming, genryu, wenkai, zhuque, serif
    var id: String { rawValue }
    var title: String {
        switch self {
        case .kai: return "全字齊楷"
        case .ming: return "一點明體"
        case .genryu: return "源流明體 TC · 丹版"
        case .wenkai: return "霞鶩文楷 TC"
        case .zhuque: return "朱雀仿宋"
        case .serif: return "思源宋體 TC"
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
        }
    }
}
