# Сборка тестовой ИБ erp_test: импорт конфигурации — ibcmd, применение ЯДРА к БД — пакетный
# конфигуратор на невидимом столе.
#
# Почему не один ibcmd на всё. Пакетный конфигуратор (1cv8.exe DESIGNER /S localhost:1551\erp_test)
# против базы на автономном сервере работает «фантомом» — exit 0, лог /Out почти пуст,
# конфигурация не грузится. Поэтому импорт переведён на ibcmd.exe, который работает с файлом
# 1CD напрямую — и потому требует ОСТАНОВЛЕННЫЙ тестовый ibsrv (иначе «Ошибка исключительной
# блокировки информационной базы»). Но применять ядро ibcmd нельзя: конфигурация БД, созданная
# «ibcmd config apply», дефектна — при первом применении расширения заимствованные ПВХ без
# собственного расширения типа (СтатьиРасходов, СтатьиДоходов, СтатьиАктивовПассивов) получают
# чужой состав типов, как у ДополнительныеРеквизитыИСведения (Число/Строка/Дата/Булево):
# 93/42/47 типов вместо 67/10/19. В конфигураторе это не видно, видно только в сеансе
# (scripts\test.ps1 -Kind metadata), а проведение падает на «Неверные параметры "-"»
# (РегистрНакопления.СебестоимостьТоваров). Само расширение и порядок его загрузки не при чём —
# проверено на платформе 8.3.27.2074: то же ядро, применённое Конфигуратором (/UpdateDBCfg),
# даёт 67/10/19. Расширения ibcmd применяет без дефекта.
#
# Что делает скрипт (нумерация - как у секций в коде):
#   1) проверяет окружение (ibcmd, 1cv8, покрытие DisableUnsafeActionProtection);
#   2) останавливает тестовый ibsrv (процесс ищется по командной строке);
#   3) [-Clean] пересоздаёт пустую базу erp_test (CREATEINFOBASE);
#   4) импортирует ядро из XML: ibcmd config import --db-path=... config;
#   5) применяет ядро к БД: DESIGNER /F ... /UpdateDBCfg на невидимом столе;
#   6) собирает .cfe расширений через одноразовую файловую базу с ядром (ядро грузится
#      в неё из XML один раз, под каждое расширение база копируется; XML-импорт
#      расширений через ibcmd падает валидатором — грузим только бинарные .cfe),
#      загружает (ibcmd config load --extension=<имя> --force <файл.cfe>), включает
#      и применяет их: ibcmd config apply --extension=... --force;
#   6а) подключает расширения проверок: движок YAxUnit из готового .cfe (vendor\yaxunit) и
#      расширение тестов прямо из исходников tests\src; оба — с безопасным режимом и защитой
#      от опасных действий (движок в безопасном режиме не читает конфиг прогона);
#      -TestsOnly оставляет от сборки только этот шаг — так обновляют тесты после правки;
#   7) создаёт пользователя ИБ с ролями — до первого запуска базы;
#   8) контролирует размер 1Cv8.1CD (после применения полной ERP — около 2 ГБ);
#   9) запускает тестовый ibsrv снова и ждёт прослушивания порта.
# Дальше базу ведёт seed.ps1: прогрев (обновление ИБ пакетным сеансом) и сид.
#
# Использование: scripts\build.ps1 [-Clean] [-SkipCfe] [-NoExtensions] [-TestsOnly]
#   -Clean         — пересоздать пустую базу erp_test (старый каталог базы удаляется целиком)
#   -SkipCfe       — не пересобирать .cfe, использовать готовые из build\
#   -NoExtensions  — только диагностика: ядро без расширений. Штатная сборка всегда
#                   с расширениями: ядро без них нежизнеспособно (см. параметр ниже).
#   -TestsOnly     — не трогать ядро и продуктовые расширения, обновить в готовой базе только
#                   расширения проверок (YAxUnit и тесты): около минуты против двадцати.
#                   Так загружают правки tests\src перед scripts\test.ps1 -Kind yaxunit.
#   (без ключей)   — инкрементально: база и данные в ней сохраняются, ядро импортируется и
#                   применяется поверх, расширения пересобираются из ext\ и применяются.
#                   В непустой базе уже есть пользователь ИБ, поэтому ibcmd идёт с --user
#                   (запрос аутентификации опознаётся по выводу — см. Invoke-Ibcmd: без
#                   --user ibcmd не падает, а бесконечно печатает «Имя пользователя: »).
# Процессы 1С запускать по одному: конфигуратор, повисший на невидимом диалоге, блокирует
# старт остальных 1cv8.exe (подробности — в scripts\start-hidden.ps1).
#
# ВАЖНО: пути и порт ниже — зеркало scripts\ibsrv-test.bat; менять синхронно.
param(
    [switch]$Clean,
    [switch]$SkipCfe,
    [switch]$NoExtensions,   # не подключать расширения. Первый сеанс такой базы падает
                             # на компиляции: модули WE_* в ядре ссылаются на модули
                             # расширения (WE_ОбщегоНазначения и др.), а МодульСеанса WE
                             # требует ТекущийПользователь. Оставлен для экспериментов.
    [switch]$TestsOnly       # обновить в готовой базе только расширения проверок (шаг 6а)
)
if ($TestsOnly -and ($Clean -or $NoExtensions)) {
    throw "-TestsOnly нельзя сочетать с -Clean и -NoExtensions: он работает только на готовой базе."
}

