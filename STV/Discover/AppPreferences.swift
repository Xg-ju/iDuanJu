import SwiftUI
import UIKit

// MARK: - 强调色（Accent）

/// 全局强调色的唯一来源：所有「高亮」语义色（`accentPrimary` / `accentOnPrimary` / `accentSoftBackground`）
/// 都从这里取值，不再有任何页面写死黄绿。
///
/// `selectedID == "default"` 表示沿用主题自带的荧光绿 / 橄榄绿（与改造前完全一致），
/// 选中任一预设或自定义颜色后，全站高亮即时跟随。
final class AppAccentStore: ObservableObject {
    static let shared = AppAccentStore()
    static let selectedKey = "stv.accent.selected"
    static let customKey = "stv.accent.custom"
    /// 自定义色块列表（十六进制，按添加顺序）。预设色不落这里。
    static let colorsKey = "stv.accent.customColors"
    /// 自定义色块的自定义名称（hex → 名称）。没改过名的用自动生成的中文色名。
    static let namesKey = "stv.accent.customNames"

    struct Preset: Identifiable, Hashable {
        let id: String
        let title: String
        let light: UIColor?
        let dark: UIColor?
    }

    /// 预设色板（固定 9 个，顺序即展示顺序）：第一个是主题默认（nil 表示回落到 `STVTheme.accentBase`）。
    static let presets: [Preset] = [
        Preset(id: "default", title: "荧光绿", light: nil, dark: nil),
        // 鎏金：手绘金主题包的高亮，也可单独在「自定义高亮」里选。
        Preset(id: "gold", title: "鎏金",
               light: UIColor(red: 0.620, green: 0.420, blue: 0.000, alpha: 1),
               dark: UIColor(red: 0.961, green: 0.761, blue: 0.282, alpha: 1)),
        Preset(id: "red", title: "宝石红",
               light: UIColor(red: 0.812, green: 0.106, blue: 0.145, alpha: 1),
               dark: UIColor(red: 0.937, green: 0.239, blue: 0.271, alpha: 1)),
        Preset(id: "orange", title: "日落橙",
               light: UIColor(red: 0.902, green: 0.404, blue: 0.086, alpha: 1),
               dark: UIColor(red: 1.000, green: 0.624, blue: 0.259, alpha: 1)),
        Preset(id: "pink", title: "樱花粉",
               light: UIColor(red: 0.910, green: 0.400, blue: 0.545, alpha: 1),
               dark: UIColor(red: 1.000, green: 0.647, blue: 0.745, alpha: 1)),
        Preset(id: "purple", title: "丁香紫",
               light: UIColor(red: 0.612, green: 0.412, blue: 0.929, alpha: 1),
               dark: UIColor(red: 0.741, green: 0.588, blue: 1.000, alpha: 1)),
        Preset(id: "blue", title: "晴空蓝",
               light: UIColor(red: 0.145, green: 0.475, blue: 0.945, alpha: 1),
               dark: UIColor(red: 0.427, green: 0.686, blue: 1.000, alpha: 1)),
        Preset(id: "cyan", title: "晴空青",
               light: UIColor(red: 0.024, green: 0.545, blue: 0.643, alpha: 1),
               dark: UIColor(red: 0.353, green: 0.867, blue: 0.949, alpha: 1)),
        Preset(id: "mint", title: "薄荷绿",
               light: UIColor(red: 0.086, green: 0.639, blue: 0.518, alpha: 1),
               dark: UIColor(red: 0.212, green: 0.831, blue: 0.678, alpha: 1)),
    ]

    /// 自定义色块上限。
    static let maxCustomColors = 4
    /// 色点合计上限（预设 9 + 智能 1 + 自定义 4）。
    static let maxDots = 14
    /// 智能色点的 id：跟着自定义背景图取主色，没开背景时跟随系统蓝色。
    static let smartID = "smart"

    /// 供 `STVTheme` 这类非隔离上下文同步读取的生效值；nil = 跟随主题默认。
    nonisolated(unsafe) static var activePair: (light: UIColor, dark: UIColor)?
    /// 强调色之上的前景色（按亮度自动选黑 / 白），nil = 用主题默认。
    nonisolated(unsafe) static var activeOnColor: UIColor?
    /// 智能色点解析出的深 / 浅两档（选「智能」时生效）。
    nonisolated(unsafe) static var smartPair: (light: UIColor, dark: UIColor)?
    /// 单例初始化是否已完成。
    /// 初始化过程中会去读 `AppBackgroundStore.shared`，而背景店初始化末尾又会回调本店；
    /// 这里留一个标记，让回调在「本店还没初始化完」时直接跳过，避免静态单例重入把 App 崩掉。
    nonisolated(unsafe) static var isBootstrapped = false

