import Foundation

/// WKWebView 与年终总结页面之间的分享卡保存桥：解析页面发来的 base64 PNG，
/// 清洗文件名并校验图片，再交给原生保存面板写盘。
enum YearSummaryShareCard {
    static let handlerName = "yearSummary"
    static let messageType = "saveShareCard"
    static let maxFileNameLength = 80
    /// PNG 文件头：89 50 4E 47 0D 0A 1A 0A。
    static let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47]

    struct Message: Equatable {
        let data: Data
        let fileName: String
    }

    enum ParseError: LocalizedError, Equatable {
        case emptyData
        case invalidBase64
        case notPNG

        var errorDescription: String? {
            switch self {
            case .emptyData: return "分享卡数据为空"
            case .invalidBase64: return "分享卡数据不是有效的 Base64 图片"
            case .notPNG: return "分享卡数据不是 PNG 图片"
            }
        }
    }

    /// 解析 script message 的 body。不是 `saveShareCard` 消息（含未知 type、畸形 body）返回 nil，
    /// 由调用方静默忽略；是保存消息但数据不合法时返回 failure。
    static func parse(body: Any, year: Int = YearSummaryRules.year) -> Result<Message, ParseError>? {
        guard let dict = body as? [String: Any],
              let type = dict["type"] as? String,
              type == messageType else { return nil }
        let fileName = sanitizeFileName(dict["fileName"] as? String, year: year)
        guard let base64 = dict["pngBase64"] as? String else { return .failure(.emptyData) }
        let trimmed = base64.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.emptyData) }
        guard let data = Data(base64Encoded: trimmed) else { return .failure(.invalidBase64) }
        guard !data.isEmpty else { return .failure(.emptyData) }
        guard data.starts(with: pngMagic) else { return .failure(.notPNG) }
        return .success(Message(data: data, fileName: fileName))
    }

    /// 只保留最后一段文件名，去掉路径分隔符与控制字符；必须以 `.png` 结尾，否则回退默认名。
    static func sanitizeFileName(_ raw: String?, year: Int = YearSummaryRules.year) -> String {
        let fallback = YearSummaryRules.shareCardFilename(year: year)
        guard let raw else { return fallback }
        let normalized = raw.replacingOccurrences(of: "\\", with: "/")
        let last = (normalized as NSString).lastPathComponent
        var name = String(last.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        name = name.replacingOccurrences(of: "/", with: "")
        name = name.replacingOccurrences(of: "\\", with: "")
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.lowercased().hasSuffix(".png") else { return fallback }
        var base = String(name.dropLast(4)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty, base != ".", base != ".." else { return fallback }
        if base.count > maxFileNameLength - 4 {
            base = String(base.prefix(maxFileNameLength - 4))
        }
        return base + ".png"
    }
}
