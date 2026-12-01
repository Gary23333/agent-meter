import SwiftUI

/// Display names, colours and Chinese copy for backend identifiers.
enum Catalog {
    struct Brand {
        let name: String
        let symbol: String
        let tint: Color
    }

    static let order = ["codex", "claude", "antigravity", "kimi", "qoder", "workbuddy", "trae_cn", "minimax_code", "zcode", "volcengine", "doubao", "minimax_design", "dreamina", "mimo", "stepfun", "deepseek_api"]
    static let metricOrder = ["quota", "reset_time", "reset_cards", "credits", "tokens", "cost",
                              "renewal_time", "renewal_countdown", "renewal_amount",
                              "credit_refresh_time", "credit_refresh_countdown"]

    /// User order first (set in 调整顺序), then the built-in order.
    static func rank(_ id: String) -> Int {
        if let custom = UserDefaults.standard.stringArray(forKey: "sourceOrder"), let i = custom.firstIndex(of: id) {
            return i
        }
        let base = ConnectionManager.provider(ofSlot: id)
        return 10_000 + (order.firstIndex(of: base) ?? order.count) * 10 + ConnectionManager.order(ofSlot: id)
    }

    static func brand(_ id: String) -> Brand {
        if id.contains("#") { return brand(ConnectionManager.provider(ofSlot: id)) }
        switch id {
        case "codex": return Brand(name: "Codex", symbol: "chevron.left.forwardslash.chevron.right", tint: Color(red: 0.10, green: 0.66, blue: 0.52))
        case "claude": return Brand(name: "Claude Code", symbol: "staroflife.fill", tint: Color(red: 0.85, green: 0.47, blue: 0.34))
        case "kimi": return Brand(name: "Kimi Code", symbol: "moon.stars.fill", tint: Color(red: 0.24, green: 0.47, blue: 0.96))
        case "kimi_desktop": return Brand(name: "Kimi 桌面端", symbol: "desktopcomputer", tint: Color(red: 0.18, green: 0.39, blue: 0.88))
        case "qoder": return Brand(name: "Qoder CN", symbol: "cube.fill", tint: .indigo)
        case "workbuddy": return Brand(name: "WorkBuddy", symbol: "person.2.fill", tint: Color(red: 0.13, green: 0.55, blue: 0.95))
        case "trae_cn": return Brand(name: "TRAE CN", symbol: "triangle.fill", tint: Color(red: 0.20, green: 0.80, blue: 0.55))
        case "minimax_code": return Brand(name: "MiniMax Code", symbol: "waveform", tint: Color(red: 0.95, green: 0.42, blue: 0.24))
        case "minimax_design": return Brand(name: "MiniMax Design", symbol: "paintpalette.fill", tint: Color(red: 0.93, green: 0.30, blue: 0.55))
        case "dreamina": return Brand(name: "即梦", symbol: "sparkles", tint: Color(red: 0.55, green: 0.36, blue: 0.96))
        case "deepseek_api": return Brand(name: "DeepSeek API", symbol: "fish.fill", tint: Color(red: 0.25, green: 0.42, blue: 0.95))
        case "zcode": return Brand(name: "ZCode", symbol: "z.square.fill", tint: Color(red: 0.16, green: 0.38, blue: 0.98))
        case "volcengine": return Brand(name: "火山方舟 Coding Plan", symbol: "flame.fill", tint: Color(red: 0.20, green: 0.44, blue: 1.0))
        case "doubao": return Brand(name: "豆包", symbol: "bubble.left.and.bubble.right.fill", tint: Color(red: 0.14, green: 0.62, blue: 0.86))
        case "doubao_work": return Brand(name: "豆包工作", symbol: "briefcase.fill", tint: Color(red: 0.14, green: 0.62, blue: 0.86))
        case "mimo": return Brand(name: "MiMo API", symbol: "bolt.horizontal.fill", tint: Color(red: 1.0, green: 0.42, blue: 0.0))
        case "stepfun": return Brand(name: "阶跃星辰", symbol: "figure.stairs", tint: Color(red: 0.15, green: 0.55, blue: 0.95))
        case "reset_forecast": return Brand(name: "重置预测", symbol: "clock.arrow.2.circlepath", tint: Color(red: 0.42, green: 0.36, blue: 0.92))
        case "imported_history": return Brand(name: "历史导入", symbol: "clock.arrow.circlepath", tint: Color(red: 0.45, green: 0.47, blue: 0.52))
        case "opencode": return Brand(name: "OpenCode", symbol: "terminal.fill", tint: Color(red: 0.45, green: 0.40, blue: 0.90))
        case "gemini": return Brand(name: "Gemini CLI", symbol: "diamond.fill", tint: Color(red: 0.26, green: 0.52, blue: 0.96))
        case "antigravity": return Brand(name: "Antigravity", symbol: "paperplane.fill", tint: Color(red: 0.30, green: 0.47, blue: 0.95))
        case "deepseek_harness": return Brand(name: "DeepSeek Harness", symbol: "wrench.and.screwdriver.fill", tint: Color(red: 0.36, green: 0.52, blue: 0.98))
        case "mimo_code": return Brand(name: "MiMo Code", symbol: "bolt.fill", tint: Color(red: 1.0, green: 0.55, blue: 0.10))
        case "deveco": return Brand(name: "DevECo", symbol: "d.square.fill", tint: Color(red: 0.20, green: 0.60, blue: 0.86))
        case "kimi_legacy": return Brand(name: "Kimi 旧 CLI", symbol: "moon.fill", tint: Color(red: 0.35, green: 0.45, blue: 0.75))
        default:
            if id.hasPrefix("codexbar:") {
                let inner = brand(String(id.dropFirst("codexbar:".count)))
                return Brand(name: inner.name + " · CodexBar", symbol: inner.symbol, tint: inner.tint)
            }
            return Brand(name: id, symbol: "circle.grid.2x2.fill", tint: .gray)
        }
    }

