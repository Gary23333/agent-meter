using System.Diagnostics;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace AgentMeter.Windows;

internal sealed partial class MeterWindow
{
    readonly BackendProcess backendProcess = new();
    readonly SemaphoreSlim backendGate = new(1, 1);
    BackendClient? backendClient;
    BackendEndpoint? backendEndpoint;
    bool minimaxProfilesInvalid;

    internal (string Url, string Token)? LocalSyncApi => backendEndpoint is null
        ? null
        : (backendEndpoint.BaseUri.ToString().TrimEnd('/'), backendEndpoint.Token);

    /// <summary>让共享后端按它自己的快照/归档/奖励账本生成待上传的脱敏同步载荷。</summary>
    internal async Task<string?> BuildSyncPayloadAsync(string device, JsonNode? settings, CancellationToken cancellation)
    {
        if (demo) return null;
        try
        {
            var client = await EnsureBackendAsync(cancellation);
            var body = new JsonObject
            {
                ["device"] = device,
                ["settings"] = settings?.DeepClone() ?? new JsonObject(),
                ["name"] = Environment.MachineName,
                ["app_version"] = "0.1.0-windows"
            };
            return await client.PostJsonAsync("/v1/sync/payload", body.ToJsonString(), cancellation, 120);
        }
        catch (Exception ex) when (!cancellation.IsCancellationRequested &&
            ex is IOException or InvalidOperationException or BackendException or TimeoutException or
            System.Net.Http.HttpRequestException or OperationCanceledException or JsonException or System.ComponentModel.Win32Exception)
        { return null; }
    }

    async Task PushPetPreferencesAsync(BackendClient client, CancellationToken cancellation)
    {
        try
        {
            var alertSettings = AlertPreferences.LoadSettings(AccountPreferences.DefaultDirectory);
            int threshold = alertSettings.Threshold is 10 or 20 or 30 ? alertSettings.Threshold : 20;
            var body = new JsonObject
            {
                ["low_quota_threshold"] = threshold,
                ["alerts"] = alertSettings.Enabled
            };
            await client.PutJsonAsync("/v1/pet/preferences", body.ToJsonString(), cancellation, 10);
        }
        catch (Exception ex) when (!cancellation.IsCancellationRequested &&
            ex is InvalidDataException or IOException or UnauthorizedAccessException or System.Security.SecurityException or
            BackendException or InvalidOperationException or OperationCanceledException) { }
    }

