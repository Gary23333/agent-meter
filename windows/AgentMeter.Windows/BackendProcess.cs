using System.Diagnostics;
using System.Text.Json;

namespace AgentMeter.Windows;

internal sealed record BackendEndpoint(Uri BaseUri, string Token, string TokenFile);

/// <summary>
/// 管理随应用启动的共享本机后端进程（AgentMeterBackend.exe serve）。
/// 使用临时端口（--port 0）避免与其它实例冲突，从启动首行读取监听地址和 token 文件。
/// </summary>
internal sealed class BackendProcess : IDisposable
{
    readonly SemaphoreSlim gate = new(1, 1);
    readonly object logGate = new();
    Process? process;
    BackendEndpoint? endpoint;
    const int MaxLogBytes = 2 * 1024 * 1024;

    public bool IsRunning => process is { HasExited: false } && endpoint is not null;
    public string? LogPath { get; private set; }

    public async Task<BackendEndpoint> StartAsync(string directory, CancellationToken cancellation)
    {
        await gate.WaitAsync(cancellation).ConfigureAwait(false);
        try
        {
            if (process is { HasExited: false } && endpoint is not null) return endpoint;
            Stop();
            string path = Path.Combine(AppContext.BaseDirectory, "backend", "AgentMeterBackend.exe");
            if (!File.Exists(path)) throw new IOException("backend_missing");
            Directory.CreateDirectory(directory);
            LogPath = Path.Combine(directory, "menubar-backend.log");
            try
            {
                if (new FileInfo(LogPath).Length > MaxLogBytes)
                {
                    string? previous = LogPath + ".1";
                    if (File.Exists(previous)) File.Delete(previous);
                    File.Move(LogPath, previous);
                }
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Security.SecurityException) { }

            var start = new ProcessStartInfo(path)
            {
                UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = directory,
                RedirectStandardOutput = true, RedirectStandardError = true,
                StandardOutputEncoding = System.Text.Encoding.UTF8,
                StandardErrorEncoding = System.Text.Encoding.UTF8
            };
            start.ArgumentList.Add("serve");
            start.ArgumentList.Add("--port");
            start.ArgumentList.Add("0");
            process = new Process { StartInfo = start };
            if (!process.Start()) throw new InvalidOperationException("backend_start_failed");
            _ = DrainAsync(process.StandardError, LogPath);
            string? line;
            using (var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellation))
            {
                timeout.CancelAfter(TimeSpan.FromSeconds(30));
                try
                {
                    line = await process.StandardOutput.ReadLineAsync(timeout.Token).ConfigureAwait(false);
                }
                catch (OperationCanceledException) when (!cancellation.IsCancellationRequested)
                {
                    throw new IOException("backend_start_timeout");
                }
            }
            if (line is null) throw new IOException("backend_start_failed");
            _ = DrainAsync(process.StandardOutput, LogPath);
            string? listening, tokenFile;
            try
            {
                using var document = JsonDocument.Parse(line);
                listening = document.RootElement.TryGetProperty("listening", out var l) ? l.GetString() : null;
                tokenFile = document.RootElement.TryGetProperty("token_file", out var t) ? t.GetString() : null;
            }
            catch (JsonException) { throw new IOException("backend_start_failed"); }
            if (string.IsNullOrEmpty(listening) || string.IsNullOrEmpty(tokenFile) ||
                !Uri.TryCreate(listening, UriKind.Absolute, out var uri))
                throw new IOException("backend_start_failed");
            string token = (await File.ReadAllTextAsync(tokenFile, cancellation).ConfigureAwait(false)).Trim();
            if (token.Length < 32) throw new IOException("backend_token_invalid");
            endpoint = new BackendEndpoint(uri, token, tokenFile);
            return endpoint;
        }
        catch
        {
            Stop();
            throw;
        }
        finally
        {
            gate.Release();
        }
    }

    async Task DrainAsync(StreamReader reader, string logPath)
    {
        try
        {
            while (await reader.ReadLineAsync().ConfigureAwait(false) is { } line)
                AppendLog(logPath, line);
        }
        catch (Exception ex) when (ex is IOException or ObjectDisposedException or InvalidOperationException) { }
    }

    void AppendLog(string logPath, string line)
    {
        lock (logGate)
        {
            try
            {
                string entry = $"{DateTime.Now:HH:mm:ss} {line}{Environment.NewLine}";
                using var stream = new FileStream(logPath, FileMode.Append, FileAccess.Write, FileShare.ReadWrite);
                byte[] bytes = System.Text.Encoding.UTF8.GetBytes(entry);
                stream.Write(bytes, 0, bytes.Length);
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Security.SecurityException) { }
        }
    }

    void Stop()
    {
        endpoint = null;
        if (process is null) return;
        try
        {
            if (!process.HasExited) process.Kill(entireProcessTree: true);
            process.WaitForExit(3000);
        }
        catch (Exception ex) when (ex is InvalidOperationException or System.ComponentModel.Win32Exception or NotSupportedException) { }
        process.Dispose();
        process = null;
    }

    public void Dispose()
    {
        Stop();
        gate.Dispose();
    }
}