    static func shortName(_ id: String) -> String {
        let id = ConnectionManager.provider(ofSlot: id)
        return ["codex": "Codex", "claude": "Claude", "kimi": "Kimi", "kimi_desktop": "Kimi 桌面", "qoder": "Qoder", "workbuddy": "WorkBuddy", "trae_cn": "TRAE", "minimax_code": "MiniMax",
         "minimax_design": "Design", "dreamina": "即梦", "deepseek_api": "DeepSeek",
         "zcode": "ZCode", "volcengine": "火山", "doubao": "豆包", "doubao_work": "豆包工作", "mimo": "MiMo", "stepfun": "阶跃",
         "opencode": "OpenCode", "gemini": "Gemini", "antigravity": "Antigravity", "deepseek_harness": "DS Harness", "reset_forecast": "预测",
         "mimo_code": "MiMo Code", "deveco": "DevECo", "kimi_legacy": "Kimi 旧版"][id]
            ?? brand(id).name
    }

    static func scopeLabel(_ scope: String) -> String {
        switch scope {
        case "account": return "订阅账户"
        case "api_account": return "API 账户"
        case "creative_account": return "创作账户"
        case "creative_personal_account": return "个人创作账户"
        case "local_imported_history": return "本机历史"
        case "local_session_history": return "本机记录"
        case "external_forecast": return "第三方预测"
        default: return scope
        }
    }

    static func statusLabel(_ status: String) -> String {
        switch status {
        case "available": return "正常"
        case "partial": return "部分"
        case "not_provided": return "未提供"
        case "not_connected": return "未连接"
        case "not_supported": return "暂不支持"
        case "error": return "读取失败"
        case "stale": return "数据过期"
        default: return status
        }
    }

    static func statusColor(_ status: String) -> Color {
        switch status {
        case "available": return .green
        case "partial": return .teal
        case "stale": return .orange
        case "error": return .red
        case "not_connected": return Color.gray.opacity(0.75)
        default: return Color.secondary.opacity(0.4)
        }
    }

