import Foundation

/// 把 `year-summary/` 模板内联成无外部依赖的单文件 HTML。
enum YearSummaryHTML {
    enum AssemblyError: LocalizedError, Equatable {
        case missingResources
        case missingFile(String)
        case missingMarker(String)
        case invalidData

        var errorDescription: String? {
            switch self {
            case .missingResources: return "找不到年终总结资源目录（应用内置或源码 year-summary）。"
            case .missingFile(let name): return "缺少年终总结资源文件：\(name)。"
            case .missingMarker(let marker): return "年终总结模板缺少标记：\(marker)。"
            case .invalidData: return "年终总结数据无法序列化。"
            }
        }
    }

    static let styleMarker = #"<link rel="stylesheet" href="./style.css">"#
    static let threeMarker = #"<script src="./vendor/three.global.js"></script>"#
    static let appMarker = #"<script src="./app.js"></script>"#
    static let dataMarker = "/*__YEAR_DATA__*/"

    /// 读取模板目录并组装；文件缺失或标记缺失都会抛错，不产出坏文件。
    static func assemble(root: URL, data: JSON) throws -> String {
        func read(_ relative: String) throws -> String {
            let url = root.appendingPathComponent(relative)
            guard let text = try? String(contentsOf: url, encoding: .utf8) else {
                throw AssemblyError.missingFile(relative)
            }
            return text
        }
        let template = try read("index.html")
        let style = try read("style.css")
        let three = try read("vendor/three.global.js")
        let app = try read("app.js")
        return try assemble(template: template, style: style, three: three, app: app, data: data)
    }

    static func assemble(template: String, style: String, three: String, app: String, data: JSON) throws -> String {
        try assemble(template: template, style: style, three: three, app: app, dataJSON: dataText(for: data))
    }

    /// 纯字符串组装；数据文本在这里统一做 `</script>` / U+2028 等转义。
    static func assemble(template: String, style: String, three: String, app: String, dataJSON: String) throws -> String {
        for marker in [styleMarker, threeMarker, appMarker, dataMarker] where !template.contains(marker) {
            throw AssemblyError.missingMarker(marker)
        }
        // 先替换数据，避免内联脚本里恰好出现的标记被二次替换。
        var html = template.replacingOccurrences(of: dataMarker, with: sanitize(dataJSON))
        html = html.replacingOccurrences(of: styleMarker, with: "<style>\n\(style)\n</style>")
        html = html.replacingOccurrences(of: threeMarker, with: "<script>\n\(three)\n</script>")
        html = html.replacingOccurrences(of: appMarker, with: "<script>\n\(app)\n</script>")
        return html
    }

    /// 序列化后把会截断 `<script>` 或破坏 JS 字面量的字符转成安全转义。
    static func dataText(for data: JSON) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard let encoded = try? encoder.encode(data),
              let text = String(data: encoded, encoding: .utf8) else { throw AssemblyError.invalidData }
        return sanitize(text)
    }

    static func sanitize(_ text: String) -> String {
        text.replacingOccurrences(of: "<", with: "\\u003c")
            .replacingOccurrences(of: ">", with: "\\u003e")
            .replacingOccurrences(of: "&", with: "\\u0026")
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }
}
