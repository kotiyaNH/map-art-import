import Foundation

// MARK: - 命名校验与规范化（纯函数，无状态）
//
// 模板名 / 地图画名 / 预置结构名共用一套规则（与引擎侧下限校验
// 同口径，填错进游戏加载不到）：
// - 模板名、结构名：恰一个英文冒号的「命名空间:名字」，命名空间
//   仅 ASCII 字母数字 _ . -（规范化转小写、去首尾空白），名部无
//   空格与 \ : * ? " < > | 及控制符，斜杠不在首尾、无双斜杠，
//   中文冒号专门提示；可中文。
// - 地图画名：可空（空用模板名冒号后部分），无 * ? " < > | 与控制符。
// - 长度 ≤128 按 Unicode 码点计（与安卓口径一致；Swift .count 按
//   字素簇计，组合字符会少算）。
// 控制符口径：C0 0x00-0x1F、DEL 0x7F、C1 0x80-0x9F。

enum MapArtNaming {
    /// 输入框截断上限（打字时截，校验上限是 128 码点）。
    static let inputLimit = 256
    /// 校验长度上限（Unicode 码点）。
    static let lengthLimit = 128

    static func hasControlScalar(_ text: String) -> Bool {
        text.unicodeScalars.contains {
            $0.value < 0x20 || $0.value == 0x7F
                || (0x80...0x9F).contains($0.value)
        }
    }