    static func reason(_ code: String?) -> String {
        guard let code else { return "" }
        let map: [String: String] = [
            "source_does_not_return_field": "来源未返回此项",
            "cli_not_available": "未找到命令行工具",
            "dsh_sessions_unreadable": "部分 DeepSeek Harness 会话日志无法读取",
            "codex_state_not_found": "未找到 Codex 会话索引",
            "codex_state_unreadable": "无法读取 Codex 会话索引",
            "codex_rollout_unreadable": "部分 Codex 日志无法读取",
            "unsupported_codex_state_schema": "Codex 会话索引格式暂未支持",
            "agy_conversations_unreadable": "部分 Antigravity 会话库无法读取",
            "local_only_mode": "本次仅采集本机账本",
            "rpc_timeout": "Codex 账户读取超时，正在使用上次数据",
            "rpc_disconnected": "Codex 后台连接已断开，正在使用上次数据",
            "rpc_request_failed": "Codex 服务暂时无法返回数据，正在使用上次数据",
            "rpc_method_unavailable": "当前 Codex 版本不支持该查询",
            "database_not_found": "未找到数据库",
            "not_authenticated": "未登录或登录已失效，请在「连接网页账户 / API 密钥」中重新登录",
            "kimi_server_not_running": "Kimi 服务未运行",
            "kimi_server_token_missing": "Kimi 服务凭据缺失",
            "qoder_sdk_initialization_failed": "Qoder SDK 初始化失败",
            "qoder_sdk_not_installed": "未安装 Qoder SDK",
            "qoder_not_authenticated": "Qoder 未登录",
            "qoder_usage_unavailable": "Qoder 未返回用量",
            "minimax_credential_not_connected": "未填写 API Key，且网页登录不可用时无法查询",
            "deepseek_credential_not_connected": "未填写 API Key（在「连接网页账户 / API 密钥」里填写）",
            "zcode_credential_not_connected": "未连接（在「连接网页账户」里登录智谱开放平台，或粘贴 Coding Plan API Key）",
            "zcode_quota_api_error": "智谱返回错误",
            "unsupported_zcode_quota_contract": "智谱返回格式不支持",
            "zcode_cards_need_desktop_login": "重置卡需 ZCode 桌面登录，当前路线不读取",
            "volcengine_credential_not_connected": "未连接（在「连接网页账户」里登录火山引擎控制台，或填写 AccessKey）",
            "volcengine_not_authenticated": "火山引擎控制台未登录或登录已失效",
            "dreamina_web_no_data": "未读到数据，登录可能已失效，请重新登录",
            "volcengine_ark_key_not_supported": "填的是方舟 API Key，无法查询用量；请登录控制台或改填 AccessKey",
            "volcengine_no_coding_plan": "该账户没有 Coding Plan",
            "volcengine_no_quota_windows": "未返回额度窗口",
            "volcengine_api_error": "火山引擎返回错误",
            "mimo_not_authenticated": "MiMo 控制台未登录或登录已失效，请在「连接网页账户」中重新登录",
            "mimo_api_error": "MiMo 返回错误",
            "mimo_token_plan_usage_unrecognized": "未识别 Token Plan 用量格式",
            "unsupported_mimo_balance_contract": "MiMo 返回格式不支持",
            "stepfun_credential_not_connected": "未连接（在「连接网页账户」里登录阶跃星辰开放平台，或粘贴 API Key）",
            "stepfun_not_authenticated": "阶跃星辰控制台未登录或登录已失效，请重新登录",
            "stepfun_api_error": "阶跃星辰返回错误",
            "stepfun_no_step_plan": "该账户没有 STEP plan，只显示余额",
            "stepfun_step_plan_usage_unrecognized": "未识别 STEP plan 用量格式",
            "stepfun_step_plan_needs_console_login": "STEP plan 用量需登录控制台读取；API Key 只能查余额",
            "unsupported_stepfun_balance_contract": "阶跃星辰返回格式不支持",
            "invalid_stepfun_amount": "阶跃星辰返回的金额无法解析",
            "invalid_stepfun_rate": "阶跃星辰返回的用量比例无法解析",
            "invalid_stepfun_credits": "阶跃星辰返回的积分数无法解析",
            "invalid_stepfun_response": "阶跃星辰返回格式不支持",
            "doubao_credential_not_connected": "未连接豆包",
            "doubao_not_authenticated": "豆包登录已过期",
            "doubao_no_active_subscription": "豆包账号没有有效订阅",
            "doubao_no_quota_windows": "豆包未返回额度窗口",
            "doubao_quota_unavailable": "豆包额度暂不可用",
            "unsupported_doubao_contract": "豆包额度格式暂未支持",
            "doubao_no_balance_rows": "豆包未返回余额明细",
            "doubao_app_cookies_not_found": "未找到豆包 App 的登录数据",
            "doubao_keychain_denied": "钥匙串未授权读取豆包登录数据",
            "doubao_node_missing": "找不到 node，无法解密豆包登录数据",
            "doubao_app_cookies_unreadable": "豆包登录数据无法读取",
            "unsupported_doubao_cookie_format": "豆包登录数据格式暂未支持",
            "doubao_work_sessions_not_found": "未找到豆包工作会话",
            "dreamina_cli_not_available": "未找到即梦 CLI",
            "dreamina_not_authenticated": "即梦未登录",
            "design_gateway_not_ready": "MiniMax Design 未运行",
            "design_billing_scope_unavailable": "Design 计费范围不可用",
            "design_personal_scope_required": "需切换到个人账户",
            "design_account_changed_during_query": "查询中账户发生切换",
            "codexbar_not_installed": "未安装 CodexBar",
            "claude_not_logged_in": "Claude Code 未登录",
            "claude_subscription_login_missing": "未连接 Claude 账户，点「登录」用 claude.ai 账户连接",
            "claude_token_expired": "登录凭据已过期，使用一次 Claude Code 后自动恢复",
            "claude_keychain_denied": "钥匙串访问被拒绝",
            "claude_keychain_timeout": "等待钥匙串授权超时",
            "claude_keychain_unavailable": "无法访问钥匙串",
            "claude_usage_windows_missing": "未返回额度窗口",
            "connection_failed": "网络连接失败",
            "web_session_missing": "未登录网页账户",
            "disabled_by_user": "已在设置中关闭",
            "dreamina_subscription_cancelled": "已取消自动续费",
            "dreamina_no_scheduled_renewal": "没有已安排的续费",
            "claude_web_no_organization": "该账户没有可用的 Claude 组织",
            "workbuddy_api_error": "WorkBuddy 返回错误",
            "workbuddy_no_credit_packages": "没有积分包",
            "trae_no_credit_packs": "没有积分包",
            "unsupported_trae_contract": "TRAE 返回格式不支持",
            "unsupported_qoder_web_contract": "Qoder 返回格式不支持",
            "http_429": "请求过于频繁，稍后再试",
            "disabled_in_config": "已在配置中禁用",
            "zcode_db_not_found": "未找到 ZCode 用量数据库（本机未安装 ZCode）",
            "unsupported_zcode_usage_schema": "ZCode 数据库结构不兼容",
            "zcode_db_read_failed": "ZCode 数据库读取失败",
            "opencode_db_not_found": "未找到 OpenCode 数据库（本机未安装 OpenCode）",
            "unsupported_opencode_schema": "OpenCode 数据库结构不兼容",
            "opencode_db_read_failed": "OpenCode 数据库读取失败",
            "mimocode_db_not_found": "未找到 MiMo Code 用量库（本机未安装 MiMo Code）",
            "unsupported_mimocode_schema": "MiMo Code 用量库结构不兼容",
            "mimocode_db_read_failed": "MiMo Code 用量库读取失败",
            "deveco_db_not_found": "未找到 DevECo 用量库（本机未安装 DevECo）",
            "unsupported_deveco_schema": "DevECo 用量库结构不兼容",
            "deveco_db_read_failed": "DevECo 用量库读取失败",
            "kimi_legacy_sessions_not_found": "未找到旧版 Kimi CLI 会话记录（本机未用过旧版 Kimi）",
            "dreamina_canvas_cli_no_credit_query": "画布 CLI 不提供积分查询，积分由网页采集补充",
            "zcode_desktop_not_installed": "未找到 ZCode 桌面端登录（本机未安装或未登录 ZCode）",
            "zcode_desktop_credentials_unreadable": "ZCode 桌面端凭据无法解析（可能未登录或版本变化）",
            "zcode_desktop_node_missing": "缺少 node，无法解读 ZCode 桌面端凭据",
            "zcode_desktop_quota_unavailable": "ZCode 桌面端登录无法读取额度，重置卡不受影响",
            "zcode_reset_api_error": "ZCode 重置卡查询失败",
            "unsupported_zcode_reset_contract": "ZCode 重置卡返回格式暂未支持",
            "workbuddy_projects_not_found": "未找到 WorkBuddy 本地会话记录",
            "codex_sessions_not_found": "未找到 Codex 会话记录（本机未安装 Codex CLI）",
            "codex_images_not_found": "未找到 Codex 生图归档（本机未用内置生图）",
            "codex_history_unavailable": "生图调用记录暂不可读，仅按图片文件统计",
            "claude_projects_not_found": "未找到 Claude Code 会话记录（本机未安装 Claude Code）",
            "gemini_chats_not_found": "未找到 Gemini CLI 会话记录",
            "mcode_db_not_found": "未找到 MiniMax Code 运行数据库",
            "mcode_db_read_failed": "MiniMax Code 数据库读取失败",
            "unsupported_mcode_schema": "MiniMax Code 数据库结构不兼容",
            "agy_conversations_not_found": "未找到 Antigravity 会话记录",
            "antigravity_language_server_not_running": "Antigravity 未运行，额度暂不可读",
            "antigravity_quota_unreadable": "额度返回格式无法识别",
            "antigravity_quota_api_error": "本地额度服务读取失败",
            "dsh_sessions_not_found": "未找到 DeepSeek Harness 会话记录（本机未使用过 dsh）",
            "kimi_desktop_sessions_not_found": "未找到 Kimi 桌面端 Agent 会话记录（本机未用过 Agent 模式）",
            "zstd_unavailable": "缺少 zstd 解压能力（需要 Python 3.14+ 或安装 zstd 命令行工具）",
            "design_opencode_db_not_found": "未找到 MiniMax Design 本机 token 账本（本机未安装或未运行过 Design）",
            "design_opencode_db_read_failed": "MiniMax Design token 账本读取失败",
            "unsupported_design_opencode_schema": "MiniMax Design token 账本结构不兼容",
            "design_opencode_reference_unreadable": "无法读取 OpenCode 对照库，为避免重复计算已暂停 Design token 统计",
            "reset_forecast_sources_unavailable": "三家追踪站都没抓到，且不显示旧值",
            "unsupported_forecast_contract": "追踪站改了字段格式，此项暂停",
            "forecast_object_not_found": "追踪站页面结构变了，没找到预测数据",
            "unexpected_forecast_shape": "追踪站返回的内容读不懂",
            "forecast_source_stale": "该站更新时间太久，已从合成中剔除",
            "no_machine_readable_reset_time": "公告只说会重置、没给可机读的时间",
            "unsupported_history_contract": "追踪站时间线改了字段格式，历史暂不更新",
            "unsupported_news_contract": "新闻源改了字段格式，此项暂停",
            "unexpected_news_shape": "新闻源返回的内容读不懂",
            "unexpected_history_shape": "追踪站时间线返回的内容读不懂",
            "not_read_yet": "还没读到",
            "claude_reset_cards_need_web_session": "Claude Code 登录读不到重置卡，需 claude.ai 网页登录或 Claude 桌面端会话",
            "claude_reset_cards_not_returned": "Claude 没有返回重置卡信息（可能当前没有可用的重置）",
            "claude_reset_cards_param_rejected": "Claude 不再接受重置卡查询参数，只显示额度",
            "unsupported_claude_reset_contract": "Claude 重置卡返回格式暂未支持，额度不受影响",
            "adapter_not_implemented": "尚无适配器",
            "unexpected_source_error": "未知错误",
        ]
        if let known = map[code] { return known }
        // Third-party sites answer with plain HTTP errors (a 502 from a dead tracker is common).
        if code.hasPrefix("http_"), Int(code.dropFirst(5)) != nil { return "服务器返回 HTTP \(code.dropFirst(5))" }
        return code
    }

