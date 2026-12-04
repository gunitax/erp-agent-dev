# Запуск программы на отдельном невидимом рабочем столе (hidden desktop) с ожиданием завершения.
# Всё, что программа показывает, - окна пакетного конфигуратора 1С и его модальные диалоги
# (ошибки загрузки XML, вопросы) - остаётся на этом столе и никогда не появляется на рабочем
# столе пользователя. Если программа не завершилась за -TimeoutSec (обычно она стоит на
# диалоге), тексты её окон читаются и печатаются строками «DIALOG: …», после чего процесс
# снимается. То же самое происходит раньше таймаута, когда в контролируемом файле (обычно
# это /Out-лог конфигуратора) встретился текст ошибки: стоять полчаса у невидимого диалога
# незачем. Код возврата: программы - при нормальном завершении, 124 - снят по таймауту,
# 125 - снят по слову об ошибке в контролируемом файле.
#
# Использование из скриптов (без дочернего процесса и проблем с кавычками):
#   . (Join-Path $PSScriptRoot "start-hidden.ps1")
#   $r = Invoke-Hidden -Exe $OneCExe -ArgLine "DESIGNER /F $base /Out $log /UpdateDBCfg" `
#           -TimeoutSec 1800 -WatchFile $log -FailPattern '(?m)^\s*(Ошибка|Error)\b|ошибк(а|и|у|е|ой|ами|ах|ок)(?![А-ЯЁA-Z])'
#   $r.TimedOut / $r.ExitCode / $r.Dialog (строки текста окон) / $r.Lines (весь вывод)
#
# Использование из командной строки:
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\start-hidden.ps1 `
#       -Exe "C:\Program Files\1cv8\8.3.27.2074\bin\1cv8.exe" `
#       -ArgLine 'DESIGNER /F Q:\base /Out Q:\log.txt /UpdateDBCfg' -TimeoutSec 1800
# Вывод: «STARTED pid=<n> desktop=<имя>», затем «EXIT <код>» либо «TIMEOUT …» / «ERROR-TEXT …»
#        и строки «DIALOG: …».
# -ArgLine попадает в командную строку дословно: пути с пробелами заключайте в кавычки сами.
#
# Диагностика без запуска: -DumpProcessId <pid> - напечатать видимые окна и тексты уже
# работающего процесса на столах ZCodeHidden_* (ничего не закрывает).
#
# Известное ограничение платформы 8.3.27: на невидимом столе не завершается
# /CreateExtension. Расширение создаёт сама команда
#   /LoadConfigFromFiles <каталог расширения> -Extension <Имя>
# Окна на невидимом столе не перерисовываются, и любой диалог, который программа хочет
# показать, висит вечно. Конфигуратор, повисший так, блокирует старт остальных процессов
# 1cv8.exe — поэтому процессы 1С запускаются строго по одному, а в -FailPattern передаётся
# образец, который отличает сообщение об ошибке от имени объекта с тем же корнем
# (ДокументыСОшибками…): готовый — $DesignerErrorPattern в scripts\build.ps1.
# Имена параметров намеренно с префиксом Hidden: при подключении точкой (dot-sourcing) блок
# param() выполняется в области вызывающего скрипта и присваивает значения своих переменных
# там - «обычные» имена вроде $TimeoutSec затёрли бы одноимённые переменные вызывающего.
# В командной строке работают короткие алиасы (-Exe, -TimeoutSec, ...).
param(
    [Alias("Exe")][string]$HiddenExe = "",
    [Alias("ArgLine")][AllowEmptyString()][string]$HiddenArgLine = "",
    [Alias("TimeoutSec")][int]$HiddenTimeoutSec = 300,
    [Alias("WorkDir")][string]$HiddenWorkDir = "",
    [Alias("WatchFile")][string]$HiddenWatchFile = "",
    [Alias("FailPattern")][string]$HiddenFailPattern = "",
    [Alias("DumpProcessId")][int]$HiddenDumpProcessId = 0
)