    @Published private(set) var selectedID: String
    @Published private(set) var customHex: String?
    /// 自定义色块的十六进制值（可增删）；与预设统一样式，只是允许删除。
    @Published private(set) var customColors: [String]
    /// 用户给自定义色起的名字（hex → 名称）；没起名的走自动生成的中文色名。
    @Published private(set) var customNames: [String: String]

    private init() {
        let d = UserDefaults.standard
        let saved = d.string(forKey: Self.selectedKey) ?? "default"
        let hex = d.string(forKey: Self.customKey)
        self.selectedID = saved
        self.customHex = hex
        var colors = d.stringArray(forKey: Self.colorsKey) ?? []
        // 旧版本只有单张自定义色，升级后补进列表，避免自选色「看起来丢了」。
        if let hex, !colors.contains(hex) { colors.append(hex) }
        // 去重 + 规范化：旧数据里可能有重复或大小写不同的同一个色，
        // 色点行用 `ForEach(..., id: \.self)` 渲染，id 重复会直接让 App 崩在「我的」页。
        self.customColors = Self.sanitizedColors(colors)
        self.customNames = (d.dictionary(forKey: Self.namesKey) as? [String: String]) ?? [:]
        Self.refreshSmartPair()
        let pair = Self.resolve(id: saved, hex: hex)
        Self.activePair = pair
        Self.activeOnColor = Self.onColor(for: pair)
        Self.isBootstrapped = true
    }

    /// 是否仍在使用主题自带颜色。
    var isDefault: Bool { Self.resolve(id: selectedID, hex: customHex) == nil }

    /// 当前强调色的展示色（设置页色块用，跟随深浅色）。
    var displayColor: Color {
        if let pair = Self.activePair {
            return Color(UIColor { $0.userInterfaceStyle == .dark ? pair.dark : pair.light })
        }
        return STVTheme.accentBase
    }

    var title: String {
        if selectedID == Self.smartID { return "智能" }
        if selectedID == "custom" {
            // 自定义色显示它的名字（用户改过就用改过的名），不再统一写「自定义色」。
            return customHex.map { name(forHex: $0) } ?? "自定义色"
        }
        return Self.presets.first { $0.id == selectedID }?.title ?? "荧光绿"
    }

    /// 色点列表清洗：只留合法 hex，忽略大小写去重，最多 `maxCustomColors` 个。
    static func sanitizedColors(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for item in raw {
            guard let n = normalizedHex(item), !seen.contains(n) else { continue }
            seen.insert(n)
            out.append(n)
            if out.count >= maxCustomColors { break }
        }
        return out
    }

    /// 还能不能再加一个自定义色（达到 4 个就提示，不再新增）。
    var canAddCustom: Bool { customColors.count < Self.maxCustomColors }

    /// 智能色点当前的展示色。
    static var smartFill: Color {
        guard let pair = smartPair else { return Color(UIColor.systemBlue) }
        return Color(UIColor { $0.userInterfaceStyle == .dark ? pair.dark : pair.light })
    }

    var isSmartSelected: Bool { selectedID == Self.smartID }

    /// 预设色块的填充色。
    static func fill(for preset: Preset) -> Color {
        guard let l = preset.light, let d = preset.dark else { return STVTheme.accentBase }
        return Color(UIColor { $0.userInterfaceStyle == .dark ? d : l })
    }