    static func bucketLabel(_ q: JSON) -> String {
        // Account quota rows (Antigravity) carry a model group; the window
        // label stays the same vocabulary every other card uses.
        if let group = q["group"].string, !group.isEmpty {
            return "\(group) · \(windowLabel(q))"
        }
        // Named windows that share a length (Claude's weekly model windows).
        let named = ["seven_day_opus": "7 天 Opus", "seven_day_sonnet": "7 天 Sonnet", "monthly": "每月", "mcp": "MCP 调用（月）",
                     "seven_day_oauth_apps": "7 天 OAuth 应用"]
        if let b = q["bucket"].string, let n = named[b] { return n }
        if let minutes = q["window_minutes"].double { return Fmt.window(minutes: minutes) }
        // Same window, same words across providers ("1 周" reads as "7 天").
        if let m = windowMinutes(q), q["window"]["unit"].string != nil || q["window_minutes"].double != nil,
           m.truncatingRemainder(dividingBy: 60) == 0 { return Fmt.window(minutes: m) }
        if let d = q["window"]["duration"].double, let u = q["window"]["unit"].string {
            let unit = ["second": "秒", "minute": "分钟", "hour": "小时", "day": "天", "week": "周", "month": "个月"][u] ?? u
            return "\(Fmt.trim(d)) \(unit)"
        }
        let names = ["limit5h": "5 小时", "limit7d": "7 天", "monthTotal": "本月总量", "monthCode": "本月编程",
                     "stepPlanCredits": "STEP 积分",
                     "5h": "5 小时", "week": "每周", "userQuota": "套餐额度", "addOnQuota": "加购额度",
                     "orgResourcePackage": "组织资源包", "totalQuota": "总额度", "sharedQuota": "共享额度", "credits": "积分", "primary": "主窗口", "secondary": "次窗口",
                     "tertiary": "第三窗口", "summary": "汇总",
                     "monthly_quota": "月度额度", "doubao_quota": "豆包额度"]
        let b = q["bucket"].string ?? ""
        return names[b] ?? (b.isEmpty ? "额度" : b)
    }