if (-not ("HiddenDesktop" -as [type])) {
Add-Type -TypeDefinition @"
using System;
using System.IO;
using System.Text;
using System.Threading;
using System.Collections.Generic;
using System.Text.RegularExpressions;
using System.Runtime.InteropServices;
public static class HiddenDesktop {
    delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
    delegate bool EnumNameProc([MarshalAs(UnmanagedType.LPWStr)] string name, IntPtr lParam);   // callback EnumDesktops
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct STARTUPINFO {
        public int cb; public string lpReserved; public string lpDesktop; public string lpTitle;
        public int dwX; public int dwY; public int dwXSize; public int dwYSize;
        public int dwXCountChars; public int dwYCountChars; public int dwFillAttribute;
        public int dwFlags; public short wShowWindow; public short cbReserved2;
        public IntPtr lpReserved2; public IntPtr hStdInput; public IntPtr hStdOutput; public IntPtr hStdError;
    }
    [StructLayout(LayoutKind.Sequential)]
    public struct PROCESS_INFORMATION {
        public IntPtr hProcess; public IntPtr hThread; public int dwProcessId; public int dwThreadId;
    }
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern IntPtr CreateDesktop(string lpszDesktop, IntPtr lpszDevice, IntPtr pDevmode, int dwFlags, int dwDesiredAccess, IntPtr lpsa);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern IntPtr OpenDesktop(string name, uint flags, bool inherit, uint access);
    [DllImport("user32.dll", SetLastError = true)] static extern bool SetThreadDesktop(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr GetProcessWindowStation();
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool EnumDesktops(IntPtr hwinsta, EnumNameProc cb, IntPtr lp);
    [DllImport("user32.dll")] static extern bool EnumDesktopWindows(IntPtr h, EnumProc cb, IntPtr lp);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, EnumProc cb, IntPtr lp);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessageTimeout(IntPtr h, uint msg, IntPtr w, StringBuilder l, uint flags, uint timeout, out IntPtr result);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool CreateProcess(string lpApplicationName, string lpCommandLine, IntPtr lpProcessAttributes, IntPtr lpThreadAttributes, bool bInheritHandles, int dwCreationFlags, IntPtr lpEnvironment, string lpCurrentDirectory, ref STARTUPINFO lpStartupInfo, out PROCESS_INFORMATION lpProcessInformation);
    [DllImport("kernel32.dll", SetLastError = true)] static extern uint WaitForSingleObject(IntPtr hHandle, uint dwMilliseconds);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool GetExitCodeProcess(IntPtr hProcess, out uint lpExitCode);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool TerminateProcess(IntPtr hProcess, uint uExitCode);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool CloseHandle(IntPtr h);

    // Описатели живых запусков: процесс и его рабочий стол. Стол держится открытым до Release -
    // иначе он уничтожается раньше, чем процесс успеет создать на нём окна.
    static Dictionary<int, IntPtr> handles = new Dictionary<int, IntPtr>();
    static Dictionary<int, IntPtr> desks = new Dictionary<int, IntPtr>();
    static Dictionary<int, string> deskNames = new Dictionary<int, string>();

    // Возвращает идентификатор нового процесса или отрицательный код ошибки Win32.
    public static int Start(string exe, string argLine, string workDir, string desktop) {
        // 0x01FF = полный доступ к новому столу (READOBJECTS|CREATEWINDOW|CREATEMENU|HOOKCONTROL|
        // JOURNALRECORD|JOURNALPLAYBACK|ENUMERATE|WRITEOBJECTS|SWITCHDESKTOP)
        IntPtr hdesk = CreateDesktop(desktop, IntPtr.Zero, IntPtr.Zero, 0, 0x01FF, IntPtr.Zero);
        if (hdesk == IntPtr.Zero) return -Marshal.GetLastWin32Error();
        STARTUPINFO si = new STARTUPINFO();
        si.cb = Marshal.SizeOf(typeof(STARTUPINFO));
        si.lpDesktop = desktop;
        PROCESS_INFORMATION pi;
        // 0x400 = CREATE_UNICODE_ENVIRONMENT
        if (!CreateProcess(exe, "\"" + exe + "\" " + argLine, IntPtr.Zero, IntPtr.Zero, false, 0x400, IntPtr.Zero, workDir, ref si, out pi)) {
            int err = Marshal.GetLastWin32Error();
            CloseHandle(hdesk);
            return -err;
        }
        CloseHandle(pi.hThread);
        handles[pi.dwProcessId] = pi.hProcess;
        desks[pi.dwProcessId] = hdesk;
        deskNames[pi.dwProcessId] = desktop;
        return pi.dwProcessId;
    }

    // Ждёт завершения до timeoutSec, проверяя раз в 2 с контролируемый файл.
    // Возвращает код завершения процесса; -1 - истёк таймаут; -2 - сбой ожидания;
    // -3 - в файле встретился образец ошибки (процесс, скорее всего, стоит на диалоге).
    public static int Wait(int pid, int timeoutSec, string watchFile, string failPattern) {
        if (handles.ContainsKey(pid) && !deskNames.ContainsKey(pid)) deskNames[pid] = "";
        IntPtr h = handles[pid];
        DateTime until = DateTime.Now.AddSeconds(timeoutSec);
        Regex rx = (failPattern == "") ? null : new Regex(failPattern, RegexOptions.IgnoreCase);
        while (true) {
            uint r = WaitForSingleObject(h, 2000);
            if (r == 0) { uint code; GetExitCodeProcess(h, out code); return (int)code; }
            if (r != 0x102) return -2;
            if (rx != null && watchFile != "") {
                try {
                    string text = File.ReadAllText(watchFile, Encoding.UTF8);
                    if (rx.IsMatch(text)) return -3;
                } catch (IOException) { } catch (UnauthorizedAccessException) { }
            }
            if (DateTime.Now >= until) return -1;
        }
    }

    // Освободить описатели процесса и стола; kill - предварительно снять процесс (код 124).
    public static void Release(int pid, bool kill) {
        if (!handles.ContainsKey(pid)) return;
        if (kill) { TerminateProcess(handles[pid], 124); WaitForSingleObject(handles[pid], 5000); }
        CloseHandle(handles[pid]);
        handles.Remove(pid);
        if (desks.ContainsKey(pid)) { CloseHandle(desks[pid]); desks.Remove(pid); }
        deskNames.Remove(pid);
    }

    static string Text(IntPtr h) { StringBuilder sb = new StringBuilder(2048); GetWindowText(h, sb, sb.Capacity); return sb.ToString(); }
    static string Class(IntPtr h) { StringBuilder sb = new StringBuilder(256); GetClassName(h, sb, sb.Capacity); return sb.ToString(); }
    static string WmText(IntPtr h) {
        StringBuilder sb = new StringBuilder(8192); IntPtr res;
        SendMessageTimeout(h, 0x000D, IntPtr.Zero, sb, 2, 1000, out res);   // WM_GETTEXT, SMTO_ABORTIFHUNG
        return sb.ToString();
    }

    static void DumpDesktop(string desktop, uint pid, List<string> lines) {
        Thread thr = new Thread(delegate() {
            IntPtr h = OpenDesktop(desktop, 0, false, 0x01FF);
            if (h == IntPtr.Zero) { lines.Add("OpenDesktop(" + desktop + ") failed, Win32 error " + Marshal.GetLastWin32Error()); return; }
            if (!SetThreadDesktop(h)) { lines.Add("SetThreadDesktop failed, Win32 error " + Marshal.GetLastWin32Error()); return; }
            EnumDesktopWindows(h, delegate(IntPtr w, IntPtr lp) {
                uint owner; GetWindowThreadProcessId(w, out owner);
                if (owner != pid || !IsWindowVisible(w)) return true;
                lines.Add("[" + Class(w) + "] " + Text(w));
                EnumChildWindows(w, delegate(IntPtr c, IntPtr lp2) {
                    string txt = Text(c); if (txt == "") txt = WmText(c);
                    if (txt != "") lines.Add("   " + txt);
                    return true;
                }, IntPtr.Zero);
                return true;
            }, IntPtr.Zero);
        });
        thr.SetApartmentState(ApartmentState.STA);
        thr.Start();
        if (!thr.Join(20000)) lines.Add("(чтение окон стола " + desktop + " не завершилось за 20 с)");
    }

    // Видимые окна процесса и тексты их дочерних элементов на всех столах ZCodeHidden_*
    // текущей оконной станции (диалог ошибки пакетного конфигуратора).
    public static List<string> Dump(int pid) {
        List<string> lines = new List<string>();
        List<string> names = new List<string>();
        if (deskNames.ContainsKey(pid) && deskNames[pid] != "") {
            names.Add(deskNames[pid]);   // запуск через Start: стол известен точно
        } else {
            // EnumDesktops передаёт в callback ИМЯ стола (не описатель)
            EnumDesktops(GetProcessWindowStation(), delegate(string n, IntPtr lp) {
                if (n.StartsWith("ZCodeHidden_")) names.Add(n);
                return true;
            }, IntPtr.Zero);
        }
        foreach (string n in names) DumpDesktop(n, (uint)pid, lines);
        if (lines.Count == 0) lines.Add("(видимых окон с текстом нет)");
        return lines;
    }
}
"@
}

