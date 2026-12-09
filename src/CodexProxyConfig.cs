using System;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

namespace AIProxyTray
{
    internal static class CodexProxyConfig
    {
        private const string PreviousProductName = "Harness Proxy Manager";
        private const string Begin = "# >>> " + AppConstants.ProductName + ": Codex proxy >>>";
        private const string End = "# <<< " + AppConstants.ProductName + ": Codex proxy <<<";
        private static readonly UTF8Encoding Utf8 = new UTF8Encoding(false, true);
        private static readonly Regex ManagedBlock = new Regex(
            @"(?:\r?\n|\A)# >>> (?<product>" + Regex.Escape(AppConstants.ProductName) + "|" +
            Regex.Escape(PreviousProductName) + @"): Codex proxy >>>\r?\n" +
            @"HTTP_PROXY=(?<proxy>[^\r\n]*)\r?\nHTTPS_PROXY=[^\r\n]*\r?\n" +
            @"ALL_PROXY=[^\r\n]*\r?\nNO_PROXY=[^\r\n]*\r?\n" +
            @"# <<< \k<product>: Codex proxy <<<(?:\r?\n|\z)", RegexOptions.CultureInvariant);

        private static string EnvPath()
        {
            string home = Environment.GetEnvironmentVariable("CODEX_HOME");
            if (string.IsNullOrEmpty(home))
                home = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".codex");
            else if (!Directory.Exists(home))
                throw new DirectoryNotFoundException("CODEX_HOME 指向的目录不存在或不可访问。");
            return Path.GetFullPath(Path.Combine(home, ".env"));
        }

        public static string GetManagedProxy()
        {
            try
            {
                string path = EnvPath();
                if (!File.Exists(path)) return null;
                Match match = ManagedBlock.Match(Utf8.GetString(File.ReadAllBytes(path)));
                return match.Success ? match.Groups["proxy"].Value : null;
            }
            catch (IOException) { return null; }
            catch (UnauthorizedAccessException) { return null; }
            catch (ArgumentException) { return null; }
        }

        public static bool Sync(Uri proxy)
        {
            // Codex loads assignments in order. A marked block at the end can
            // override the proxy without changing the user's existing entries.
            string url = proxy.GetLeftPart(UriPartial.Authority);
            return Update(url);
        }

        public static bool Restore()
        {
            return Update(null);
        }

        private static bool Update(string url)
        {
            string path = EnvPath();
            // Use the same mutex as the previous version during an upgrade.
            using (var gate = new Mutex(false, @"Local\HarnessProxyManager.CodexEnv"))
            {
                try
                {
                    if (!gate.WaitOne(5000))
                        throw new IOException("Codex 代理配置正在更新，请稍后重试。");
                }
                catch (AbandonedMutexException) { }

                try
                {
                    bool exists = File.Exists(path);
                    if (!exists && url == null) return false;
                    if (exists && (File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0)
                        throw new IOException("Codex 的 .env 是文件链接，无法安全替换。");

                    string original = exists ? Utf8.GetString(File.ReadAllBytes(path)) : "";
                    if (original.IndexOf('\0') >= 0)
                        throw new InvalidDataException("Codex 的 .env 必须使用 UTF-8 编码。");
                    string updated = ManagedBlock.Replace(original, delegate(Match block)
                    {
                        // Keep two user lines separate if an editor added more content
                        // after the managed block since the last launch.
                        bool joinsLines = block.Index > 0 && block.Index + block.Length < original.Length &&
                            original[block.Index - 1] != '\n';
                        if (!joinsLines) return "";
                        return block.Value.StartsWith("\r\n", StringComparison.Ordinal) ? "\r\n" : "\n";
                    });
                    if (url != null)
                    {
                        string newline = original.Contains("\r\n") || !original.Contains("\n") ? "\r\n" : "\n";
                        // The separator belongs to the managed block, so restore
                        // also preserves files without a final newline.
                        if (updated.Length != 0) updated += newline;
                        updated += string.Join(newline, new[] {
                            Begin, "HTTP_PROXY=" + url, "HTTPS_PROXY=" + url, "ALL_PROXY=" + url,
                            "NO_PROXY=\"localhost,127.0.0.1,::1,${NO_PROXY}\"", End, ""
                        });
                    }
                    if (updated == original) return false;

                    Directory.CreateDirectory(Path.GetDirectoryName(path));
                    string temporary = path + ".aiproxytray-" + Guid.NewGuid().ToString("N") + ".tmp";
                    try
                    {
                        File.WriteAllText(temporary, updated, Utf8);
                        if (exists)
                        {
                            if (Utf8.GetString(File.ReadAllBytes(path)) != original)
                                throw new IOException("Codex 的 .env 在同步期间已被修改，请重试。");
                            File.Replace(temporary, path, null);
                        }
                        else File.Move(temporary, path);
                    }
                    finally
                    {
                        if (File.Exists(temporary)) File.Delete(temporary);
                    }
                    return true;
                }
                finally { gate.ReleaseMutex(); }
            }
        }
    }
}