    /// The window part of a quota label ("5 小时", "7 天"), for grouped rows.
    static func windowLabel(_ q: JSON) -> String {
        if let minutes = q["window_minutes"].double { return Fmt.window(minutes: minutes) }
        if let d = q["window"]["duration"].double, let u = q["window"]["unit"].string {
            let unit = ["second": "秒", "minute": "分钟", "hour": "小时", "day": "天", "week": "周", "month": "个月"][u] ?? u
            return "\(Fmt.trim(d)) \(unit)"
        }
        let names = ["limit5h": "5 小时", "limit7d": "7 天", "monthTotal": "本月总量", "monthCode": "本月编程",
                     "stepPlanCredits": "STEP 积分",
                     "5h": "5 小时", "week": "每周", "userQuota": "套餐额度", "addOnQuota": "加购额度",
                     "orgResourcePackage": "组织资源包", "totalQuota": "总额度", "sharedQuota": "共享额度", "credits": "积分", "primary": "主窗口", "secondary": "次窗口",
                     "tertiary": "第三窗口", "summary": "汇总"]
        let b = q["bucket"].string ?? ""
        return names[b] ?? (b.isEmpty ? "额度" : b)
    }

    /// Window length in minutes, when the provider says or the bucket name implies it.
    static func windowMinutes(_ q: JSON) -> Double? {
        if let m = q["window_minutes"].double { return m }
        if let d = q["window"]["duration"].double, let u = q["window"]["unit"].string,
           let per = ["minute": 1.0, "hour": 60, "day": 1440, "week": 10080][u] { return d * per }
        return ["limit5h": 300, "5h": 300, "limit7d": 10080, "week": 10080][q["bucket"].string ?? ""]
    }