    /// 规范化模板名：去首尾空白、命名空间转小写。撞名检查、导入、
    /// 复制都用这个，不用输入框原文。无冒号时原样返回（校验会拦）。
    static func normalizedTemplateName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colon = trimmed.firstIndex(of: ":") else { return trimmed }
        return trimmed[..<colon].lowercased() + ":"
            + String(trimmed[trimmed.index(after: colon)...])
    }

    /// 「命名空间:名字」校验，subject 是文案主语（模板名/结构名）。
    /// allowEmpty 为 true 时空串放行（预置结构名手填为空时引擎兜底）。
    static func namespacedNameError(_ raw: String, subject: String,
                                    allowEmpty: Bool) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return allowEmpty ? nil : "\(subject)不能为空"
        }
        if trimmed.contains("：") {
            return "\(subject)冒号要用英文冒号 :，比如 mapart:海报1"
        }
        if trimmed.unicodeScalars.count > lengthLimit {
            return "\(subject)太长了，控制在 128 个字以内"
        }
        let parts = trimmed.split(separator: ":",
                                  omittingEmptySubsequences: false)
        if parts.count != 2 {
            return "\(subject)要带命名空间，比如 mapart:海报1"
        }
        let namespace = String(parts[0])
        let name = String(parts[1])
        if namespace.isEmpty || name.isEmpty {
            return "\(subject)冒号前后都不能为空，比如 mapart:海报1"
        }
        let namespaceOK = namespace.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber
                || $0 == "_" || $0 == "-" || $0 == ".")
        }
        if !namespaceOK {
            return "\(subject)冒号前只能用英文字母、数字和 _ . -，比如 mapart:海报1"
        }
        if name.contains(where: { $0.isWhitespace
            || "\\:*?\"<>|".contains($0) })
            || hasControlScalar(name) {
            return "\(subject)不能有空格和 \\ : * ? \" < > | 这些符号"
        }
        if name.hasPrefix("/") || name.hasSuffix("/")
            || name.contains("//") {
            return "\(subject)里的斜杠位置不对"
        }
        return nil
    }

    static func templateNameError(_ raw: String) -> String? {
        namespacedNameError(raw, subject: "模板名", allowEmpty: false)
    }

    static func structureNameError(_ raw: String) -> String? {
        namespacedNameError(raw, subject: "结构名", allowEmpty: true)
    }

    /// 地图画名校验：可空（引擎用模板名冒号后部分兜底）。
    static func artNameError(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.unicodeScalars.count > lengthLimit {
            return "地图画名称太长了，控制在 128 个字以内"
        }
        if trimmed.contains(where: { "*?\"<>|".contains($0) })
            || hasControlScalar(trimmed) {
            return "地图画名称里不能有 * ? \" < > | 和控制字符"
        }
        return nil
    }

    /// 实际写入的地图画名（空名时与引擎兜底一致：模板名冒号后部分）。
    static func effectiveArtName(artName: String,
                                 templateName: String) -> String {
        let trimmed = artName.trimmingCharacters(
            in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let template = normalizedTemplateName(templateName)
        if let colon = template.firstIndex(of: ":") {
            return String(template[template.index(after: colon)...])
        }
        return template
    }

    /// 两个模板名规范化后是否同名（大小写命名空间同名算撞）。
    static func templateNamesCollide(_ lhs: String, _ rhs: String) -> Bool {
        normalizedTemplateName(lhs) == normalizedTemplateName(rhs)
    }

    /// 批量队列每图画名：文件名去扩展名后清洗——空白与模板名
    /// 名部非法字符（\ / : * ? " < > |）及控制符换 _，去首尾
    /// 点/下划线，截到 118 码点（给 mapart: 前缀与 -2 后缀留
    /// 位置，模板名总长 ≤128）；清洗后为空兜底「地图画」。
    static func batchArtName(fileName: String) -> String {
        let base = (fileName as NSString).deletingPathExtension
        var cleaned = ""
        for character in base {
            if character.isWhitespace
                || "\\/:*?\"<>|".contains(character)
                || hasControlScalar(String(character)) {
                cleaned.append("_")
            } else {
                cleaned.append(character)
            }
        }
        var name = cleaned
        while name.hasPrefix(".") || name.hasPrefix("_") {
            name.removeFirst()
        }
        while name.hasSuffix(".") || name.hasSuffix("_") {
            name.removeLast()
        }
        while name.unicodeScalars.count > 118 { name.removeLast() }
        return name.isEmpty ? "地图画" : name
    }

    /// 批量画名防撞：模板名 mapart:<画名> 与存档已有模板及队列
    /// 内已规划模板撞名时自动加 -2/-3… 后缀（画名与模板名同
    /// 步带后缀），总长超 128 码点先截词干再加后缀。
    static func uniquifiedBatchArtName(
        base: String, takenTemplates: Set<String>) -> String {
        func taken(_ art: String) -> Bool {
            takenTemplates.contains {
                templateNamesCollide($0, "mapart:\(art)")
            }
        }
        if !taken(base) { return base }
        var number = 2
        while true {
            let suffix = "-\(number)"
            var stem = base
            while stem.unicodeScalars.count + suffix.count > 121 {
                stem.removeLast()
            }
            let candidate = stem + suffix
            if !taken(candidate) { return candidate }
            number += 1
        }
    }

    /// 批量背包预置手填结构名防撞：与存档已有/队列内模板名及
    /// 本批已用结构名撞名时同样加 -2/-3… 后缀（跟随模板名时
    /// 不走这里，各图结构名就是各自模板名）。
    static func uniquifiedStructureName(
        base: String, taken: Set<String>) -> String {
        func collides(_ name: String) -> Bool {
            taken.contains { templateNamesCollide($0, name) }
        }
        if !collides(base) { return base }
        var number = 2
        while true {
            let suffix = "-\(number)"
            var stem = base
            while stem.unicodeScalars.count + suffix.count
                    > lengthLimit {
                stem.removeLast()
            }
            let candidate = stem + suffix
            if !collides(candidate) { return candidate }
            number += 1
        }
    }

    /// 导出文件名清理：画名（无画名时存档名）去扩展、非法字符/控制符换 _、
    /// 去首尾点空白、截 60 字、空兜底「存档」。显示名可能带路径
    /// 分隔符和控制字符，不能直接拼进文件路径。
    static func sanitizeFileBase(_ name: String) -> String {
        let raw = (name as NSString).deletingPathExtension
        var cleaned = ""
        for character in raw {
            if hasControlScalar(String(character))
                || "/\\:*?\"<>|".contains(character) {
                cleaned.append("_")
            } else {
                cleaned.append(character)
            }
        }
        var base = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasPrefix(".") { base.removeFirst() }
        while base.hasSuffix(".") { base.removeLast() }
        base = base.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.count > 60 { base = String(base.prefix(60)) }
        return base.isEmpty ? "存档" : base
    }
}