. (Join-Path $PSScriptRoot "params.ps1")
Assert-Env @("V8_BIN", "V8_CONF_USER")   # пароль может быть пустым
$ErrorActionPreference = "Stop"
$script:BaseNeedsAuth = $false   # в базе есть пользователи ИБ (выясняет Invoke-Ibcmd на первом же прогоне)

# ibcmd пишет в stdout UTF-8 (проверено: байты UTF-8, отображаемые консолью cp866 как
# «╨Ш╨╝...»); PS 5.1 декодирует вывод нативных команд по [Console]::OutputEncoding —
# дефолт (OEM/cp866) ломает кириллицу при разборе имён расширений.
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# === Зеркало scripts\ibsrv-test.bat ===
$TestBaseDir  = "Q:\projects\vvp\temp_bases\erp_test"        # каталог файла базы 1Cv8.1CD
$IbsrvDataDir = "Q:\projects\vvp\temp_bases\ibsrv-data-test" # каталог данных тестового ibsrv
$IbsrvPort    = 1551                                         # кластерный порт тестового ibsrv
$DbFile       = Join-Path $TestBaseDir "1Cv8.1CD"
$BuildDir     = Join-Path $RepoRoot "build"
$ArtifactsDir = Join-Path $RepoRoot "artifacts"
$IbcmdExe     = Join-Path $V8Bin "ibcmd.exe"
$OneCExe      = Join-Path $V8Bin "1cv8.exe"

. (Join-Path $PSScriptRoot "start-hidden.ps1")   # Invoke-Hidden: пакетный конфигуратор без окон на рабочем столе

New-Item $ArtifactsDir -ItemType Directory -Force | Out-Null
New-Item $BuildDir     -ItemType Directory -Force | Out-Null

# Открыт ли TCP-порт (лёгкая проверка через TcpClient; Test-NetConnection слишком тяжёлый).
function Test-Port {
    param([string]$HostName = "localhost", [Parameter(Mandatory)][int]$Port)
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $connect = $client.ConnectAsync($HostName, $Port)
        return ($connect.Wait(1000) -and $client.Connected)
    } catch {
        return $false
    } finally {
        $client.Close()
    }
}

# Остановить ТЕСТОВЫЙ ibsrv. Ищем процесс по командной строке (каталог данных тестового
# экземпляра) — lock.pid ibsrv держит монопольно и прочитать его нельзя, а убивать по
# образу ibsrv.exe НЕЛЬЗЯ: рабочий erp_we обслуживает другой экземпляр того же образа.
function Stop-TestIbsrv {
    $proc = Get-CimInstance Win32_Process -Filter "name='ibsrv.exe'" |
        Where-Object { $_.CommandLine -like "*$IbsrvDataDir*" -or $_.CommandLine -like "*$TestBaseDir*" }
    if ($proc) {
        Write-Log "Останавливаю тестовый ibsrv (PID $($proc.ProcessId))"
        Stop-Process -Id $proc.ProcessId -Force
    } else {
        Write-Log "Тестовый ibsrv не запущен (нет процесса ibsrv.exe c $IbsrvDataDir)" "DarkGray"
    }
    # Дождаться освобождения порта (до 30 сек)
    $deadline = (Get-Date).AddSeconds(30)
    while ((Get-Date) -lt $deadline) {
        if (-not (Test-Port -Port $IbsrvPort)) {
            Write-Log "Порт $IbsrvPort свободен" "DarkGray"
            return
        }
        Start-Sleep -Seconds 1
    }
    throw "Порт $IbsrvPort не освободился за 30 секунд — его держит посторонний процесс."
}

