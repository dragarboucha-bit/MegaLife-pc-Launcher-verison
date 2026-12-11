// Mega Life Launcher - optional Windows Defender exclusion for the game folder.
//
// SA-MP plugins load into gta_sa.exe, so Windows Defender sometimes deletes samp.dll, the .asi plugins or
// the launcher by mistake (false positive). With the player's permission the launcher adds ONLY the GTA
// folder and the launcher folder to the Defender exclusions, using the official Windows command
// (Add-MpPreference). Nothing is hidden: the player sees the question, the two folders, and the Windows
// administrator prompt, and can say no. Defender keeps protecting the rest of the PC.
//
// The question is asked once per game folder (settings.cfg "defender="). Written for the C# 5 compiler.
using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Windows.Forms;

namespace MegaLife
{
    static class DefenderExclusion
    {
        // Folders that must never be excluded as a whole: a drive root, Windows, Program Files, the user profile.
        static bool TooBroad(string dir)
        {
            try
            {
                string full = Path.GetFullPath(dir).TrimEnd('\\', '/');
                if (full.Length <= 3) return true;                                    // "C:" / "C:\"
                string[] roots = {
                    Environment.GetFolderPath(Environment.SpecialFolder.Windows),
                    Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
                    Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86),
                    Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
                    Environment.GetFolderPath(Environment.SpecialFolder.Desktop),
                    Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments),
                    Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads")
                };
                foreach (string r in roots)
                {
                    if (string.IsNullOrEmpty(r)) continue;
                    if (string.Equals(full, r.TrimEnd('\\', '/'), StringComparison.OrdinalIgnoreCase)) return true;
                }
                return false;
            }
            catch { return true; }
        }

        static string PsQuote(string s)
        {
            return "'" + s.Replace("'", "''") + "'";
        }

        // Asks once for the current game folder. Returns a line for the launcher log, or null when nothing was asked.
        public static string OfferOnce(IWin32Window owner)
        {
            string gta = Config.GtaPath;
            if (string.IsNullOrEmpty(gta) || !Directory.Exists(gta)) return null;
            if (string.Equals(Config.DefenderDone, gta, StringComparison.OrdinalIgnoreCase)) return null;
            if (string.Equals(Config.DefenderDone, "no:" + gta, StringComparison.OrdinalIgnoreCase)) return null;
            return Offer(owner);
        }

        // Shows the question and, if the player agrees, adds the exclusions. Also usable from a menu/button.
        public static string Offer(IWin32Window owner)
        {
            string gta = Config.GtaPath;
            string launcher = Config.ExeDir.TrimEnd('\\', '/');
            if (string.IsNullOrEmpty(gta) || !Directory.Exists(gta)) return null;

            bool gtaOk = !TooBroad(gta);
            bool launcherOk = !TooBroad(launcher) && !string.Equals(Path.GetFullPath(launcher).TrimEnd('\\'), Path.GetFullPath(gta).TrimEnd('\\'), StringComparison.OrdinalIgnoreCase);
            if (!gtaOk && !launcherOk)
            {
                Remember("no:" + gta);
                return "Defender exclusion: not offered (the game folder is a system folder or a drive root).";
            }

            string list = (gtaOk ? "  - " + gta + "\n" : "") + (launcherOk ? "  - " + launcher + "\n" : "");
            DialogResult answer = MessageBox.Show(owner,
                "Windows Defender sometimes deletes SA-MP files by mistake (samp.dll, the .asi plugins or the launcher), " +
                "because game plugins load into gta_sa.exe.\n\n" +
                "Do you want the launcher to add these folders to the Windows Defender exclusions?\n\n" + list + "\n" +
                "Only these folders: Defender keeps protecting the rest of your PC.\n" +
                "Windows will ask for administrator permission. You can remove the exclusion any time in " +
                "Windows Security > Virus & threat protection > Exclusions.",
                Config.AppName + " - Windows Defender", MessageBoxButtons.YesNo, MessageBoxIcon.Question, MessageBoxDefaultButton.Button2);
            if (answer != DialogResult.Yes)
            {
                Remember("no:" + gta);
                return "Defender exclusion: declined by the player.";
            }

            string paths = (gtaOk ? PsQuote(gta) : "") + ((gtaOk && launcherOk) ? "," : "") + (launcherOk ? PsQuote(launcher) : "");
            var psi = new ProcessStartInfo("powershell.exe",
                "-NoProfile -NonInteractive -Command \"try { Add-MpPreference -ExclusionPath " + paths + " -ErrorAction Stop; exit 0 } catch { exit 2 }\"");
            psi.UseShellExecute = true;          // needed for the administrator prompt
            psi.Verb = "runas";
            psi.WindowStyle = ProcessWindowStyle.Hidden;
            try
            {
                using (Process p = Process.Start(psi))
                {
                    if (p == null) return "Defender exclusion: PowerShell did not start.";
                    if (!p.WaitForExit(30000)) return "Defender exclusion: no answer from PowerShell (timeout).";
                    if (p.ExitCode != 0)
                    {
                        MessageBox.Show(owner,
                            "Windows did not accept the exclusion (code " + p.ExitCode + ").\n\n" +
                            "If Tamper Protection or another antivirus manages Defender on this PC, add the folder yourself in " +
                            "Windows Security > Virus & threat protection > Manage settings > Exclusions.",
                            Config.AppName, MessageBoxButtons.OK, MessageBoxIcon.Warning);
                        return "Defender exclusion: failed (code " + p.ExitCode + ").";
                    }
                }
            }
            catch (Win32Exception ex)
            {
                if (ex.NativeErrorCode == 1223)                      // the player said no to the administrator prompt
                {
                    Remember("no:" + gta);
                    return "Defender exclusion: administrator permission refused.";
                }
                return "Defender exclusion: " + ex.Message;
            }
            catch (Exception ex)
            {
                return "Defender exclusion: " + ex.Message;
            }
            Remember(gta);
            return "Defender exclusion added: " + list.Replace("\n", " ").Replace("  - ", "").Trim();
        }

        static void Remember(string value)
        {
            Config.DefenderDone = value;
            Config.SaveUser();
        }
    }
}
