# Сборка тестовой ИБ erp_test напрямую через ibcmd (без пакетного конфигуратора).
#
# Почему не DESIGNER: пакетный конфигуратор (1cv8.exe DESIGNER /S localhost:1551\erp_test)
# против базы на автономном сервере работает «фантомом» — exit 0, лог /Out почти пуст,
# конфигурация не грузится. Поэтому сборка переведена на ibcmd.exe, который работает
# с файлом 1CD напрямую — и потому требует ОСТАНОВЛЕННЫЙ тестовый ibsrv (иначе
# «Ошибка исключительной блокировки информационной базы»).
#
# Что делает скрипт:
#   1) останавливает тестовый ibsrv (PID берётся из lock.pid каталога данных ibsrv);
#   2) [-Clean] пересоздаёт пустую базу erp_test (CREATEINFOBASE);
#   3) импортирует ядро из XML: ibcmd config import --db-path=... config;
#   4) собирает .cfe расширений через одноразовую пустую файловую базу (XML-импорт
#      расширений через ibcmd падает валидатором — грузим только бинарные .cfe) и
#      загружает их: ibcmd config load --extension=<имя> --force <файл.cfe>;
#   5) применяет всё к БД: ibcmd config apply --force (ядро) и apply --extension=...
#      для расширений (самый долгий шаг — десятки минут на полную ERP);
#   6) контролирует размер 1Cv8.1CD (полная ERP весит порядка сотен МБ);
#   7) запускает тестовый ibsrv снова и ждёт освобождения/прослушивания порта.
#
# Использование: scripts\build.ps1 [-Clean] [-SkipCfe]
#   -Clean   — пересоздать пустую базу erp_test (старый каталог базы удаляется целиком)
#   -SkipCfe — не пересобирать .cfe, использовать готовые из build\
#
# ВАЖНО: пути и порт ниже — зеркало scripts\ibsrv-test.bat; менять синхронно.
param(
    [switch]$Clean,
    [switch]$SkipCfe,
    [switch]$NoExtensions   # ядро без расширений: первичная инициализация ERP должна
                            # пройти ДО подключения WE (его МодульСеанса требует
                            # ТекущийПользователь и не даёт БСП завершить инициализацию)
)

. (Join-Path $PSScriptRoot "params.ps1")
Assert-Env @("V8_BIN", "V8_CONF_USER")   # пароль может быть пустым
$ErrorActionPreference = "Stop"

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

# Прогон ibcmd. Успех = код возврата 0 и отсутствие [ERROR] в выводе (маркер ASCII,
# декодируется при любой кодовой странице; сам вывод сохраняется в артефакты как есть).
# Возвращает текст вывода (для разбора списков расширений).
# Аутентификация адаптивная: на базе без пользователей --user приводит к запросу пароля
# и провалу, на базе с пользователями без --user — к циклу «Имя пользователя». Поэтому
# первый прогон идёт без --user; если ibcmd просит аутентификацию — повтор с ней.
function Invoke-Ibcmd {
    param(
        [Parameter(Mandatory)][string]$Label,
        [Parameter(Mandatory)][string[]]$CmdArgs
    )
    $log = Join-Path $ArtifactsDir ("ibcmd-{0}-{1}.log" -f $Label, (Get-Date -Format "yyyyMMdd-HHmmss"))
    $prev = $ErrorActionPreference
    $ErrorActionPreference = "Continue"   # stderr через 2>&1 в PS 5.1 при Stop роняет скрипт
    try {
        Write-Log "ibcmd $($CmdArgs -join ' ')"
        $out = & $IbcmdExe @CmdArgs 2>&1
        $code = $LASTEXITCODE
        $text = ($out | ForEach-Object {
            if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.ToString() } else { [string]$_ }
        }) -join "`r`n"
        if ($code -ne 0 -and $text -match "аутентификаци") {
            Write-Log "База требует аутентификацию — повтор с --user/--password" "DarkGray"
            $withAuth = @($CmdArgs[0], $CmdArgs[1]) + $CredArgs + @($CmdArgs | Select-Object -Skip 2)
            $display = ($withAuth | ForEach-Object { $_ -replace "--password=.*", "--password=***" }) -join " "
            Write-Log "ibcmd $display"
            $out = & $IbcmdExe @withAuth 2>&1
            $code = $LASTEXITCODE
            $text = ($out | ForEach-Object {
                if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.ToString() } else { [string]$_ }
            }) -join "`r`n"
        }
    } finally { $ErrorActionPreference = $prev }
    Set-Content -Path $log -Value $text -Encoding UTF8
    if ($code -ne 0) { throw "ibcmd ($Label) завершился с кодом $code (лог: $log)" }
    if ($text -match "\[ERROR\]") { throw "ibcmd ($Label) сообщил [ERROR] (лог: $log)" }
    Write-Log "Готово (код 0, лог: $log)" "DarkGray"
    return $text
}

# Пакетный конфигуратор против ЛОКАЛЬНОЙ файловой базы (сборка .cfe).
# Код возврата 1cv8 малоинформативен, /Out может быть пуст и при успехе, и при провале —
# здесь ловим только слова об ошибке; финальный успех проверяется по факту (.cfe существует и не пуст).
function Invoke-DesignerFile {
    param(
        [Parameter(Mandatory)][string]$FileBase,
        [Parameter(Mandatory)][string[]]$Batch,
        [Parameter(Mandatory)][string]$Label
    )
    $log = Join-Path $ArtifactsDir ("designer-{0}-{1}.log" -f $Label, (Get-Date -Format "yyyyMMdd-HHmmss"))
    Write-Log "DESIGNER /F $FileBase $($Batch -join ' ')"
    & $OneCExe DESIGNER /F $FileBase /Out $log @Batch | Out-Null   # | Out-Null — дождаться завершения (GUI-процесс)
    $text = Get-Content $log -Raw -ErrorAction SilentlyContinue
    if ("$text" -match "(?i)ошибка|error") {
        Write-Host "$text" -ForegroundColor Red
        throw "Конфигуратор сообщил об ошибке (этап $Label, лог: $log)"
    }
}

