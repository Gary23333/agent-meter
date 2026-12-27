using System.Net.Http;
using System.Net.Http.Headers;
using System.Text;

namespace AgentMeter.Windows;

internal sealed class BackendException : Exception
{
    public int StatusCode { get; }
    public BackendException(int status, string body) : base($"backend_http_{status}")
    {
        StatusCode = status;
        Body = body;
    }
    public string Body { get; }
}

/// <summary>认证客户端：访问本机共享后端 HTTP 接口（与 macOS 使用同一契约）。</summary>
internal sealed class BackendClient : IDisposable
{
    readonly HttpClient http;
    readonly string token;

    public Uri BaseUri { get; }

    public BackendClient(Uri baseUri, string token)
    {
        BaseUri = baseUri;
        this.token = token;
        // Loopback only: never route through a system proxy and never follow redirects.
        var handler = new HttpClientHandler
        {
            UseProxy = false, UseCookies = false, AllowAutoRedirect = false, AutomaticDecompression = System.Net.DecompressionMethods.None
        };
        http = new HttpClient(handler) { BaseAddress = baseUri, Timeout = Timeout.InfiniteTimeSpan };
    }

    async Task<string> SendAsync(HttpMethod method, string path, string? json, TimeSpan timeout, CancellationToken cancellation)
    {
        using var timeoutSource = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        timeoutSource.CancelAfter(timeout);
        using var request = new HttpRequestMessage(method, path);
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
        request.Headers.Accept.ParseAdd("application/json");
        if (json is not null)
        {
            request.Content = new StringContent(json, Encoding.UTF8, "application/json");
        }
        try
        {
            using var response = await http.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, timeoutSource.Token).ConfigureAwait(false);
            string body = await response.Content.ReadAsStringAsync(timeoutSource.Token).ConfigureAwait(false);
            if (!response.IsSuccessStatusCode) throw new BackendException((int)response.StatusCode, body);
            return body;
        }
        catch (OperationCanceledException) when (!cancellation.IsCancellationRequested)
        {
            throw new TimeoutException("backend_timeout");
        }
    }

    public Task<string> GetAsync(string path, CancellationToken cancellation, int timeoutSeconds = 30) =>
        SendAsync(HttpMethod.Get, path, null, TimeSpan.FromSeconds(timeoutSeconds), cancellation);

    public Task<string> PostAsync(string path, CancellationToken cancellation, int timeoutSeconds = 30) =>
        SendAsync(HttpMethod.Post, path, null, TimeSpan.FromSeconds(timeoutSeconds), cancellation);

    public Task<string> PostJsonAsync(string path, string json, CancellationToken cancellation, int timeoutSeconds = 30) =>
        SendAsync(HttpMethod.Post, path, json, TimeSpan.FromSeconds(timeoutSeconds), cancellation);

    public Task<string> PutJsonAsync(string path, string json, CancellationToken cancellation, int timeoutSeconds = 10) =>
        SendAsync(HttpMethod.Put, path, json, TimeSpan.FromSeconds(timeoutSeconds), cancellation);

    public void Dispose() => http.Dispose();
}