    /// <summary>通过共享后端的 /v1/prices 读取并保存自定义美元价格（不再直接写 prices.json）。</summary>
    internal async Task OpenPriceEditorFromBackendAsync()
    {
        if (demo)
        {
            // 演示模式只展示示例行，不读取也不改写真实价格文件。
            var demoRows = new List<PriceRow> { new("gpt-5.3-codex", 1.25m, 0.125m, 0m, 10m) };
            using var preview = new PriceEditor(() => demoRows, _ => { });
            preview.ShowDialog(this);
            return;
        }
        BackendClient client;
        JsonObject? current;
        string? loadError = null;
        try
        {
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(shutdown.Token);
            timeout.CancelAfter(TimeSpan.FromSeconds(20));
            client = await EnsureBackendAsync(timeout.Token);
            current = JsonNode.Parse(await client.GetAsync("/v1/prices/USD", timeout.Token, 15)) as JsonObject;
            if (current?["models"] is not JsonObject)
            {
                loadError = "价格表接口返回的数据无法识别。";
                current = null;
            }
        }
        catch (Exception ex) when (ex is IOException or InvalidOperationException or JsonException or BackendException or
            TimeoutException or System.Net.Http.HttpRequestException or OperationCanceledException or System.ComponentModel.Win32Exception)
        {
            MessageBox.Show(this, "无法读取价格表：" + (ex is BackendException backend ? "后端返回 " + backend.StatusCode :
                ex is TimeoutException ? "读取超时" : "本机后端暂不可用"), "自定义模型价格", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            return;
        }
        var rows = new List<PriceRow>();
        if (current is not null)
        {
            var userPatterns = new HashSet<string>(StringComparer.Ordinal);
            if (current["user_patterns"] is JsonArray list)
                foreach (var item in list)
                    if (item is JsonValue value && value.TryGetValue<string>(out var pattern)) userPatterns.Add(pattern);
            if (current["models"] is JsonObject models)
                foreach (var pair in models)
                {
                    if (!userPatterns.Contains(pair.Key) || pair.Value is not JsonObject row) continue;
                    decimal Number(string key) => row[key] is JsonValue value && value.TryGetValue<decimal>(out var parsed) ? parsed : 0m;
                    rows.Add(new PriceRow(pair.Key, Number("input"), Number("cache_read"), Number("cache_write"), Number("output")));
                }
        }
        List<PriceRow>? saved = null;
        using (var editor = new PriceEditor(
            () => loadError is not null ? throw new InvalidDataException(loadError) : rows,
            list => saved = list.ToList()))
        {
            if (editor.ShowDialog(this) != DialogResult.OK || saved is null) return;
        }
        try
        {
            var modelsOut = new JsonObject();
            foreach (var row in saved)
                modelsOut[row.Model.Trim()] = new JsonObject
                {
                    ["input"] = JsonValue.Create(row.Input), ["cache_read"] = JsonValue.Create(row.CacheRead),
                    ["cache_write"] = JsonValue.Create(row.CacheWrite), ["output"] = JsonValue.Create(row.Output)
                };
            static JsonObject CloneObject(JsonNode? node) => node is JsonObject obj ? (JsonObject)obj.DeepClone() : new JsonObject();
            var body = new JsonObject
            {
                ["currency"] = "USD",
                ["models"] = modelsOut,
                ["aliases"] = CloneObject(current?["aliases"]),
                ["peak_multipliers"] = CloneObject(current?["peak_multipliers"])
            };
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(shutdown.Token);
            timeout.CancelAfter(TimeSpan.FromSeconds(20));
            await client.PutJsonAsync("/v1/prices", body.ToJsonString(), timeout.Token, 15);
            await RefreshData();
        }
        catch (Exception ex) when (!shutdown.IsCancellationRequested &&
            ex is IOException or InvalidOperationException or BackendException or TimeoutException or
            System.Net.Http.HttpRequestException or OperationCanceledException)
        {
            MessageBox.Show(this, "价格未保存：" + (ex is BackendException backend ? "后端返回 " + backend.StatusCode :
                ex is TimeoutException ? "写入超时" : "本机后端暂不可用"), "价格未保存", MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
    }

    async Task PushBudgetSettingsAsync(BackendClient client, CancellationToken cancellation)
    {
        try
        {
            var settings = BudgetPreferences.Load(AccountPreferences.DefaultDirectory);
            var body = new JsonObject
            {
                ["daily_cny"] = settings.Daily?.ToString(System.Globalization.CultureInfo.InvariantCulture),
                ["weekly_cny"] = settings.Weekly?.ToString(System.Globalization.CultureInfo.InvariantCulture),
                ["anomaly_multiplier"] = settings.Multiplier.ToString(System.Globalization.CultureInfo.InvariantCulture)
            };
            await client.PutJsonAsync("/v1/budget", body.ToJsonString(), cancellation, 10);
        }
        catch (Exception ex) when (!cancellation.IsCancellationRequested &&
            ex is InvalidDataException or IOException or UnauthorizedAccessException or System.Security.SecurityException or
            BackendException or InvalidOperationException or OperationCanceledException)
        { }
    }

    static JsonArray StringArray(IEnumerable<string> items)
    {
        var array = new JsonArray();
        foreach (string item in items) array.Add(item);
        return array;
    }

    async Task<BackendClient> EnsureBackendAsync(CancellationToken cancellation)
    {
        await backendGate.WaitAsync(cancellation);
        try
        {
            if (backendClient is not null && backendProcess.IsRunning) return backendClient;
            backendClient?.Dispose();
            backendClient = null;
            var endpoint = await backendProcess.StartAsync(AccountPreferences.DefaultDirectory, cancellation);
            backendEndpoint = endpoint;
            backendClient = new BackendClient(endpoint.BaseUri, endpoint.Token);
            return backendClient;
        }
        finally { backendGate.Release(); }
    }

    static JsonObject? SessionObject(string input)
    {
        try
        {
            using var document = JsonDocument.Parse(input);
            if (!document.RootElement.TryGetProperty("session", out var session) ||
                session.ValueKind != JsonValueKind.Object) return null;
            var node = JsonNode.Parse(session.GetRawText()) as JsonObject;
            if (node is null) return null;
            // The shared API rejects null/empty session values (e.g. TRAE's optional device_id).
            foreach (string key in node.Select(pair => pair.Key).ToList())
            {
                JsonNode? value = node[key];
                if (value is null || (value is JsonValue text && text.TryGetValue<string>(out var raw) && raw.Length == 0))
                    node.Remove(key);
            }
            return node;
        }
        catch (JsonException) { return null; }
    }

    async Task PushBackendConnectionsAsync(BackendClient client, CancellationToken cancellation)
    {
        using var sessionTimeout = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        sessionTimeout.CancelAfter(TimeSpan.FromSeconds(45));
        var readToken = sessionTimeout.Token;
        var sessions = new JsonObject();
        async Task TrySession(string provider, Func<CancellationToken, Task<string>> read)
        {
            try
            {
                cancellation.ThrowIfCancellationRequested();
                var session = SessionObject(await read(readToken));
                if (session is not null) sessions[provider] = session;
            }
            catch (Microsoft.Web.WebView2.Core.WebView2RuntimeNotFoundException) { }
            catch (OperationCanceledException) when (!cancellation.IsCancellationRequested) { }
            catch (Exception ex) when (!cancellation.IsCancellationRequested && WebViewSafety.IsIsolationFailure(ex)) { }
            catch (Exception ex) when (!cancellation.IsCancellationRequested &&
                ex is System.Runtime.InteropServices.COMException or InvalidOperationException or IOException or
                UnauthorizedAccessException or System.Security.SecurityException or System.ComponentModel.Win32Exception)
            { }
        }

        if (preferences.WorkBuddy) await TrySession("workbuddy", token => workBuddyBrowser.SessionInputAsync(token));
        if (preferences.MiMo) await TrySession("mimo", token => mimoBrowser.SessionInputAsync(token));
        if (preferences.Qoder) await TrySession("qoder", token => qoderBrowser.SessionInputAsync(token));
        if (preferences.Trae) await TrySession("trae_cn", token => traeBrowser.SessionInputAsync(token));

        if (preferences.DeepSeek)
        {
            string? key = DeepSeekKeyStore.Read();
            if (key is not null) sessions["deepseek_api"] = new JsonObject { ["api_key"] = key };
        }
        if (preferences.ZCode)
        {
            string? key = ZCodeKeyStore.Read();
            if (key is not null) sessions["zcode"] = new JsonObject { ["api_key"] = key };
        }
        if (preferences.Volcengine)
        {
            VolcengineKeys? keys = VolcengineKeyStore.Read();
            if (keys is not null)
                sessions["volcengine"] = new JsonObject
                {
                    ["access_key_id"] = keys.access_key_id, ["secret_access_key"] = keys.secret_access_key
                };
        }
        minimaxProfilesInvalid = false;
        if (preferences.MiniMax)
        {
            try
            {
                var profiles = MiniMaxProfiles.Load(AccountPreferences.DefaultDirectory);
                var vault = new WindowsMiniMaxVault();
                var accounts = new JsonArray();
                foreach (var profile in profiles)
                {
                    string? key = null;
                    try { key = vault.Read(profile.Id); }
                    catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or InvalidDataException or IOException or UnauthorizedAccessException or System.Security.SecurityException) { key = null; }
                    bool valid = key is { Length: > 0 and <= 1280 } && !key.Any(char.IsControl);
                    var account = new JsonObject { ["label"] = profile.Label, ["region"] = profile.Region };
                    if (valid) account["api_key"] = key;
                    else account["credential_missing"] = "1";
                    accounts.Add(account);
                }
                if (accounts.Count > 0) sessions["minimax_code"] = accounts;
            }
            catch (Exception ex) when (ex is InvalidDataException or IOException or UnauthorizedAccessException or System.Security.SecurityException or JsonException)
            { minimaxProfilesInvalid = true; }
        }
        await client.PutJsonAsync("/v1/web-sessions", sessions.ToJsonString(), cancellation, 15);
    }

    async Task PushBackendPreferencesAsync(BackendClient client, CancellationToken cancellation)
    {
        var disabledAccounts = new List<string>();
        if (!preferences.Codex) disabledAccounts.Add("codex");
        if (!preferences.Kimi) disabledAccounts.Add("kimi");
        if (!preferences.Claude) disabledAccounts.Add("claude");
        if (!preferences.MiniMax) disabledAccounts.Add("minimax_code");
        if (!preferences.DeepSeek) disabledAccounts.Add("deepseek_api");
        if (!preferences.WorkBuddy) disabledAccounts.Add("workbuddy");
        if (!preferences.ZCode) disabledAccounts.Add("zcode");
        if (!preferences.Volcengine) disabledAccounts.Add("volcengine");
        if (!preferences.MiMo) disabledAccounts.Add("mimo");
        if (!preferences.Qoder) disabledAccounts.Add("qoder");
        if (!preferences.Trae) disabledAccounts.Add("trae_cn");
        var disabledSources = new List<string>();
        if (!forecastEnabled)
        {
            disabledSources.Add("reset_forecast");
            disabledSources.Add("reset_news");
        }
        var statusPreferences = StatusPreferences.Load(AccountPreferences.DefaultDirectory);
        var body = new JsonObject
        {
            ["disabled_sources"] = StringArray(disabledSources),
            ["low_resource_mode"] = statusPreferences.LowResourceMode,
            ["skip_ledgers_low_resource"] = StringArray(statusPreferences.SkipLedgers),
            ["disabled_accounts"] = StringArray(disabledAccounts)
        };
        await client.PutJsonAsync("/v1/preferences", body.ToJsonString(), cancellation, 10);
    }

    async Task<string?> FetchSharedCachedAsync(BackendClient client, CancellationToken cancellation)
    {
        try { return await client.GetAsync("/v1/snapshot/cached", cancellation, 30); }
        catch (BackendException ex) when (ex.StatusCode == 404) { return null; }
    }

    Task<string> FetchSharedSnapshotAsync(BackendClient client, CancellationToken cancellation) =>
        cancellation.IsCancellationRequested
            ? Task.FromCanceled<string>(cancellation)
            : client.PostAsync("/v1/refresh", cancellation, 600);

    static string? SyncStorePath()
    {
        string? local = Environment.GetEnvironmentVariable("LOCALAPPDATA");
        string directory = !string.IsNullOrWhiteSpace(local) && Path.IsPathRooted(local)
            ? Path.Combine(local, "AgentMeter")
            : AccountPreferences.DefaultDirectory;
        string path = Path.Combine(directory, "sync.json");
        return File.Exists(path) ? path : null;
    }

    async Task<string> TryGetTextAsync(BackendClient client, string path, CancellationToken cancellation, int timeoutSeconds)
    {
        try { return await client.GetAsync(path, cancellation, timeoutSeconds); }
        catch (Exception ex) when (!cancellation.IsCancellationRequested &&
            ex is IOException or TimeoutException or BackendException or System.Net.Http.HttpRequestException or JsonException)
        { return ""; }
    }

    /// <summary>读取共享后端的配套只读投影，并把 schema 6 快照整理成页面显示模型。</summary>
    async Task<JsonObject> ProjectSharedSnapshotAsync(BackendClient client, string snapshotJson,
        string? budgetJson, CancellationToken cancellation)
    {
        var priceTask = TryGetTextAsync(client, "/v1/prices/USD", cancellation, 20);
        var activityTask = TryGetTextAsync(client, "/v1/activity", cancellation, 45);
        var syncTask = TryGetTextAsync(client, "/v1/sync/history", cancellation, 25);
        await Task.WhenAll(priceTask, activityTask, syncTask);
        cancellation.ThrowIfCancellationRequested();
        static string? Optional(string value) => value.Length == 0 ? null : value;
        return SharedSnapshotProjection.Build(snapshotJson, Optional(priceTask.Result), Optional(activityTask.Result),
            budgetJson, Optional(syncTask.Result), DateTimeOffset.UtcNow.ToUnixTimeSeconds(), SyncStorePath() is not null);
    }

    void ApplyProjectedSnapshot(string json)
    {
        var root = JsonNode.Parse(json) as JsonObject ?? throw new JsonException("snapshot_invalid");
        ApplyAccountPreferences(root);
        if (minimaxProfilesInvalid)
            root["other_accounts"]!["MiniMax Code"] = new JsonObject
            { ["status"] = "error", ["reason"] = "minimax_profiles_invalid" };
        if (!demo) BudgetState.Apply(root, AccountPreferences.DefaultDirectory);
        using var document = JsonDocument.Parse(root.ToJsonString());
        Render(document.RootElement);
        NotifyLowQuota(document.RootElement);
        if (!demo && BudgetTriggered is not null)
        {
            try
            {
                var alerts = BudgetAlerts.TakePending(GetValue(document.RootElement, "budget"),
                    AccountPreferences.DefaultDirectory, DateTimeOffset.UtcNow);
                if (alerts.Count > 0) BudgetTriggered.Invoke(alerts);
            }
            catch (Exception ex) when (ex is InvalidDataException or IOException or UnauthorizedAccessException or System.Security.SecurityException) { }
        }
        if (!demo && view == View.Credits) _ = RefreshCreditTokensAsync();
    }

    void DisposeBackend()
    {
        backendClient?.Dispose();
        backendClient = null;
        backendEndpoint = null;
        backendProcess.Dispose();
    }
}
