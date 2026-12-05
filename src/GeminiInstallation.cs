using System;
using System.IO;
using System.Security;
using Microsoft.Win32;

namespace ChatGPTProxyManager
{
    internal static class GeminiInstallation
    {
        public const string ExecutableName = "Gemini.exe";
        private const string LauncherName = "GeminiAppLauncher.exe";
        private const string CurrentVersionKey = @"SOFTWARE\Microsoft\Windows\CurrentVersion\";

        public static string FindExecutable()
        {
            string path = FindRegisteredExecutable();
            if (path.Length != 0) return path;

            path = FindShortcutExecutable();
            if (path.Length != 0) return path;

            foreach (Environment.SpecialFolder folder in new[] {
                Environment.SpecialFolder.LocalApplicationData,
                Environment.SpecialFolder.ProgramFiles,
                Environment.SpecialFolder.ProgramFilesX86 })
            {
                string root = Environment.GetFolderPath(folder);
                if (string.IsNullOrEmpty(root)) continue;
                path = FindInDirectory(Path.Combine(root, "Gemini"));
                if (path.Length != 0) return path;
                foreach (string parent in GetDirectories(root, "*"))
                {
                    path = FindInDirectory(Path.Combine(parent, "Gemini"));
                    if (path.Length != 0) return path;
                }
            }
            return "";
        }

        public static string ResolveExecutable(string entry)
        {
            string path = NormalizePath(entry);
            if (path.Length == 0) return "";
            if (Directory.Exists(path)) return FindInDirectory(path);

            string name = Path.GetFileName(path);
            if (!string.Equals(name, ExecutableName, StringComparison.OrdinalIgnoreCase) &&
                !string.Equals(name, LauncherName, StringComparison.OrdinalIgnoreCase) &&
                !string.Equals(name, "Update.exe", StringComparison.OrdinalIgnoreCase))
                return "";

            string directory = Path.GetDirectoryName(path);
            string executable = FindInDirectory(directory);
            Version version;
            if (executable.Length == 0 && TryGetAppVersion(directory, out version))
                executable = FindInDirectory(Path.GetDirectoryName(directory));
            return executable;
        }

        private static string FindRegisteredExecutable()
        {
            RegistryView[] views = Environment.Is64BitOperatingSystem
                ? new[] { RegistryView.Registry64, RegistryView.Registry32 }
                : new[] { RegistryView.Default };
            foreach (RegistryHive hive in new[] { RegistryHive.CurrentUser, RegistryHive.LocalMachine })
            foreach (RegistryView view in views)
            {
                try
                {
                    using (RegistryKey root = RegistryKey.OpenBaseKey(hive, view))
                    {
                        foreach (string name in new[] { ExecutableName, LauncherName })
                        using (RegistryKey appPath = root.OpenSubKey(CurrentVersionKey + @"App Paths\" + name))
                        {
                            if (appPath == null) continue;
                            string path = ResolveExecutable(appPath.GetValue(null) as string);
                            if (path.Length != 0) return path;
                        }

                        using (RegistryKey product = root.OpenSubKey(CurrentVersionKey + @"Uninstall\Gemini"))
                        {
                            if (product == null) continue;
                            string path = ResolveExecutable(product.GetValue("InstallLocation") as string);
                            if (path.Length != 0) return path;
                            path = ResolveExecutable(StripIconIndex(product.GetValue("DisplayIcon") as string));
                            if (path.Length != 0) return path;
                        }
                    }
                }
                catch (IOException) { }
                catch (UnauthorizedAccessException) { }
                catch (SecurityException) { }
            }
            return "";
        }

        private static string FindShortcutExecutable()
        {
            foreach (Environment.SpecialFolder folder in new[] {
                Environment.SpecialFolder.Programs, Environment.SpecialFolder.CommonPrograms })
            {
                string[] shortcuts;
                string root = Environment.GetFolderPath(folder);
                if (string.IsNullOrEmpty(root)) continue;
                try { shortcuts = Directory.GetFiles(root, "*Gemini*.lnk", SearchOption.AllDirectories); }
                catch (IOException) { continue; }
                catch (UnauthorizedAccessException) { continue; }

                foreach (string shortcut in shortcuts)
                {
                    string path = ResolveExecutable(ShellShortcut.Target(shortcut));
                    if (path.Length != 0) return path;
                }
            }
            return "";
        }

        private static string FindInDirectory(string directory)
        {
            if (string.IsNullOrEmpty(directory) || !Directory.Exists(directory)) return "";

            string rootExe = Path.Combine(directory, ExecutableName);
            if (File.Exists(rootExe) && Directory.Exists(Path.Combine(directory, "resources"))) return rootExe;

            // An installation can have a small launcher at its root and Electron in app-<version>.
            string newestExe = "";
            Version newestVersion = null;
            foreach (string appDirectory in GetDirectories(directory, "app-*"))
            {
                Version version;
                if (!TryGetAppVersion(appDirectory, out version)) continue;
                string executable = Path.Combine(appDirectory, ExecutableName);
                if (File.Exists(executable) && (newestVersion == null || version > newestVersion))
                {
                    newestExe = executable;
                    newestVersion = version;
                }
            }
            if (newestExe.Length != 0) return newestExe;
            return File.Exists(rootExe) ? rootExe : "";
        }

        private static string NormalizePath(string path)
        {
            if (string.IsNullOrWhiteSpace(path)) return "";
            try
            {
                path = Environment.ExpandEnvironmentVariables(path.Trim().Trim('"'));
                return Path.IsPathRooted(path) ? Path.GetFullPath(path) : "";
            }
            catch (ArgumentException) { return ""; }
            catch (NotSupportedException) { return ""; }
            catch (PathTooLongException) { return ""; }
            catch (SecurityException) { return ""; }
        }

        private static string StripIconIndex(string icon)
        {
            if (string.IsNullOrWhiteSpace(icon)) return "";
            int comma = icon.LastIndexOf(',');
            int index;
            return comma > 0 && int.TryParse(icon.Substring(comma + 1), out index)
                ? icon.Substring(0, comma) : icon;
        }

        private static string[] GetDirectories(string parent, string pattern)
        {
            try { return Directory.GetDirectories(parent, pattern); }
            catch (IOException) { return new string[0]; }
            catch (UnauthorizedAccessException) { return new string[0]; }
        }

        private static bool TryGetAppVersion(string directory, out Version version)
        {
            version = null;
            string name = Path.GetFileName(directory);
            return name != null && name.StartsWith("app-", StringComparison.OrdinalIgnoreCase) &&
                Version.TryParse(name.Substring(4), out version);
        }
    }
}
