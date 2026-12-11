// Mega Life Launcher - protection while the game runs (PC).
//
// The folder scan (Engine.ScanCheats) only sees files. External cheats are separate programs that read /
// write the game memory or inject a DLL into gta_sa.exe. While the game runs the launcher checks, every
// 2 seconds:
//   1. known cheat / memory / debugger / injector programs (by process name and window title)
//   2. a debugger attached to gta_sa.exe
//   3. every DLL loaded in gta_sa.exe: it must come from Windows, Program Files (graphics drivers, Discord /
//      Steam / OBS / RivaTuner overlays, antivirus) or the game folder as it was when the game started.
//      A DLL from anywhere else (Desktop, Downloads, Temp...) or a new file dropped in the game folder is an
//      injected cheat.
// On a hit the game is closed, the reason is shown to the player and written to %APPDATA%\MegaLifeLauncher\guard.log.
// Closing the launcher closes the game too. Nothing here sends data anywhere.
// Written for the C# 5 compiler (see build.bat).
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;

namespace MegaLife
{
    static class GameGuard
    {
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool CheckRemoteDebuggerPresent(IntPtr hProcess, ref bool isDebuggerPresent);

        // exact process names (without .exe, lower case)
        static readonly string[] ToolNames = {
            "cheatengine", "cheatengine-i386", "cheatengine-x86_64", "cheatengine-x86_64-sse4-avx2",
            "artmoney", "artmoneypro", "artmoneyse", "x32dbg", "x64dbg", "x96dbg", "ollydbg", "immunitydebugger",
            "idaq", "idaq64", "ida", "ida64", "windbg", "processhacker", "systeminformer", "reclass", "reclass.net",
            "reclassex", "scylla", "scylla_x86", "scylla_x64", "xenos", "xenos64", "extreme injector v3",
            "extremeinjector", "ghinjector", "gh injector", "winject", "remotedll", "dllinjector", "injector",
            "wemod", "fling", "sobeit", "s0beit", "samphack", "samp_hack", "squalr", "pince", "memoryhacker",
            "gameguardian", "tsearch", "l_spy"
        };
        // words in a process name or window title that only cheat tools use
        static readonly string[] ToolWords = {
            "cheat engine", "cheatengine", "artmoney", "injector", "s0beit", "sobeit", "aimbot", "wallhack",
            "memory editor", "dll inject", "samp hack", "sampfuncs"
        };
        // window titles of these follow web pages / chats ("cheat engine tutorial" in a browser tab is no cheat)
        static readonly string[] TitleSkip = {
            "chrome", "msedge", "firefox", "opera", "opera_gx", "brave", "vivaldi", "iexplore", "discord",
            "telegram", "whatsapp", "explorer", "notepad", "code", "spotify", "obs64", "obs32"
        };

        static volatile int s_pid;
        public static bool Running { get { return s_pid != 0; } }

        static string Clean(string s)
        {
            return (s ?? "").Trim().ToLowerInvariant();
        }

        // Name of a cheat tool that is open on this PC, or null. Used before PLAY and while playing.
        public static string FindTool()
        {
            Process[] all;
            try { all = Process.GetProcesses(); }
            catch { return null; }
            foreach (Process p in all)
            {
                try
                {
                    string name = Clean(p.ProcessName);
                    if (Array.IndexOf(ToolNames, name) >= 0) return p.ProcessName;
                    foreach (string w in ToolWords) if (name.Contains(w.Replace(" ", ""))) return p.ProcessName;
                    string title = "";
                    try { title = Clean(p.MainWindowTitle); }
                    catch { }
                    if (title.Length > 0 && Array.IndexOf(TitleSkip, name) < 0)
                        foreach (string w in ToolWords) if (title.Contains(w)) return p.ProcessName + " (" + p.MainWindowTitle + ")";
                }
                catch { }
                finally { p.Dispose(); }
            }
            return null;
        }