    /// Short windows first, so every card reads 5 小时 → 7 天 → 月度.
    static func sortedQuotas(_ rows: [JSON]) -> [JSON] {
        rows.enumerated().sorted { a, b in
            let x = windowMinutes(a.element) ?? .infinity, y = windowMinutes(b.element) ?? .infinity
            return x != y ? x < y : a.offset < b.offset
        }.map(\.element)
    }

    static func unitLabel(_ unit: String?) -> String {
        switch unit {
        case "provider_credits", "dreamina_credits", "credits", "credit": return "积分"
        case "minimax_design_media_credits": return "媒体积分"
        case "workbuddy_credits", "trae_credits", "qoder_credits": return "积分"
        case "stepfun_credits": return "积分"
        case "doubao_points": return "点"
        case "zcode_credits": return "额度"
        case "tokens": return "Token"
        case "calls": return "次"
        case "CNY": return "元"
        case "USD": return "美元"
        case nil: return ""
        default: return unit!
        }
    }

    static func applicationID(_ raw: String) -> String {
        ["mcode": "minimax_code", "dsh": "deepseek_harness", "agy": "antigravity",
         "kimi_chat": "kimi_desktop", "codex_images": "codex"][raw] ?? raw
    }

    static func appLabel(_ app: String) -> String {
        ["claude": "Claude", "codex": "Codex", "kimi": "Kimi Code", "kimi_desktop": "Kimi 桌面端", "gemini": "Gemini", "opencode": "OpenCode",
         "mcode": "MiniMax Code", "minimax_code": "MiniMax Code", "grokbuild": "Grok Build", "pi": "Pi", "zcode": "ZCode", "workbuddy": "WorkBuddy",
         "antigravity": "Antigravity", "agy": "Antigravity",
         "dsh": "DeepSeek Harness", "deepseek_harness": "DeepSeek Harness",
         "mimo_code": "MiMo Code", "deveco": "DevECo", "kimi_legacy": "Kimi 旧 CLI",
         "doubao": "豆包", "doubao_work": "豆包工作"][app] ?? app
    }