    /// 自定义色块的填充色（深色下过暗会自动提亮）。
    static func fill(forHex hex: String) -> Color {
        guard let base = color(fromHex: hex) else { return STVTheme.accentBase }
        let light = base
        let dark = lighten(base)
        return Color(UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }

    func isSelected(hex: String) -> Bool {
        selectedID == "custom" && customHex?.uppercased() == hex.uppercased()
    }

    /// 自定义取色（供系统 ColorPicker 用）；每次选色都作为「新增色块」入库。
    var customColor: Binding<Color> {
        Binding(
            get: {
                guard let hex = self.customHex, let c = Self.color(fromHex: hex) else { return self.displayColor }
                return Color(c)
            },
            set: { self.setCustom($0) }
        )
    }

    // MARK: 变更

    func select(_ id: String) {
        guard id == Self.smartID || Self.presets.contains(where: { $0.id == id }) else { return }
        if selectedID == id, id != "custom" { return }
        selectedID = id
        UserDefaults.standard.set(id, forKey: Self.selectedKey)
        Self.applyFromStores()
    }

    /// 选中智能色点（跟随背景图主色）。
    func selectSmart() { select(Self.smartID) }

    /// 选中某个自定义色块。
    func selectCustom(_ hex: String) {
        guard Self.color(fromHex: hex) != nil else { return }
        if isSelected(hex: hex) { return }
        customHex = hex
        selectedID = "custom"
        let d = UserDefaults.standard
        d.set(hex, forKey: Self.customKey)
        d.set("custom", forKey: Self.selectedKey)
        if !customColors.contains(where: { $0.uppercased() == hex.uppercased() }) {
            customColors.append(hex)
            d.set(customColors, forKey: Self.colorsKey)
        }
        Self.applyFromStores()
    }

    /// 添加结果：新加 / 已有（直接选中）/ 达到上限 / 非法色值。
    enum AddResult: Equatable { case added, selectedExisting, limit, invalid }

    /// 彩虹圈取色与 hex 输入都走这里：必须落盘成色块，不能只停在临时 @State。
    @discardableResult
    func addCustom(hex raw: String) -> AddResult {
        guard let hex = Self.normalizedHex(raw), Self.color(fromHex: hex) != nil else { return .invalid }
        if customColors.contains(where: { $0.uppercased() == hex.uppercased() }) {
            selectCustom(hex)
            return .selectedExisting
        }
        guard canAddCustom else { return .limit }
        appendCustom(hex)
        return .added
    }

    /// 系统取色器（ColorPicker）回调：转成 hex 后走同一条添加路径。
    func setCustom(_ color: Color) {
        if case .invalid = addCustom(hex: Self.hex(UIColor(color)) ?? "") {
            // 取不到十六进制时不改状态，避免把非法值写进 UserDefaults。
        }
    }

    /// 长按编辑某个自定义色：在原位置替换成新色，并保持选中。
    @discardableResult
    func replaceCustom(_ old: String, withHex raw: String) -> AddResult {
        guard let hex = Self.normalizedHex(raw), Self.color(fromHex: hex) != nil else { return .invalid }
        guard let index = customColors.firstIndex(where: { $0.uppercased() == old.uppercased() }) else {
            return addCustom(hex: hex)
        }
        if customColors.contains(where: { $0.uppercased() == hex.uppercased() && $0.uppercased() != old.uppercased() }) {
            selectCustom(hex)
            return .selectedExisting
        }
        let wasSelected = isSelected(hex: old)
        customColors[index] = hex
        UserDefaults.standard.set(customColors, forKey: Self.colorsKey)
        // 改色不改名：用户起过的名字跟着色走。
        if let name = customNames[old.uppercased()], !name.isEmpty {
            var names = customNames
            names.removeValue(forKey: old.uppercased())
            names[hex.uppercased()] = name
            customNames = names
            UserDefaults.standard.set(names, forKey: Self.namesKey)
        }
        if wasSelected || customHex?.uppercased() == old.uppercased() {
            customHex = hex
            selectedID = "custom"
            let d = UserDefaults.standard
            d.set(hex, forKey: Self.customKey)
            d.set("custom", forKey: Self.selectedKey)
        }
        Self.applyFromStores()
        return .added
    }

    private func appendCustom(_ hex: String) {
        customColors.append(hex)
        UserDefaults.standard.set(customColors, forKey: Self.colorsKey)
        customHex = hex
        selectedID = "custom"
        let d = UserDefaults.standard
        d.set(hex, forKey: Self.customKey)
        d.set("custom", forKey: Self.selectedKey)
        Self.applyFromStores()
    }

    /// 删除一个自定义色块；预设色不可删，正在用的这个被删时切到剩余的
    /// 最后一个自定义色，没有剩余才回落默认强调色。
    func deleteCustom(_ hex: String) {
        guard customColors.contains(where: { $0.uppercased() == hex.uppercased() }) else { return }
        customColors.removeAll { $0.uppercased() == hex.uppercased() }
        UserDefaults.standard.set(customColors, forKey: Self.colorsKey)
        if customNames[hex.uppercased()] != nil {
            var names = customNames
            names.removeValue(forKey: hex.uppercased())
            customNames = names
            UserDefaults.standard.set(names, forKey: Self.namesKey)
        }
        if isSelected(hex: hex) {
            if let next = customColors.last {
                selectCustom(next)
                return
            }
            customHex = nil
            UserDefaults.standard.removeObject(forKey: Self.customKey)
            reset()
            return
        }
        Self.applyFromStores()
    }

    /// 恢复默认强调色（回到主题自带黄绿）。
    func reset() {
        selectedID = "default"
        UserDefaults.standard.set("default", forKey: Self.selectedKey)
        Self.applyFromStores()
    }

    func reloadFromDefaults() {
        let d = UserDefaults.standard
        let saved = d.string(forKey: Self.selectedKey) ?? "default"
        if selectedID != saved { selectedID = saved }
        let hex = d.string(forKey: Self.customKey)
        if customHex != hex { customHex = hex }
        var colors = d.stringArray(forKey: Self.colorsKey) ?? []
        // 导入备份可能只带来当前自定义色、没有整份色板：补齐，保证选中色一定在列表里。
        if let hex, !colors.contains(hex) {
            colors.append(hex)
            d.set(colors, forKey: Self.colorsKey)
        }
        let clean = Self.sanitizedColors(colors)
        if customColors != clean { customColors = clean }
        // 备份恢复后色名也要刷新，否则显示旧名/自动名。
        let names = (d.dictionary(forKey: Self.namesKey) as? [String: String]) ?? [:]
        if customNames != names { customNames = names }
        Self.applyFromStores()
    }

    // MARK: 自定义色名称

    /// 某个自定义色的显示名：用户改过就用用户的名字；
    /// 否则按色相/明度自动起中文名，和排在它前面的色重名时加序号（红 / 红 2 / 红 3）。
    func name(forHex hex: String) -> String {
        let key = hex.uppercased()
        if let custom = customNames[key], !custom.isEmpty { return custom }
        let base = Self.autoName(forHex: hex)
        guard let index = customColors.firstIndex(where: { $0.uppercased() == key }) else { return base }
        var sameCount = 0
        for other in customColors.prefix(index) {
            let otherName = customNames[other.uppercased()].flatMap { $0.isEmpty ? nil : $0 }
                ?? Self.autoName(forHex: other)
            // 只看「去掉序号后的基名」是否相同。
            if otherName == base || otherName.hasPrefix(base + " ") { sameCount += 1 }
        }
        return sameCount == 0 ? base : "\(base) \(sameCount + 1)"
    }

    /// 重命名自定义色（空名字 = 清掉自定义名，回到自动命名）。
    func renameCustom(_ hex: String, to raw: String) {
        let key = hex.uppercased()
        guard customColors.contains(where: { $0.uppercased() == key }) else { return }
        var names = customNames
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let limited = String(trimmed.prefix(8))
        if limited.isEmpty { names.removeValue(forKey: key) } else { names[key] = limited }
        customNames = names
        UserDefaults.standard.set(names, forKey: Self.namesKey)
    }

    /// 按色相 / 明度 / 饱和度生成近似中文色名。
    static func autoName(forHex hex: String) -> String {
        guard let c = color(fromHex: hex) else { return "自定义色" }
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        guard c.getHue(&h, saturation: &s, brightness: &v, alpha: &a) else { return "自定义色" }
        if s < 0.10 {
            if v > 0.94 { return "雪白" }
            if v > 0.72 { return "银灰" }
            if v > 0.34 { return "石墨灰" }
            return "曜石黑"
        }
        let degree = Double(h) * 360
        let base: String
        switch degree {
        case ..<12: base = "红"
        case ..<26: base = "朱红"
        case ..<40: base = "橙"
        case ..<56: base = "琥珀"
        case ..<70: base = "黄"
        case ..<95: base = "黄绿"
        case ..<150: base = "绿"
        case ..<180: base = "青绿"
        case ..<200: base = "青"
        case ..<225: base = "天蓝"
        case ..<255: base = "蓝"
        case ..<285: base = "靛紫"
        case ..<310: base = "紫"
        case ..<335: base = "品红"
        default: base = "玫红"
        }
        // 亮度/饱和度做修饰前缀，避免一堆同名。
        if v < 0.45 { return "深" + base }
        if v > 0.88 && s < 0.45 { return "浅" + base }
        if s > 0.85 && v > 0.75 { return "亮" + base }
        return base
    }

    /// 弹窗「取消」用的快照：选中的色与整份自定义色板（含名字）。
    struct Snapshot: Equatable {
        var selectedID: String
        var customHex: String?
        var customColors: [String]
        var customNames: [String: String]
    }

    func snapshot() -> Snapshot {
        Snapshot(selectedID: selectedID, customHex: customHex,
                 customColors: customColors, customNames: customNames)
    }

    /// 回滚到进入弹窗前的颜色（取消时不提交任何取色/新增/删除）。
    func restore(_ snap: Snapshot) {
        let d = UserDefaults.standard
        selectedID = snap.selectedID
        customHex = snap.customHex
        customColors = snap.customColors
        customNames = snap.customNames
        d.set(snap.selectedID, forKey: Self.selectedKey)
        if let hex = snap.customHex { d.set(hex, forKey: Self.customKey) } else { d.removeObject(forKey: Self.customKey) }
        d.set(snap.customColors, forKey: Self.colorsKey)
        d.set(snap.customNames, forKey: Self.namesKey)
        Self.applyFromStores()
    }

    // MARK: 解析

    private static func applyFromStores() {
        let store = shared
        if store.selectedID == smartID { refreshSmartPair() }
        let pair = resolve(id: store.selectedID, hex: store.customHex)
        activePair = pair
        activeOnColor = onColor(for: pair)
        // 状态栏要按新强调色重刷；用 MainActor 任务，避免从非隔离上下文直接调 MainActor 方法。
        Task { @MainActor in
            StatusBarGate.shared.refreshAppearance(animated: false, reason: "accentChanged")
        }
    }

    static func resolve(id: String, hex: String?) -> (light: UIColor, dark: UIColor)? {
        if id == smartID {
            return smartPair ?? (light: UIColor.systemBlue, dark: UIColor.systemTeal)
        }
        if id == "custom", let hex, let base = color(fromHex: hex) {
            return (light: base, dark: lighten(base))
        }
        guard let preset = presets.first(where: { $0.id == id }),
              let light = preset.light, let dark = preset.dark else { return nil }
        return (light: light, dark: dark)
    }

    /// 强调色上的前景色：亮度高的底配黑字，亮度低的底配白字。
    static func onColor(for pair: (light: UIColor, dark: UIColor)?) -> UIColor? {
        guard let pair else { return nil }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        pair.dark.getRed(&r, green: &g, blue: &b, alpha: &a)
        let luma = 0.299 * r + 0.587 * g + 0.114 * b
        return luma > 0.62 ? UIColor(white: 0.05, alpha: 1) : UIColor.white
    }

    /// 深色模式里过暗的自定义色做一次提亮，保证高亮元素仍然可见。
    private static func lighten(_ c: UIColor) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        let luma = 0.299 * r + 0.587 * g + 0.114 * b
        guard luma < 0.22 else { return c }
        func up(_ v: CGFloat) -> CGFloat { min(1, v + (1 - v) * 0.35) }
        return UIColor(red: up(r), green: up(g), blue: up(b), alpha: a)
    }