        static List<string> AllowedRoots()
        {
            var roots = new List<string>();
            Action<string> add = delegate(string d)
            {
                if (string.IsNullOrEmpty(d)) return;
                try { roots.Add(Path.GetFullPath(d).TrimEnd('\\') + "\\"); }
                catch { }
            };
            add(Environment.GetFolderPath(Environment.SpecialFolder.Windows));
            add(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles));
            add(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86));
            add(Environment.GetEnvironmentVariable("ProgramW6432"));
            add(Environment.GetFolderPath(Environment.SpecialFolder.CommonProgramFiles));
            add(Environment.GetFolderPath(Environment.SpecialFolder.CommonProgramFilesX86));
            string pd = Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData);
            string la = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            if (!string.IsNullOrEmpty(pd))
            {
                add(Path.Combine(pd, "obs-studio-hook"));                                     // OBS game capture
                add(Path.Combine(Path.Combine(pd, "Microsoft"), "Windows Defender"));          // Defender platform DLLs
            }
            if (!string.IsNullOrEmpty(la))
            {
                add(Path.Combine(la, "Discord"));                                             // Discord overlay
                add(Path.Combine(la, "DiscordPTB"));
                add(Path.Combine(la, "DiscordCanary"));
                add(Path.Combine(la, "Overwolf"));                                            // Overwolf / Medal overlays
            }
            return roots;
        }

        static bool Under(string path, List<string> roots)
        {
            foreach (string r in roots) if (path.StartsWith(r, StringComparison.OrdinalIgnoreCase)) return true;
            return false;
        }

        // DLL / ASI files in the game folder when the game starts (the folder scan has already run).
        static HashSet<string> GameDlls(string gta)
        {
            var set = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            try
            {
                foreach (string f in Directory.GetFiles(gta, "*", SearchOption.AllDirectories))
                {
                    string e = Path.GetExtension(f).ToLowerInvariant();
                    if (e == ".dll" || e == ".asi" || e == ".exe" || e == ".sf") set.Add(Path.GetFullPath(f));
                }
            }
            catch { }
            return set;
        }

        // Call right after the game started. onHit runs on a worker thread with the reason.
        public static void Start(int pid, string gta, Action<string> onHit)
        {
            s_pid = pid;
            string root = Path.GetFullPath(gta).TrimEnd('\\') + "\\";
            HashSet<string> known = GameDlls(gta);
            List<string> roots = AllowedRoots();
            var t = new Thread(delegate() { Watch(pid, root, known, roots, onHit); });
            t.IsBackground = true;
            t.Start();
        }

        static void Watch(int pid, string root, HashSet<string> known, List<string> roots, Action<string> onHit)
        {
            Process game;
            try { game = Process.GetProcessById(pid); }
            catch { s_pid = 0; return; }
            var checkedMods = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            int tick = 0;
            try
            {
                Thread.Sleep(3000);                                  // let samp.dll / the plugins load first
                while (!game.HasExited)
                {
                    string why = null;

                    // 1. cheat tools (every 4 s: listing processes costs more)
                    if (tick % 2 == 0)
                    {
                        string tool = FindTool();
                        if (tool != null) why = "Cheat / memory tool open: " + tool;
                    }

                    // 2. debugger on the game
                    if (why == null)
                    {
                        bool dbg = false;
                        try { if (CheckRemoteDebuggerPresent(game.Handle, ref dbg) && dbg) why = "A debugger is attached to the game"; }
                        catch { }
                    }

                    // 3. DLLs inside the game
                    if (why == null)
                    {
                        try
                        {
                            game.Refresh();
                            foreach (ProcessModule m in game.Modules)
                            {
                                string path;
                                try { path = Path.GetFullPath(m.FileName); }
                                catch { continue; }
                                if (!checkedMods.Add(path)) continue;
                                if (path.StartsWith(root, StringComparison.OrdinalIgnoreCase))
                                {
                                    if (!known.Contains(path)) { why = "Unknown file loaded into the game: " + path.Substring(root.Length); break; }
                                    continue;
                                }
                                if (Under(path, roots)) continue;
                                why = "DLL injected into the game: " + path;
                                break;
                            }
                        }
                        catch (Win32Exception) { }                    // the game runs as administrator: modules not readable
                        catch (InvalidOperationException) { }        // the game has just exited
                    }

                    if (why != null)
                    {
                        Util.LogFile("GUARD: " + why);
                        try { File.AppendAllText(Path.Combine(Config.DataDir, "guard.log"), DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "  " + why + Environment.NewLine); }
                        catch { }
                        try { if (!game.HasExited) game.Kill(); }
                        catch { }
                        onHit(why);
                        break;
                    }
                    tick++;
                    Thread.Sleep(2000);
                }
            }
            catch { }
            finally
            {
                s_pid = 0;
                game.Dispose();
            }
        }

        // The launcher is closing: the game it started closes too (the protection would stop otherwise).
        public static void StopGame()
        {
            int pid = s_pid;
            if (pid == 0) return;
            try
            {
                using (Process p = Process.GetProcessById(pid)) if (!p.HasExited) p.Kill();
            }
            catch { }
            s_pid = 0;
        }
    }
}