    /// Model id for display: the readers prefix the vendor's id with their own
    /// account/provider path ("account:bigmodel-coding-plan/GLM-5.3-Flash",
    /// "kimi-code/k3"), which the vendor never prints. Only the tail is shown.
    static func modelLabel(_ raw: String) -> String {
        let tail = raw.split(separator: "/").last.map(String.init) ?? raw
        return tail.isEmpty ? raw : tail
    }

    /// Key that merges the spellings of one model inside a list: prefix
    /// removed, lowercased, "." and "-" unified — the same rule the backend's
    /// price table matches on (glm-5.3-flash vs WorkBuddy's glm-5-3-flash).
    static func modelKey(_ raw: String) -> String {
        modelLabel(raw).lowercased().replacingOccurrences(of: ".", with: "-")
    }

    static func appTint(_ app: String) -> Color {
        switch app {
        case "claude": return Color(red: 0.85, green: 0.47, blue: 0.34)
        case "codex": return brand("codex").tint
        case "gemini": return .blue
        case "opencode": return brand("opencode").tint
        case "zcode": return brand("zcode").tint
        case "workbuddy": return brand("workbuddy").tint
        case "antigravity", "agy": return brand("antigravity").tint
        case "mcode", "minimax_code": return brand("minimax_code").tint
        case "kimi": return brand("kimi").tint
        case "kimi_desktop": return brand("kimi_desktop").tint
        case "dsh", "deepseek_harness": return brand("deepseek_harness").tint
        case "mimo_code": return brand("mimo_code").tint
        case "deveco": return brand("deveco").tint
        case "doubao", "doubao_work": return brand("doubao").tint
        case "kimi_legacy": return brand("kimi_legacy").tint
        default: return .purple
        }
    }
}