    static func hex(_ color: UIColor) -> String? {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        return String(format: "#%02X%02X%02X",
                      Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }

    static func color(fromHex hex: String) -> UIColor? {
        guard let s = strippedHex(hex), s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        return UIColor(red: CGFloat((v >> 16) & 0xFF) / 255,
                       green: CGFloat((v >> 8) & 0xFF) / 255,
                       blue: CGFloat(v & 0xFF) / 255,
                       alpha: 1)
    }

    /// 归一化十六进制：兼容大小写、有无 #、3 位自动补 6 位，统一输出 `#RRGGBB`。
    static func normalizedHex(_ raw: String) -> String? {
        guard var s = strippedHex(raw) else { return nil }
        if s.count == 3 { s = String(s.map { "\($0)\($0)" }.joined()) }
        guard s.count == 6, UInt32(s, radix: 16) != nil else { return nil }
        return "#" + s.uppercased()
    }

    private static func strippedHex(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if s.hasPrefix("#") { s.removeFirst() }
        guard !s.isEmpty, s.allSatisfy({ $0.isHexDigit }) else { return nil }
        return s
    }

    /// 选了智能色时，背景换图后重算一次。
    func refreshSmartIfSelected() {
        guard selectedID == Self.smartID else { return }
        Self.applyFromStores()
    }

    /// 重新读取自定义背景图并算出智能色（背景换图 / 启停时调用）。
    static func refreshSmartPair() {
        let bg = AppBackgroundStore.shared
        guard let light = bg.lightImage ?? bg.darkImage else {
            smartPair = nil
            return
        }
        let dark = bg.darkImage ?? bg.lightImage
        let baseLight = averageColor(of: light) ?? UIColor.systemBlue
        let baseDark = dark.flatMap { averageColor(of: $0) } ?? baseLight
        smartPair = (light: readable(baseLight, onLight: true), dark: readable(baseDark, onLight: false))
    }

    /// 平均色太浅 / 太深时收一收，保证当作高亮色时文字和描边都看得见。
    private static func readable(_ c: UIColor, onLight: Bool) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard c.getRed(&r, green: &g, blue: &b, alpha: &a) else { return c }
        let luma = 0.299 * r + 0.587 * g + 0.114 * b
        if onLight, luma > 0.72 {
            let k: CGFloat = 0.72
            return UIColor(red: r * k, green: g * k, blue: b * k, alpha: 1)
        }
        if !onLight, luma < 0.30 { return lighten(c) }
        return c
    }