# Запустить тестовый ibsrv снова — через scripts\ibsrv-test.bat (ibsrv пишет lock.pid сам),
# вывод сервера перехватываем в артефакты, чтобы видеть причину неудачного старта.
function Start-TestIbsrv {
    $bat    = Join-Path $PSScriptRoot "ibsrv-test.bat"
    $outLog = Join-Path $ArtifactsDir "ibsrv-test.log"
    $errLog = Join-Path $ArtifactsDir "ibsrv-test.err.log"
    Write-Log "Запускаю тестовый ibsrv ($bat, лог: $outLog)"
    $si = @{
        FilePath               = "cmd.exe"
        ArgumentList           = "/c", "`"$bat`""
        WindowStyle            = "Hidden"
        RedirectStandardOutput = $outLog
        RedirectStandardError  = $errLog
    }
    Start-Process @si
    $deadline = (Get-Date).AddSeconds(60)
    while ((Get-Date) -lt $deadline) {
        if (Test-Port -Port $IbsrvPort) {
            Write-Log "Тестовый ibsrv поднялся (порт $IbsrvPort)" "Green"
            return
        }
        Start-Sleep -Seconds 1
    }
    $tail = (Get-Content $outLog -Tail 15 -ErrorAction SilentlyContinue) -join " | "
    throw "Тестовый ibsrv не открыл порт $IbsrvPort за 60 секунд. Хвост лога: $tail"
}

# Запуск ibcmd с защитой от интерактивного запроса. На базе с пользователями ИБ ibcmd без
# --user НЕ завершается ошибкой: он печатает «Имя пользователя: » бесконечно (при закрытом
# stdin запрос повторяется на пустом вводе), пока есть куда писать. Поэтому stdin закрывается,
# вывод читается кусками (не по строкам: весь этот поток идёт одной строкой), запрос
# аутентификации в начале вывода опознаётся сразу, и процесс снимается. Вывод ограничен
# 256 МБ, время - TimeoutSec: иначе вывод копится в памяти без предела.
function Invoke-IbcmdWatch {
    param(
        [Parameter(Mandatory)][string[]]$CmdArgs,
        [int]$TimeoutSec = 3600
    )
    $quoted = @($CmdArgs | ForEach-Object { if ($_ -match '\s') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ } })
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $IbcmdExe
    $psi.Arguments = $quoted -join ' '
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardInput = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8   # ibcmd пишет в поток UTF-8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8

    $p = New-Object System.Diagnostics.Process
    $p.StartInfo = $psi
    $sw = [Diagnostics.Stopwatch]::StartNew()
    [void]$p.Start()
    $p.StandardInput.Close()

    $outSb = New-Object System.Text.StringBuilder
    $errSb = New-Object System.Text.StringBuilder
    $bufSize = 8192
    $bufOut = New-Object char[] $bufSize
    $bufErr = New-Object char[] $bufSize
    $tOut = $p.StandardOutput.ReadAsync($bufOut, 0, $bufSize)
    $tErr = $p.StandardError.ReadAsync($bufErr, 0, $bufSize)
    $promptRx = New-Object regex '(?i)Имя пользователя:|Пароль:|User ?name:|Password:'
    $stopped = ""   # auth | flood | timeout | ""
    while ($true) {
        if ($tOut -and $tOut.IsCompleted) {
            $n = $tOut.Result
            if ($n -gt 0) { [void]$outSb.Append($bufOut, 0, $n); $tOut = $p.StandardOutput.ReadAsync($bufOut, 0, $bufSize) } else { $tOut = $null }
        }
        if ($tErr -and $tErr.IsCompleted) {
            $n = $tErr.Result
            if ($n -gt 0) { [void]$errSb.Append($bufErr, 0, $n); $tErr = $p.StandardError.ReadAsync($bufErr, 0, $bufSize) } else { $tErr = $null }
        }
        if ($null -eq $tOut -and $null -eq $tErr) { break }   # оба потока закрыты - процесс завершился
        if ($promptRx.IsMatch($outSb.ToString(0, [Math]::Min($outSb.Length, 4096)))) { $stopped = "auth"; break }
        if ($outSb.Length + $errSb.Length -gt 256MB) { $stopped = "flood"; break }
        if ($sw.Elapsed.TotalSeconds -gt $TimeoutSec) { $stopped = "timeout"; break }
        Start-Sleep -Milliseconds 150
    }
    if ($stopped) { try { $p.Kill() } catch { } }
    [void]$p.WaitForExit(30000)
    $text = $outSb.ToString()
    if ($errSb.Length -gt 0) { $text = ($text + "`r`n" + $errSb.ToString()).TrimEnd() }
    [pscustomobject]@{
        Code    = $(if ($p.HasExited) { $p.ExitCode } else { -1 })
        Text    = $text
        Stopped = $stopped
        Seconds = [Math]::Round($sw.Elapsed.TotalSeconds)
        Limit   = $TimeoutSec
    }
}

# Прогон ibcmd. Успех = код возврата 0 и отсутствие [ERROR] в выводе (маркер ASCII, не зависит
# от кодовой страницы). Возвращает текст вывода (для разбора списков расширений).
# Аутентификация адаптивная: на свежей (пустой) базе пользователей ИБ нет, и ключ --user
# мешает; на базе с пользователями без --user ibcmd спрашивает имя пользователя (и не
# завершается - см. Invoke-IbcmdWatch). Поэтому первый прогон идёт без --user; запрос
# аутентификации = повтор с ключами.
function Invoke-Ibcmd {
    param(
        [Parameter(Mandatory)][string]$Label,
        [Parameter(Mandatory)][string[]]$CmdArgs
    )
    $log = Join-Path $ArtifactsDir ("ibcmd-{0}-{1}.log" -f $Label, (Get-Date -Format "yyyyMMdd-HHmmss"))
    if ($script:BaseNeedsAuth) { $CmdArgs = @($CmdArgs) + $CredArgs }   # уже известно: база с пользователями
    Write-Log ("ibcmd " + (($CmdArgs | ForEach-Object { $_ -replace "--password=.*", "--password=***" }) -join " "))
    $r = Invoke-IbcmdWatch -CmdArgs $CmdArgs
    if ($r.Stopped -eq "auth") {
        if (-not $ConfUser) { throw "База требует аутентификации, а V8_CONF_USER не задан (ibcmd $Label)" }
        Write-Log "База требует аутентификацию — повтор с --user/--password" "DarkGray"
        $script:BaseNeedsAuth = $true   # базе нужны пользователи — конфигуратору тоже передадим /N /P
        $withAuth = @($CmdArgs) + $CredArgs
        Write-Log ("ibcmd " + (($withAuth | ForEach-Object { $_ -replace "--password=.*", "--password=***" }) -join " "))
        $r = Invoke-IbcmdWatch -CmdArgs $withAuth
    }
    Set-Content -Path $log -Value ($r.Text -replace "`r?`n", "`r`n") -Encoding UTF8
    if ($r.Stopped -eq "auth") {
        throw "Аутентификация не удалась: с пользователем '$ConfUser' ibcmd снова просит имя пользователя или пароль. Проверьте V8_CONF_USER и V8_CONF_PASSWORD (ibcmd $Label, лог: $log)"
    }
    if ($r.Stopped -eq "timeout") { throw "ibcmd ($Label) не завершился за $($r.Limit) с - процесс снят (лог: $log)" }
    if ($r.Stopped -eq "flood") { throw "ibcmd ($Label) выдал больше 256 МБ вывода - процесс снят (лог: $log)" }
    if ($r.Code -ne 0) { throw "ibcmd ($Label) завершился с кодом $($r.Code) (лог: $log)" }
    if ($r.Text -match "\[ERROR\]") { throw "ibcmd ($Label) сообщил [ERROR] (лог: $log)" }
    Write-Log "Готово (код 0, за $($r.Seconds) с; лог: $log)" "DarkGray"
    return $r.Text
}

# Признаки ошибки в /Out-логе пакетного конфигуратора. Годится только сообщение об ошибке
# отдельным словом: в именах объектов слово приклеено (ДокументыСОшибкамиПроверкиКонтрагентов,
# УведомленияПриОшибкахСинхронизации, WE_ОповещениеОбОшибках…) — после окончания там идёт
# заглавная, у настоящего слова — пробел, двоеточие или конец строки. Положение в модуле
# ({Модуль(1,2)}: …) пишется только в сообщениях об ошибках.
$DesignerErrorPattern = '(?m)^\s*(Ошибка|Error)\b|\{\S+\(\d+,\d+\)\}:|ошибк(а|и|у|е|ой|ами|ах|ок)(?![А-ЯЁA-Z])|Неверное значение|Недостаточно сведений'

# Пакетный конфигуратор против ЛОКАЛЬНОЙ файловой базы (применение ядра, сборка .cfe) — на
# невидимом рабочем столе (scripts\start-hidden.ps1): его окна и модальные диалоги не
# появляются на рабочем столе пользователя, а текст диалога, на котором процесс простоял до
# таймаута, попадает в лог. Код возврата 1cv8 малоинформативен, /Out может быть пуст и при
# успехе, и при провале — здесь ловим сообщения об ошибке; финальный успех проверяется по
# факту (.cfe существует и не пуст, база принимает сеанс). Тот же образец смотрит Invoke-Hidden
# в /Out-логе во время работы: стоящий на невидимом диалоге конфигуратор снимается сразу,
# а не по таймауту.
function Invoke-DesignerFile {
    param(
        [Parameter(Mandatory)][string]$FileBase,
        [Parameter(Mandatory)][string[]]$Batch,
        [Parameter(Mandatory)][string]$Label,
        [int]$TimeoutSec = 1800
    )
    $log = Join-Path $ArtifactsDir ("designer-{0}-{1}.log" -f $Label, (Get-Date -Format "yyyyMMdd-HHmmss"))
    Write-Log "DESIGNER /F $FileBase $($Batch -join ' ')"
    # Аргументы попадают в командную строку дословно — пути с пробелами заключаются в кавычки
    $quoted = @($Batch | ForEach-Object { if ($_ -match '\s' -and $_ -notmatch '^"') { '"' + $_ + '"' } else { $_ } })
    $argLine = 'DESIGNER /F "' + $FileBase + '" /Out "' + $log + '" ' + ($quoted -join ' ')
    $r = Invoke-Hidden -Exe $OneCExe -ArgLine $argLine -TimeoutSec $TimeoutSec -WorkDir $RepoRoot -WatchFile $log -FailPattern $DesignerErrorPattern
    foreach ($line in $r.Lines) { Write-Log $line "DarkGray" }
    if ($r.TimedOut) {
        $r.Dialog | ForEach-Object { Write-Host $_ -ForegroundColor Red }
        throw "Конфигуратор не завершился за $TimeoutSec с (этап $Label, лог: $log)"
    }
    if ($r.Failed) {
        Get-Content $log -ErrorAction SilentlyContinue | Where-Object { $_ -match $DesignerErrorPattern } | Select-Object -First 20 |
            ForEach-Object { Write-Host $_ -ForegroundColor Red }
        throw "Конфигуратор сообщил об ошибке (этап $Label, лог: $log)"
    }
}

# Временная файловая база с загруженным ядром — одна на все расширения скрипта: создаётся в
# Build-Cfe при первой необходимости, удаляется в конце шага 6.
$script:CoreTmpBase = $null

# Собрать build\<имя>.cfe из исходников ext\<каталог>. Расширение собирается в одноразовой
# файловой базе с ядром. Ядро грузится из XML один раз (~10 минут Конфигуратором) и копируется
# под каждое расширение; копия удаляется и в конце, и при ошибке.
function Build-Cfe {
    param(
        [Parameter(Mandatory)][string]$Dir,   # каталог ext\<Dir>
        [Parameter(Mandatory)][string]$Name   # имя расширения в базе
    )
    $cfe = Join-Path $BuildDir "$Name.cfe"
    $tmp = Join-Path $env:TEMP ("cfe-build-" + $Name)
    Write-Log "Собираю $cfe из ext\$Dir (временная база: $tmp)"
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    try {
        if (-not $script:CoreTmpBase) {
            $core = Join-Path $env:TEMP "cfe-build-core"
            Remove-Item $core -Recurse -Force -ErrorAction SilentlyContinue
            & $OneCExe CREATEINFOBASE "File=$core;" | Out-Null
            if (-not (Test-Path (Join-Path $core "1Cv8.1CD"))) { throw "CREATEINFOBASE не создал временную базу $core" }
            Invoke-DesignerFile -FileBase $core -Label "core-xml" -Batch @("/LoadConfigFromFiles", (Join-Path $RepoRoot "config"))
            $script:CoreTmpBase = $core
        }
        Copy-Item -LiteralPath $script:CoreTmpBase -Destination $tmp -Recurse
        # Отдельный /CreateExtension не нужен: расширение создаёт сама загрузка из файлов
        # (а на невидимом столе /CreateExtension вообще не завершается).
        Invoke-DesignerFile -FileBase $tmp -Label "$Name-ext"    -Batch @("/LoadConfigFromFiles", (Join-Path $RepoRoot "ext\$Dir"), "-Extension", $Name)
        Invoke-DesignerFile -FileBase $tmp -Label "$Name-dump"   -Batch @("/DumpCfg", $cfe, "-Extension", $Name)
        if (-not (Test-Path $cfe)) { throw ".cfe не создан: $cfe" }
        if ((Get-Item $cfe).Length -le 0) { throw ".cfe пустой: $cfe" }
        Write-Log ("Готово: {0} ({1} МБ)" -f $cfe, [math]::Round((Get-Item $cfe).Length / 1MB, 1)) "Green"
    } finally {
        Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# Включить расширение и снять с него безопасный режим и защиту от опасных действий (перехваты
# форм в безопасном режиме не работают, движок YAxUnit в нём не читает конфиг прогона).
# Реальное имя в базе берёт .cfe из своей Configuration.xml и может отличаться регистром
# от $Name (например WE при загруженном we) — ищем без учёта регистра.
function Enable-Extension {
    param([Parameter(Mandatory)][string]$Name)
    $extList = Invoke-Ibcmd -Label "extlist-$Name" -CmdArgs @("config", "extension", "list", "--db-path=$TestBaseDir")
    $extName = $null
    foreach ($line in ($extList -split "\r?\n")) {   # концы строк в выводе ibcmd - \n или \r\n
        if ("$line" -match '^name\s*:\s*"(.+)"$' -and $Matches[1] -ieq $Name) {
            $extName = $Matches[1]
            break
        }
    }
    if (-not $extName) { throw "После загрузки расширение '$Name' не найдено в списке расширений базы." }
    $null = Invoke-Ibcmd -Label "extcfg-$extName" -CmdArgs @("config", "extension", "update", "--name=$extName", "--active=yes", "--safe-mode=no", "--unsafe-action-protection=no", "--db-path=$TestBaseDir")
}

# Загруженные расширения проверок — их применение к базе данных идёт после всех загрузок.
$script:TestExtensionsLoaded = @()

# Расширения проверок (шаг 6а). Движок YAxUnit — готовый .cfe из релиза (его не пересобирают)
# с контролем sha256: файл чужой, а повреждённая копия проявилась бы непонятными ошибками
# тестов. Расширение тестов — из исходников tests\src Конфигуратором в файловом режиме, как
# ядро на шаге 5. Здесь только загрузка и включение; применение — в вызывающем коде.
function Install-TestExtensions {
    if (-not (Test-Path -LiteralPath $YaxunitCfe)) {
        Write-Warning "Нет $YaxunitCfe — движок YAxUnit не загружен, scripts\test.ps1 -Kind yaxunit будет красным (откуда файл — AGENTS.md, «Окружение 1С»)."
    } else {
        $hash = (Get-FileHash -LiteralPath $YaxunitCfe -Algorithm SHA256).Hash
        if ($hash -ne $YaxunitSha256) {
            throw "SHA256 файла $YaxunitCfe ($hash) не совпадает с зафиксированным в scripts\params.ps1 ($YaxunitSha256): файл повреждён или заменён."
        }
        $null = Invoke-Ibcmd -Label "load-$YaxunitName" -CmdArgs @("config", "load", "--extension=$YaxunitName", "--force", "--db-path=$TestBaseDir", $YaxunitCfe)
        Enable-Extension -Name $YaxunitName
        $script:TestExtensionsLoaded += $YaxunitName
    }
    if (-not (Test-Path -LiteralPath (Join-Path $TestsExtSrc "Configuration.xml"))) {
        throw "Нет исходников расширения тестов: $TestsExtSrc (ожидается Configuration.xml)."
    }
    $testsAuth = @()
    if ($script:BaseNeedsAuth) {   # база с пользователями ИБ — конфигуратору нужны /N и /P
        $testsAuth = @("/N", $ConfUser)
        if ($ConfPass) { $testsAuth += @("/P", $ConfPass) }
    }
    Invoke-DesignerFile -FileBase $TestBaseDir -Label "$TestsExtName-xml" -Batch (@("/LoadConfigFromFiles", $TestsExtSrc, "-Extension", $TestsExtName) + $testsAuth)
    Enable-Extension -Name $TestsExtName
    $script:TestExtensionsLoaded += $TestsExtName
}

# Лёгкая чистка каталога данных тестового ibsrv (проверенный рецепт): удаляем ТОЛЬКО
# служебное состояние — session-data, ipc-data, clnt-notif-data, temp, lock.pid.
# Сам каталог данных не пересоздаём: неизвестно, создаёт ли ibsrv недостающие подкаталоги при старте.
function Clear-IbsrvDataState {
    if (-not (Test-Path $IbsrvDataDir)) {
        Write-Log "$IbsrvDataDir не существует — чистить нечего" "DarkGray"
        return
    }
    foreach ($sub in @("session-data", "ipc-data", "clnt-notif-data", "temp")) {
        $p = Join-Path $IbsrvDataDir $sub
        if (Test-Path $p) { Remove-Item (Join-Path $p "*") -Recurse -Force -ErrorAction SilentlyContinue }
    }
    Remove-Item (Join-Path $IbsrvDataDir "lock.pid") -Force -ErrorAction SilentlyContinue
    Write-Log "Служебное состояние тестового ibsrv очищено ($IbsrvDataDir)" "DarkGray"
}

# === 1. Проверка окружения ===
foreach ($exe in @($IbcmdExe, $OneCExe)) {
    if (-not (Test-Path $exe)) { throw "Не найден исполняемый файл: $exe (проверь V8_BIN)." }
}
$CredArgs = @("--user=$ConfUser")        # ibcmd против базы с пользователями требует --user
if ($ConfPass) { $CredArgs += "--password=$ConfPass" }   # пустой пароль — ключ не передаём

# Защита от опасных действий: пакетные запуски epf (сидер, create-user) падают на
# «Предупреждении безопасности», если ИБ не покрыта шаблоном DisableUnsafeActionProtection
# в conf.cfg платформы (bin\conf\conf.cfg -> ConfLocation). Это машинный файл — здесь
# только проверяем и подсказываем; править с элевацией (в Program Files).
$confLocation = $null
$binConf = Join-Path $V8Bin "conf\conf.cfg"
if (Test-Path $binConf) {
    foreach ($line in Get-Content $binConf) {
        if ($line -match '^ConfLocation=(.+)$') { $confLocation = $Matches[1].Trim() }
    }
}
$confFile = if ($confLocation) { Join-Path $confLocation "conf.cfg" } else { $binConf }
$confText = if (Test-Path $confFile) { Get-Content $confFile -Raw } else { "" }
if ("$confText" -notmatch "erp_test" -and "$confText" -notmatch 'DisableUnsafeActionProtection=\.\*') {
    Write-Warning "В $confFile нет покрытия тестовой базы. Пакетные запуски epf будут падать на «Предупреждении безопасности»."
    Write-Warning "Добавьте туда строку: DisableUnsafeActionProtection=.*erp_test.* (требуются права администратора)."
}

# === 2. Остановить тестовый ibsrv (ibcmd работает с 1CD напрямую) ===
Stop-TestIbsrv

# === 3. -Clean: пересоздать пустую базу ===
if ($Clean) {
    Write-Log "-Clean: удаляю каталог базы $TestBaseDir"
    Remove-Item -LiteralPath $TestBaseDir -Recurse -Force -ErrorAction SilentlyContinue
    if (Test-Path $TestBaseDir) {
        throw "Не удалось удалить каталог базы $TestBaseDir — его держит какой-то процесс (закройте клиенты/серверы этой базы)."
    }
    Clear-IbsrvDataState
    Write-Log "-Clean: создаю пустую базу (CREATEINFOBASE File=$TestBaseDir)"
    & $OneCExe CREATEINFOBASE "File=$TestBaseDir;" | Out-Null
    if (-not (Test-Path $DbFile)) { throw "CREATEINFOBASE не создал базу: $DbFile" }
} elseif (-not (Test-Path $DbFile)) {
    throw "База не найдена: $DbFile. Пересоздай её: scripts\build.ps1 -Clean"
}

if ($TestsOnly) {
    Write-Log "-TestsOnly: ядро не трогаю — только расширения проверок (шаг 6а)" "DarkGray"
} else {
# === 4. Ядро: импорт XML из config/ (аутентификация — адаптивно внутри Invoke-Ibcmd) ===
    $null = Invoke-Ibcmd -Label "import-core" -CmdArgs @("config", "import", "--db-path=$TestBaseDir", (Join-Path $RepoRoot "config"))   # $null: текст вывода не нужен - он уже в лог-файле

# === 5. Применение ЯДРА к БД — пакетным конфигуратором (/UpdateDBCfg), не ibcmd. Смотри вверху:
#        конфигурация БД, созданная «ibcmd config apply», портит типы заимствованных ПВХ при
#        первом применении расширения. Ядро применяем до подключения расширений (проверенная
#        последовательность). Аутентификация — если она понадобилась ibcmd на шаге 4.
    $coreAuth = if ($script:BaseNeedsAuth) { @("/N", $ConfUser) } else { @() }
    if ($script:BaseNeedsAuth -and $ConfPass) { $coreAuth += @("/P", $ConfPass) }
    Invoke-DesignerFile -FileBase $TestBaseDir -Label "core-apply" -Batch (@("/UpdateDBCfg") + $coreAuth) -TimeoutSec 5400
}

# === 6. Расширения: собрать .cfe (если нужно), загрузить из бинарника, включить и применить ===
if ($NoExtensions -or $TestsOnly) {
    Write-Log "Продуктовые расширения не подключаю (-NoExtensions / -TestsOnly)"
} else {
try {
    foreach ($dir in $Extensions.Keys) {
        $name = $Extensions[$dir]
        $cfe = Join-Path $BuildDir "$name.cfe"
        if ($SkipCfe -and (Test-Path $cfe)) {
            Write-Log "-SkipCfe: использую готовый $cfe" "DarkGray"
        } else {
            Build-Cfe -Dir $dir -Name $name
        }
        $null = Invoke-Ibcmd -Label "load-$name" -CmdArgs @("config", "load", "--extension=$name", "--force", "--db-path=$TestBaseDir", $cfe)
        Enable-Extension -Name $name
    }
} finally {
    if ($script:CoreTmpBase) {
        Remove-Item $script:CoreTmpBase -Recurse -Force -ErrorAction SilentlyContinue   # временная база с ядром (Build-Cfe)
        $script:CoreTmpBase = $null
    }
}
    foreach ($dir in $Extensions.Keys) {
        $name = $Extensions[$dir]
        $null = Invoke-Ibcmd -Label "apply-$name" -CmdArgs @("config", "apply", "--extension=$name", "--force", "--db-path=$TestBaseDir")
    }
}

# === 6а. Расширения проверок: движок YAxUnit и расширение тестов (Install-TestExtensions) ===
if ($NoExtensions) {
    Write-Log "-NoExtensions: расширения проверок тоже не подключаю"
} else {
    Install-TestExtensions
    foreach ($name in $script:TestExtensionsLoaded) {
        $null = Invoke-Ibcmd -Label "apply-$name" -CmdArgs @("config", "apply", "--extension=$name", "--force", "--db-path=$TestBaseDir")
    }
}

# === 7. Пользователь ИБ: ДО первого запуска базы. Расширение WE в МодульСеанса требует
#        ТекущийПользователь при старте сеанса — без пользователя ИБ первый сеанс
#        не стартует вовсе (проверено: инициализация на «ядре без расширений»
#        нежизнеспособна — модули WE_* в ядре ссылаются на модули расширения).
#        Автором засеянных документов становится пользователь сеанса сида (seed.ps1
#        заходит под ним), поэтому пользователь нужен до сида, а не после.
#        ПолныеПрава и АдминистраторСистемы нужны и прогреву (обновление ИБ).
$vrunner = if ($env:V8_VRUNNER) { $env:V8_VRUNNER } else { "vrunner" }
if (-not $EntUser) { Write-Warning "V8_ENT_USER не задан — пользователь ИБ не создаётся (сеансы пойдут без /N)." }
elseif ($TestsOnly) { Write-Log "-TestsOnly: пользователь ИБ в готовой базе уже есть" "DarkGray" }
elseif (Get-Command $vrunner -ErrorAction SilentlyContinue) {
    Write-Log "Создаю пользователя ИБ '$EntUser' до первого запуска (vrunner infobase create-user)"
    # Роли — явно: иначе пользователь создаётся без прав. Доступ через профили групп
    # доступа (его проверяет расширение WE) сидер готовит стадией «профили доступа».
    # Вывод vrunner выводится только при сбое: без перехвата он идёт мимо PowerShell
    # в «╨Ш╨Э...» (подробности — в scripts\compile-seeder.ps1).
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"   # stderr vrunner через 2>&1 при Stop роняет скрипт (PS 5.1)
    try {
        $out = & $vrunner infobase create-user --ibconnection "/F$TestBaseDir" `
            --role ПолныеПрава --role АдминистраторСистемы `
            --role ИнтерактивноеОткрытиеВнешнихОтчетовИОбработок `
            --role WE_ДобавлениеИзменениеОрганизаций `
            $EntUser 2>&1
        $userCode = $LASTEXITCODE
    } finally { $ErrorActionPreference = $prevEap }
    if ($userCode -ne 0) {
        $out | ForEach-Object { Write-Log "    $_" "DarkGray" }
        Write-Warning "Не удалось создать пользователя ИБ '$EntUser' (код $userCode). Если он уже есть в базе (сборка без -Clean) - это не ошибка; иначе первый сеанс должен идти без /N."
    } else {
        Write-Log "Пользователь ИБ '$EntUser' создан (4 роли: ПолныеПрава, АдминистраторСистемы, ИнтерактивноеОткрытиеВнешнихОтчетовИОбработок, WE_ДобавлениеИзменениеОрганизаций)" "Green"
    }
} else {
    Write-Warning "vrunner не найден — пользователь ИБ не создан (см. README: opm install vanessa-runner)."
}

# === 8. Контроль результата ===
$dbSize = (Get-Item $DbFile).Length
if ($dbSize -le 100MB) {
    throw ("Размер {0} после применения — {1} МБ (ожидалось больше 100 МБ у полной ERP). Сборка не удалась." -f $DbFile, [math]::Round($dbSize / 1MB, 1))
}
Write-Log ("Размер базы после применения: {0} МБ" -f [math]::Round($dbSize / 1MB, 1)) "Green"

# === 9. Запустить тестовый ibsrv снова ===
Start-TestIbsrv

Write-Log "Сборка завершена: $Srvr\$RefName" "Green"