# Запустить $Exe на новом невидимом столе и дождаться завершения. Процесс снимается по
# таймауту или когда в $WatchFile встретится $FailPattern; текст его окон - в результате.
# Возвращает объект: Pid, Desktop, ExitCode (код программы; 124 - таймаут; 125 - текст ошибки),
# TimedOut, Failed (в контролируемом файле найден образец ошибки), Dialog, Lines.
function Invoke-Hidden {
    param(
        [Parameter(Mandatory)][string]$Exe,
        [AllowEmptyString()][string]$ArgLine = "",
        [int]$TimeoutSec = 300,
        [string]$WorkDir = "",
        [string]$WatchFile = "",
        [string]$FailPattern = ""
    )
    if (-not (Test-Path -LiteralPath $Exe)) { throw "Не найден исполняемый файл: $Exe" }
    if ($WorkDir -eq "") { $WorkDir = Split-Path -Parent $Exe }
    $desktop = "ZCodeHidden_" + [Guid]::NewGuid().ToString('N').Substring(0, 8)
    $newPid = [HiddenDesktop]::Start($Exe, $ArgLine, $WorkDir, $desktop)
    if ($newPid -lt 0) { throw "CreateProcess не удалось (стол $desktop), ошибка Win32 $(-$newPid)" }
    $lines = @("STARTED pid=$newPid desktop=$desktop")
    $dialog = @(); $failed = $false; $timedOut = $false
    $code = [HiddenDesktop]::Wait($newPid, $TimeoutSec, $WatchFile, $FailPattern)
    if ($code -ge 0) {
        $lines += "EXIT $code"
    } else {
        $dialog = @([HiddenDesktop]::Dump($newPid) | ForEach-Object { "$_" })
        $timedOut = ($code -eq -1)
        $failed = ($code -eq -3)
        $code = if ($failed) { 125 } else { 124 }
        $reason = if ($failed) { "в $WatchFile найден '$FailPattern'" } elseif ($timedOut) { "истёк $TimeoutSec с" } else { "сбой ожидания ($code)" }
        $lines += "STOPPED pid=$newPid снят: $reason"
        $lines += $dialog | ForEach-Object { "DIALOG: $_" }
    }
    [HiddenDesktop]::Release($newPid, ($code -eq 124 -or $code -eq 125))
    [pscustomobject]@{ Pid = $newPid; Desktop = $desktop; ExitCode = $code; TimedOut = $timedOut; Failed = $failed; Dialog = $dialog; Lines = $lines }
}

# === Режим командной строки (алиасы -Exe / -DumpProcessId); при подключении точкой не выполняется ===
if ($HiddenDumpProcessId -gt 0) {
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
    [HiddenDesktop]::Dump($HiddenDumpProcessId) | ForEach-Object { $_ }
    exit 0
}
if ($HiddenExe -ne "") {
    $r = Invoke-Hidden -Exe $HiddenExe -ArgLine $HiddenArgLine -TimeoutSec $HiddenTimeoutSec -WorkDir $HiddenWorkDir -WatchFile $HiddenWatchFile -FailPattern $HiddenFailPattern
    $r.Lines | ForEach-Object { Write-Output $_ }
    exit $r.ExitCode
}