    /// 1×1 重绘取平均色：比 CoreImage 便宜，也不依赖滤镜可用性。
    static func averageColor(of image: UIImage) -> UIColor? {
        guard let cg = image.cgImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8,
                                  bytesPerRow: 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return UIColor(red: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255,
                       blue: CGFloat(pixel[2]) / 255, alpha: 1)
    }
}

// MARK: - 全局字号

/// 全局字号倍率：所有 `Font.stv` / `.dsFont` 的文字都乘这一档。
/// 数字、日期等本身用 `monospacedDigit()` 渲染，缩放后仍然对齐。
final class AppTextStore: ObservableObject {
    static let shared = AppTextStore()
    static let scaleKey = "stv.text.scale"

    static let minScale: CGFloat = 0.85
    static let maxScale: CGFloat = 1.30
    /// 档位步进（− / + 按钮）。
    static let stepSize: CGFloat = 0.05

    struct Step: Identifiable, Hashable {
        let id: String
        let title: String
        let value: CGFloat
    }

    /// 快捷档位：小 / 标准 / 大 / 超大。
    static let steps: [Step] = [
        Step(id: "s", title: "小", value: 0.90),
        Step(id: "m", title: "标准", value: 1.00),
        Step(id: "l", title: "大", value: 1.15),
        Step(id: "xl", title: "超大", value: 1.30),
    ]