# Собрать build\<имя>.cfe из исходников ext\<каталог> через одноразовую пустую файловую базу.
# Временная база удаляется и в конце, и при ошибке.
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
        & $OneCExe CREATEINFOBASE "File=$tmp;" | Out-Null
        if (-not (Test-Path (Join-Path $tmp "1Cv8.1CD"))) { throw "CREATEINFOBASE не создал временную базу $tmp" }
        Invoke-DesignerFile -FileBase $tmp -Label "$Name-xml"    -Batch @("/LoadConfigFromFiles", (Join-Path $RepoRoot "config"))
        Invoke-DesignerFile -FileBase $tmp -Label "$Name-create" -Batch @("/CreateExtension", "-Extension", $Name)
        Invoke-DesignerFile -FileBase $tmp -Label "$Name-ext"    -Batch @("/LoadConfigFromFiles", (Join-Path $RepoRoot "ext\$Dir"), "-Extension", $Name)
        Invoke-DesignerFile -FileBase $tmp -Label "$Name-dump"   -Batch @("/DumpCfg", $cfe, "-Extension", $Name)
        if (-not (Test-Path $cfe)) { throw ".cfe не создан: $cfe" }
        if ((Get-Item $cfe).Length -le 0) { throw ".cfe пустой: $cfe" }
        Write-Log ("Готово: {0} ({1} МБ)" -f $cfe, [math]::Round((Get-Item $cfe).Length / 1MB, 1)) "Green"
    } finally {
        Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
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

# === 2а. -Clean: пересоздать пустую базу ===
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

# === 3. Ядро: импорт XML из config/ (аутентификация — адаптивно внутри Invoke-Ibcmd) ===
Invoke-Ibcmd -Label "import-core" -CmdArgs @("config", "import", "--db-path=$TestBaseDir", (Join-Path $RepoRoot "config"))

# === 4. Расширения: собрать .cfe (если нужно) и загрузить из бинарника ===
# -NoExtensions пропускает блок: WE требует ТекущийПользователь на старте сеанса
# и не даёт завершиться первичной инициализации чистой базы (см. AGENTS.md).
if ($NoExtensions) {
    Write-Log "-NoExtensions: расширения не подключаю (первичная инициализация должна пройти на чистом ядре)"
} else {
foreach ($dir in $Extensions.Keys) {
    $name = $Extensions[$dir]
    $cfe = Join-Path $BuildDir "$name.cfe"
    if ($SkipCfe -and (Test-Path $cfe)) {
        Write-Log "-SkipCfe: использую готовый $cfe" "DarkGray"
    } else {
        Build-Cfe -Dir $dir -Name $name
    }
    Invoke-Ibcmd -Label "load-$name" -CmdArgs @("config", "load", "--extension=$name", "--force", "--db-path=$TestBaseDir", $cfe)
    # Включить расширение и снять безопасный режим (перехваты форм в нём не работают).
    # Реальное имя в базе берёт .cfe из своей Configuration.xml и может отличаться
    # регистром от $name (например WE при загруженном we) — ищем без учёта регистра.
    $extList = Invoke-Ibcmd -Label "extlist-$name" -CmdArgs @("config", "extension", "list", "--db-path=$TestBaseDir")
    $extName = $null
    foreach ($line in ($extList -split "`r`n")) {
        if ("$line" -match '^name\s*:\s*"(.+)"$' -and $Matches[1] -ieq $name) {
            $extName = $Matches[1]
            break
        }
    }
    if (-not $extName) { throw "После загрузки расширение '$name' не найдено в списке расширений базы." }
    Invoke-Ibcmd -Label "extcfg-$extName" -CmdArgs @("config", "extension", "update", "--name=$extName", "--active=yes", "--safe-mode=no", "--unsafe-action-protection=no", "--db-path=$TestBaseDir")
    }
}

# === 5. Применение к БД: ядро, затем расширения (самый долгий шаг) ===
Invoke-Ibcmd -Label "apply-core" -CmdArgs @("config", "apply", "--force", "--db-path=$TestBaseDir")
if (-not $NoExtensions) {
    foreach ($dir in $Extensions.Keys) {
        $name = $Extensions[$dir]
        Invoke-Ibcmd -Label "apply-$name" -CmdArgs @("config", "apply", "--extension=$name", "--force", "--db-path=$TestBaseDir")
    }
}

# === 6. Пользователь ИБ НЕ создаётся здесь (порядок!): до завершения первичной
#        инициализации ERP (первый сеанс) БСП не может назначить роли — пользователь
#        выйдет без прав и заблокирует все сеансы («не осталось бы ни одного
#        пользователя с административными правами»). Пользователь создаётся в
#        seed.ps1 ПОСЛЕ успешного сида (инициализация уже завершена).

# === 7. Контроль результата ===
$dbSize = (Get-Item $DbFile).Length
if ($dbSize -le 100MB) {
    throw ("Размер {0} после применения — {1} МБ (ожидалось больше 100 МБ у полной ERP). Сборка не удалась." -f $DbFile, [math]::Round($dbSize / 1MB, 1))
}
Write-Log ("Размер базы после применения: {0} МБ" -f [math]::Round($dbSize / 1MB, 1)) "Green"

# === 7. Запустить тестовый ibsrv снова ===
Start-TestIbsrv

Write-Log "Сборка завершена: $Srvr\$RefName" "Green"