    /// 供 `Font.stv` 这类非隔离上下文同步读取。
    nonisolated(unsafe) static var scale: CGFloat = 1

    /// 旧版单色字体颜色键（深浅共用）；升级时迁移到下面两套后删除。
    static let fontColorKey = "stv.text.fontColor"
    static let fontColorLightKey = "stv.text.fontColor.light"
    static let fontColorDarkKey = "stv.text.fontColor.dark"
    /// 自定义字体颜色（供 STVTheme 同步读取），浅色/深色各一份；nil = 该模式跟随主题。
    nonisolated(unsafe) static var fontColorLight: UIColor?
    nonisolated(unsafe) static var fontColorDark: UIColor?
    @Published var fontColorLightHex: String? {
        didSet { Self.persistFontColor(fontColorLightHex, key: Self.fontColorLightKey); Self.refreshFontColors(light: fontColorLightHex, dark: fontColorDarkHex) }
    }
    @Published var fontColorDarkHex: String? {
        didSet { Self.persistFontColor(fontColorDarkHex, key: Self.fontColorDarkKey); Self.refreshFontColors(light: fontColorLightHex, dark: fontColorDarkHex) }
    }

    private static func persistFontColor(_ hex: String?, key: String) {
        if let hex {
            UserDefaults.standard.set(hex, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    private static func refreshFontColors(light: String?, dark: String?) {
        fontColorLight = light.flatMap { AppAccentStore.color(fromHex: $0) }
        fontColorDark = dark.flatMap { AppAccentStore.color(fromHex: $0) }
    }

    /// 读两套字体颜色；旧版单色值在两套都未设置时同时迁入两套（不丢已选颜色），随后删旧键。
    private static func loadFontColorHexes() -> (light: String?, dark: String?) {
        let d = UserDefaults.standard
        var light = d.string(forKey: fontColorLightKey)
        var dark = d.string(forKey: fontColorDarkKey)
        if light == nil, dark == nil, let legacy = d.string(forKey: fontColorKey) {
            light = legacy
            dark = legacy
            d.set(legacy, forKey: fontColorLightKey)
            d.set(legacy, forKey: fontColorDarkKey)
        }
        if d.string(forKey: fontColorKey) != nil {
            d.removeObject(forKey: fontColorKey)
        }
        return (light, dark)
    }

    func fontColorHex(for scheme: ColorScheme) -> String? {
        scheme == .dark ? fontColorDarkHex : fontColorLightHex
    }

    @Published var scaleValue: CGFloat {
        didSet {
            let v = Self.clamp(scaleValue)
            if v != scaleValue { scaleValue = v; return }
            UserDefaults.standard.set(Double(v), forKey: Self.scaleKey)
            Self.scale = v
        }
    }

    private init() {
        let saved = UserDefaults.standard.object(forKey: Self.scaleKey) as? Double ?? 1
        let v = Self.clamp(CGFloat(saved))
        self.scaleValue = v
        Self.scale = v
        let hexes = Self.loadFontColorHexes()
        self.fontColorLightHex = hexes.light
        self.fontColorDarkHex = hexes.dark
        Self.refreshFontColors(light: hexes.light, dark: hexes.dark)
    }

    var percentTitle: String { "\(Int((scaleValue * 100).rounded()))%" }
    var isDefault: Bool { abs(scaleValue - 1) < 0.001 }

    func reset() { scaleValue = 1 }

    /// − / + 按钮：按 5% 步进。
    func nudge(_ direction: Int) {
        guard direction != 0 else { return }
        adjust(by: direction > 0 ? Self.stepSize : -Self.stepSize)
    }

    func adjust(by delta: CGFloat) {
        scaleValue = Self.clamp(scaleValue + delta)
    }

    func reloadFromDefaults() {
        let saved = UserDefaults.standard.object(forKey: Self.scaleKey) as? Double ?? 1
        let v = Self.clamp(CGFloat(saved))
        if scaleValue != v { scaleValue = v }
        Self.scale = v
        let hexes = Self.loadFontColorHexes()
        if fontColorLightHex != hexes.light { fontColorLightHex = hexes.light }
        if fontColorDarkHex != hexes.dark { fontColorDarkHex = hexes.dark }
        Self.refreshFontColors(light: hexes.light, dark: hexes.dark)
    }

    /// 系统取色器绑定：只编辑当前模式那一份（与自定义背景同一规则），选色即落盘。
    func fontColorBinding(for scheme: ColorScheme) -> Binding<Color> {
        Binding(
            get: {
                let custom = scheme == .dark ? Self.fontColorDark : Self.fontColorLight
                return custom.map { Color($0) } ?? STVTheme.text
            },
            set: { color in
                guard let hex = AppAccentStore.hex(UIColor(color)) else { return }
                if scheme == .dark { self.fontColorDarkHex = hex } else { self.fontColorLightHex = hex }
            }
        )
    }

    /// 只清当前模式那一份，另一模式的字体颜色保留。
    func resetFontColor(for scheme: ColorScheme) {
        if scheme == .dark { fontColorDarkHex = nil } else { fontColorLightHex = nil }
    }

    // MARK: 解析

    static func clamp(_ v: CGFloat) -> CGFloat {
        min(max(v, minScale), maxScale)
    }

    /// 字号缩放：主体倍率 × 角色覆盖，最小值兜到 8pt，避免脚注被压到读不清。
    static func scaled(_ size: CGFloat) -> CGFloat {
        max((size * scale).rounded(), 8)
    }

    /// 角色覆盖后的字号（role 为空则只吃全局倍率）。
    static func scaled(_ size: CGFloat, role: FontRole?) -> CGFloat {
        let local = role.flatMap { AppFontRoleStore.override(for: $0)?.scale }.map { CGFloat($0) } ?? scale
        return max((size * local).rounded(), 8)
    }

    /// 角色覆盖后的字重。
    static func weight(_ weight: Font.Weight, role: FontRole?) -> Font.Weight {
        guard let raw = role.flatMap({ AppFontRoleStore.override(for: $0)?.weight }) else { return weight }
        switch raw {
        case 300: return .light
        case 600: return .semibold
        case 800: return .heavy
        default: return .regular
        }
    }

    /// 角色字体三态：跟随全局 / 固定系统字体 / 指定字体族。
    /// 旧实现把 "system" 和「跟随全局」都交出 nil，调用方再 ?? 全局自定义，
    /// 导致选了系统字体实际仍用全局自定义（哨兵失效）。
    enum FamilyResolution {
        case inherit
        case system
        case custom(String)
    }

    static func familyResolution(role: FontRole?) -> FamilyResolution {
        guard let role, let family = AppFontRoleStore.override(for: role)?.family else { return .inherit }
        return family == "system" ? .system : .custom(family)
    }
}

// MARK: - 局部（按角色）字体覆盖

/// 可以单独覆盖字体 / 字号 / 字重的界面角色。没设置的项一律「跟随全局」。
enum FontRole: String, CaseIterable, Identifiable, Codable {
    case nav
    case title
    case account
    case body
    case button
    case number
    case badge
    case sheet

    var id: String { rawValue }

    var title: String {
        switch self {
        case .nav: return "导航与底栏"
        case .title: return "页面标题"
        case .account: return "账号卡片"
        case .body: return "正文与列表"
        case .button: return "按钮"
        case .number: return "数字与日期"
        case .badge: return "徽章与角标"
        case .sheet: return "弹窗与面板"
        }
    }

    var detail: String {
        switch self {
        case .nav: return "顶部胶囊导航、底部标签栏、侧边栏"
        case .title: return "分区标题、页面大标题"
        case .account: return "我的页资料卡与平台账号"
        case .body: return "设置项、简介、说明文字"
        case .button: return "主按钮、胶囊按钮、菜单项"
        case .number: return "集数、热度、时间、统计数字"
        case .badge: return "新剧角标、排行数字、成就徽章"
        case .sheet: return "弹窗标题与面板内容"
        }
    }
}

/// 单个角色的覆盖值；全部为 nil 表示跟随全局。
struct FontRoleOverride: Codable, Equatable {
    var scale: Double? = nil
    var weight: Int? = nil
    /// nil = 跟随全局字体；"system" = 固定系统字体；其他 = 字体族名。
    var family: String? = nil

    var isInherited: Bool { scale == nil && weight == nil && family == nil }
}

final class AppFontRoleStore: ObservableObject {
    static let shared = AppFontRoleStore()
    static let key = "stv.text.roles"

    /// 供 `Font.stv` 同步读取。
    nonisolated(unsafe) static var snapshot: [String: FontRoleOverride] = [:]

    @Published private(set) var overrides: [String: FontRoleOverride]

    private init() {
        let loaded = Self.load()
        self.overrides = loaded
        Self.snapshot = loaded
    }

    static func override(for role: FontRole) -> FontRoleOverride? {
        snapshot[role.rawValue]
    }

    func override(for role: FontRole) -> FontRoleOverride? { overrides[role.rawValue] }

    func set(_ value: FontRoleOverride?, for role: FontRole) {
        if let value, !value.isInherited {
            overrides[role.rawValue] = value
        } else {
            overrides.removeValue(forKey: role.rawValue)
        }
        Self.persist(overrides)
    }

    func reset(_ role: FontRole) {
        overrides.removeValue(forKey: role.rawValue)
        Self.persist(overrides)
    }

    func resetAll() {
        overrides.removeAll()
        Self.persist(overrides)
    }

    func reloadFromDefaults() {
        let loaded = Self.load()
        if overrides != loaded { overrides = loaded }
        Self.snapshot = loaded
    }

    /// 已覆盖的角色数量，给入口行显示摘要。
    var customisedCount: Int { overrides.count }

    /// 导出成 JSON 字符串，供 `.idjbackup` 存放（不依赖内部类型版本）。
    func exportJSONString() -> String? {
        // 空覆盖导出空字符串：恢复时据此清空本机存量；旧备份 nil = 无此字段、保持现值。
        guard !overrides.isEmpty else { return "" }
        guard let data = try? JSONEncoder().encode(overrides) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func load() -> [String: FontRoleOverride] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let map = try? JSONDecoder().decode([String: FontRoleOverride].self, from: data) else { return [:] }
        return map
    }

    private static func persist(_ map: [String: FontRoleOverride]) {
        snapshot = map
        guard let data = try? JSONEncoder().encode(map) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    static func persistFromBackup(_ map: [String: FontRoleOverride]) {
        snapshot = map
        shared.overrides = map
        guard let data = try? JSONEncoder().encode(map) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}
