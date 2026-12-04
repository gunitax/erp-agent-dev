# Прогон проверок на тестовой базе: metadata / syntax-check / Vanessa-фичи / YAxUnit.
# vanessa-runner 3.x: validate syntax-check и test yaxunit; фичи гоняет Vanessa Automation.
# Использование: scripts\test.ps1 -Kind metadata|syntax|vanessa|yaxunit|all [-UpdateExceptions]
param(
    [ValidateSet("metadata", "syntax", "vanessa", "yaxunit", "all")][string]$Kind = "all",
    # Обновить tests\syntax-exceptions.txt по последнему отчёту: добавить в эталон все места,
    # о которых сообщил syntax-check (кроме сбоев подключения к ИБ), и повторить проверку.
    # Запускать осознанно: этот список - «известное и принятое», всё новое должно
    # оставаться видимым, поэтому пополнение - только этим ключом.
    [switch]$UpdateExceptions,
    # Сколько ждать тест-клиент YAxUnit (секунд): vrunner ждёт его без таймаута.
    [int]$YaxTimeoutSec = 900,
    # Сколько ждать пакетный прогон Vanessa Automation (секунд): менеджер закрывается сам,
    # но на невидимом диалоге он может зависнуть.
    [int]$VanessaTimeoutSec = 900
)

. (Join-Path $PSScriptRoot "params.ps1")
. (Join-Path $PSScriptRoot "start-hidden.ps1")   # Invoke-Hidden: менеджер Vanessa без окон на рабочем столе
Assert-Env @("V8_BIN", "V8_ENT_USER")   # пароль может быть пустым
# PowerShell пишет в stdout в кодировке консоли, и при захвате вывода кириллица на этой машине
# портится (то «╨Ш╨Э...», то «????»); логи нужны читаемыми - ставим UTF-8, как в build.ps1.
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$vrunner = if ($env:V8_VRUNNER) { $env:V8_VRUNNER } else { "vrunner" }
if (-not (Get-Command $vrunner -ErrorAction SilentlyContinue)) {
    throw "vrunner не найден. Установите OneScript и vanessa-runner: opm install vanessa-runner"
}

New-Item (Join-Path $RepoRoot "artifacts") -ItemType Directory -Force | Out-Null
$ib = "/S$Srvr\$RefName"

# Проверки идут серверным клиентом: без тестового ibsrv каждая закончится ошибкой
# подключения (в отчёте - «Ошибка при выполнении операции с информационной базой»).
$probe = New-Object System.Net.Sockets.TcpClient
try {
    $connect = $probe.ConnectAsync("localhost", [int]($Srvr -replace '^.*:', ""))
    $ibsrvUp = ($connect.Wait(2000) -and $probe.Connected)
} catch { $ibsrvUp = $false } finally { $probe.Close() }
if (-not $ibsrvUp) {
    throw "Тестовый ibsrv не отвечает на $Srvr (база $RefName). Поднимите его scripts\ibsrv-test.bat (это делает и scripts\seed.ps1)."
}

# Общие опции подключения 3.x (--username/--password заменены на --db-user/--db-pwd).
# Пустой пароль НЕ передаём вовсе — пустая --db-pwd ломает парсинг аргументов.
$connArgs = @("--ibconnection", $ib, "--db-user", $EntUser)
if ($EntPass) { $connArgs += @("--db-pwd", $EntPass) }

# Syntax-check без --target идёт в два прохода: основная конфигурация и все расширения.
# Ядро ссылается на модули расширений (WE_ОбщегоНазначения и др.) - в проходе ядра они
# «не определены»; проход расширений, наоборот, не видит реквизиты, добавленные в ядро
# и не объявленные в расширении. Плюс в рабочей конфигурации есть унаследованные ошибки
# (потребители без модулей и т.п., состав - в tests\README.md). Такие места перечислены
# построчно в tests\syntax-exceptions.txt: vanessa-runner пропускает замечания, содержащие
# строку файла как подстроку (без учёта регистра). Формат строки - «{путь(строка,колонка)}:
# текст»: он точечный, сдвиг кода в модуле делает замечание снова видимым.
$exceptionsFile = Join-Path $RepoRoot "tests\syntax-exceptions.txt"
$syntaxReport   = Join-Path $RepoRoot "artifacts\syntax-junit.xml"

function Invoke-SyntaxCheck {
    $syntaxArgs = $connArgs + @("--report-format", "junit", "--report-path", $syntaxReport)
    if (Test-Path $exceptionsFile) { $syntaxArgs += @("--exception-file", $exceptionsFile) }
    # Вывод vrunner нельзя оставлять в потоке вывода функции: вернётся массив из его строк и
    # признака, а «-not $массив» всегда ложь — стадия не сможет покраснеть. Код читаем сразу.
    $syntaxOutput = & $vrunner validate syntax-check @syntaxArgs 2>&1
    $syntaxCode = $LASTEXITCODE
    $syntaxOutput | ForEach-Object { Write-Host "$_" }
    if (Test-Path $syntaxReport) {
        $syntaxSummary = Get-JunitSummary -Path $syntaxReport
        Write-Log ("Syntax-check: замечаний вне эталона {0} (отчёт: artifacts\syntax-junit.xml)" -f $syntaxSummary.Failed)
    }
    return ($syntaxCode -eq 0)
}

# Дополнить эталон исключений местами из отчёта JUnit: строка замечания до фрагмента кода.
function Update-SyntaxExceptions {
    param([string]$Report, [string]$Exceptions)
    [xml]$junit = Get-Content $Report -Raw -Encoding UTF8
    $known = New-Object 'System.Collections.Generic.SortedSet[string]'
    if (Test-Path $Exceptions) {
        Get-Content $Exceptions -Encoding UTF8 | Where-Object { $_.Trim() } | ForEach-Object { [void]$known.Add($_) }
    }
    $added = 0
    foreach ($case in $junit.SelectNodes("//testcase[failure or error]")) {
        $message = $case.SelectSingleNode("failure|error").GetAttribute("message")
        if ($message -match "server_addr|rtrsrvc|информационной базой") { continue }   # сбой подключения - не про конфигурацию
        $cut = $message.IndexOf([char]9)   # дальше - фрагмент кода и режим проверки
        if ($cut -gt 0) { $message = $message.Substring(0, $cut) }
        $message = $message.Trim()
        if ($message -and $known.Add($message)) {
            $added++
            Write-Log "новое исключение: $message" "DarkGray"
        }
    }
    [System.IO.File]::WriteAllLines($Exceptions, [string[]]$known, (New-Object System.Text.UTF8Encoding $false))
    Write-Log "tests\syntax-exceptions.txt: мест $($known.Count), добавлено $added" "Green"
}

$failed = $false

# Снять процессы, запущенные после $Since с именем тестовой базы в командной строке
# (тест-клиент, vrunner): сеансы рабочей базы и Конфигуратор их не содержат.
function Stop-TestBaseClients([datetime]$Since) {
    $pattern = [regex]::Escape($RefName)
    Get-CimInstance Win32_Process -Filter "Name='1cv8c.exe' OR Name='1cv8.exe' OR Name='oscript.exe'" |
        Where-Object { $_.CreationDate -ge $Since -and $_.CommandLine -match $pattern } |
        ForEach-Object {
            Write-Log ("Останавливаю {0} (PID {1}) - запущен проверками и не завершился" -f $_.Name, $_.ProcessId) "Yellow"
            Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
        }
}

# Сводка по отчёту JUnit: число тестов и число упавших (failure/error). $null - отчёта нет.
function Get-JunitSummary {
    param([string]$Path)
    if (-not $Path -or -not (Test-Path $Path)) { return $null }
    try { [xml]$junit = Get-Content $Path -Raw -Encoding UTF8 } catch { return $null }
    $cases = $junit.SelectNodes("//testcase")
    [pscustomobject]@{
        Tests   = $cases.Count
        Failed  = $junit.SelectNodes("//testcase[failure or error]").Count
        Skipped = $junit.SelectNodes("//testcase[skipped]").Count
    }
}

if ($Kind -in @("metadata", "all")) {
    # Соответствие метаданных сеанса исходникам: состав типов ПВХ и определяемых типов в
    # работающем сеансе против config\ + ext\*. Ловит порчу заимствованных объектов при
    # применении расширения (сохранённое расширение чистое, а в сеансе, например,
    # СтатьиРасходов получают Число/Строку - и проведение падает на «Неверные параметры "-"»).
    # Зонд идёт в файловом режиме: scripts\probe.ps1 останавливает ibsrv и поднимает его снова.
    Write-Log "Метаданные сеанса: типы ПВХ и определяемых типов против config\ и ext\"
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $RepoRoot "scripts\probe.ps1") -Code (Join-Path $RepoRoot "scripts\probes\pvh-types.bsl")
    if ($LASTEXITCODE -ne 0) {
        Write-Log "Зонд не выполнен - типы не проверены" "Yellow"
        $failed = $true
    } else {
        & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $RepoRoot "scripts\check-metadata.ps1")
        if ($LASTEXITCODE -ne 0) { $failed = $true }
    }
}

if ($Kind -in @("syntax", "all")) {
    Write-Log "Syntax-check"
    $syntaxOk = Invoke-SyntaxCheck
    if (-not $syntaxOk -and $UpdateExceptions) {
        Update-SyntaxExceptions -Report $syntaxReport -Exceptions $exceptionsFile
        Write-Log "Повторяю syntax-check с обновлённым списком исключений"
        $syntaxOk = Invoke-SyntaxCheck
    }
    if (-not $syntaxOk) { $failed = $true }
}

if ($Kind -in @("vanessa", "all")) {
    # Пакетный прогон Vanessa Automation (скилл testing-with-vanessa): менеджер — обработка
    # vanessa-automation-single.epf в пустой базе-менеджере, клиент тестирования к базе erp_test
    # она поднимает сама по профилю из VAParams.json. Итог — status.txt (0 — без ошибок) и jUnit
    # без failures/errors, а не код процесса: менеджер закрывается сам, и код всегда 0.
    # Настройки прогона машинозависимы (пути, пользователь профиля), поэтому файл собирается
    # здесь и лежит в artifacts\, в git не идёт.
    Write-Log "Vanessa-фичи: features\"
    $vanessaFailed = $false
    $vanessaStarted = Get-Date
    if (-not (Test-Path -LiteralPath $VanessaEpf)) {
        Write-Log "Не найдена обработка Vanessa Automation: $VanessaEpf (путь задают в .env ключом V8_VANESSA_EPF)" "Red"
        $vanessaFailed = $true
    } else {
        if (-not (Test-Path (Join-Path $VanessaManagerBase "1Cv8.1CD"))) {
            Write-Log "Создаю базу-менеджер Vanessa: $VanessaManagerBase"
            & (Join-Path $V8Bin "1cv8.exe") CREATEINFOBASE "File=$VanessaManagerBase;" | Out-Null
        }
        $vaDir = Join-Path $RepoRoot "artifacts\vanessa"
        if (Test-Path $vaDir) { Remove-Item $vaDir -Recurse -Force }
        New-Item $vaDir -ItemType Directory -Force | Out-Null
        $vaLog      = Join-Path $vaDir "manager.log"
        $vaStatus   = Join-Path $vaDir "status.txt"
        $vaJunitDir = Join-Path $vaDir "junit"
        $vaJson     = Join-Path $vaDir "VAParams.json"
        # Без /UsePrivilegedMode: окно БСП «Предупреждение безопасности» (вопрос про открытие
        # внешних отчётов и обработок) закрывает сидер - стадия «предупреждение безопасности».
        # Пока сид не ответил, окно открывается через несколько секунд после старта клиента
        # и перехватывает активное окно посреди сценария. Сид не отвечал - сначала seed.ps1.
        $clientArgs = '/Lru /VLru /N"' + $EntUser + '"'
        if ($EntPass) { $clientArgs += ' /P"' + $EntPass + '"' }
        $vaParams = [ordered]@{
            "КаталогФич"                                    = (Join-Path $RepoRoot "features")
            "ВыполнитьСценарии"                             = $true
            "ЗавершитьРаботуСистемыПослеВыполненияВсехСценариев" = $true
            "ЗакрытьTestClientПослеЗапускаСценариев"        = $true
            "ЗакрыватьКлиентТестированияПринудительно"      = $true
            "ДелатьОтчетВФорматеjUnit"                      = $true
            "КаталогВыгрузкиJUnit"                          = $vaJunitDir
            "ВыгружатьСтатусВыполненияСценариевВФайл"       = $true
            "ПутьКФайлуДляВыгрузкиСтатусаВыполненияСценариев" = $vaStatus
            "ИспользоватьКомпонентуVanessaExt"              = $false   # дополнение в тестовую базу не ставится: обычным шагам оно не нужно
            "ВыполнятьШагиАсинхронно"                       = $false
            "ИскатьЭлементыФормыПоИмени"                    = $true
            "ТаймаутЗапуска1С"                              = 120
            "ДиапазонПортовTestclient"                      = $VanessaPortRange
            "ОстановкаПриВозникновенииОшибки"               = $false
            "ДанныеКлиентовТестирования"                    = @(
                [ordered]@{
                    "Имя"                    = $VanessaProfile
                    "Синоним"                = "Тестовая база ERP (erp_test)"
                    "ТипКлиента"             = "Тонкий"
                    "ПутьКИнфобазе"          = 'Srvr="' + $Srvr + '";Ref="' + $RefName + '";'
                    "ПортЗапускаТестКлиента" = $VanessaPort
                    "ИмяКомпьютера"          = "localhost"
                    "ДопПараметры"           = $clientArgs
                }
            )
        }
        [System.IO.File]::WriteAllText($vaJson, ($vaParams | ConvertTo-Json -Depth 10), (New-Object System.Text.UTF8Encoding $false))
        # Ключи /C: StartFeaturePlayer включает командный режим (без него VAParams не читается);
        # ВыполнитьСценарии и ЗавершитьРаботуСистемы продублированы здесь же — так надёжнее.
        $argLine = 'ENTERPRISE /F"' + $VanessaManagerBase + '" /TESTMANAGER /Lru /VLru /DisableStartupDialogs /DisableStartupMessages' +
            ' /Out "' + $vaLog + '" /Execute "' + $VanessaEpf + '"' +
            ' /C"StartFeaturePlayer;ВыполнитьСценарии;ЗавершитьРаботуСистемы;VAParams=' + $vaJson + '"'
        $r = Invoke-Hidden -Exe (Join-Path $V8Bin "1cv8c.exe") -ArgLine $argLine -TimeoutSec $VanessaTimeoutSec -WorkDir $RepoRoot
        foreach ($line in $r.Lines) { Write-Log $line "DarkGray" }
        if ($r.TimedOut) {
            $r.Dialog | ForEach-Object { Write-Host $_ -ForegroundColor Red }
            Write-Log "Vanessa: менеджер не завершился за $VanessaTimeoutSec с (лог: artifacts\vanessa\manager.log)" "Red"
            $vanessaFailed = $true
        }
        # Итог — по файлам прогона
        $status = $null
        if (Test-Path $vaStatus) { $status = (Get-Content $vaStatus -Raw -Encoding UTF8).Trim() }
        if ($null -eq $status) {
            if (-not $r.TimedOut) {
                Write-Log "Vanessa: файл статуса не записан — сценарии не выполнялись. Хвост лога менеджера (artifacts\vanessa\manager.log):" "Red"
                Get-Content $vaLog -Tail 15 -ErrorAction SilentlyContinue | ForEach-Object { Write-Log "    $_" "DarkGray" }
            }
            $vanessaFailed = $true
        } else {
            $statusText = switch ($status) {
                "0" { "без ошибок" }
                "1" { "есть упавшие сценарии" }
                "2" { "не подключился тест-клиент или упал контекстный шаг" }
                "3" { "сценарии не найдены" }
                default { "код$status" }
            }
            Write-Log "Vanessa: статус $status — $statusText" $(if ($status -eq "0") { "Green" } else { "Red" })
            if ($status -ne "0") { $vanessaFailed = $true }
        }
        $vaJunit = Join-Path $vaJunitDir "junit.xml"
        $summary = Get-JunitSummary -Path $vaJunit
        if ($summary) {
            # От старого способа прогона мог остаться каталог с именем отчёта: Copy-Item положил бы
            # файл внутрь него. Каталог удаляем — отчёт должен лежать по заявленному пути.
            $vaJunitReport = Join-Path $RepoRoot "artifacts\vanessa-junit.xml"
            if (Test-Path $vaJunitReport -PathType Container) { Remove-Item $vaJunitReport -Recurse -Force }
            Copy-Item $vaJunit $vaJunitReport -Force
            Write-Log ("Vanessa: сценариев {0}, упавших {1}, пропущено {2} (отчёт: artifacts\vanessa-junit.xml)" -f $summary.Tests, $summary.Failed, $summary.Skipped)
            if ($summary.Tests -eq 0 -or $summary.Failed -gt 0) { $vanessaFailed = $true }
        } else {
            if (-not $r.TimedOut) { Write-Log "Vanessa: отчёт jUnit не создан или пуст" "Red" }
            $vanessaFailed = $true
        }
    }
    # Клиент тестирования остаётся открытым, если Vanessa не закрыла его сама
    Stop-TestBaseClients -Since $vanessaStarted
    if ($vanessaFailed) { $failed = $true }
}

if ($Kind -in @("yaxunit", "all")) {
    # vrunner test yaxunit запускает тонкий клиент с ключом RunUnitTests=<конфиг>, ждёт его
    # завершения и разбирает jUnit-отчёт: упавшие тесты дают ненулевой код. Конфиг берётся как
    # есть (--yaxunit-config) — ключи отчёта из командной строки в него не попадают. Поэтому
    # tests\yaxunit.json хранит только отбор тестов, а абсолютные пути к артефактам этот скрипт
    # дописывает в копию конфига (artifacts\yaxunit-run.json).
    Write-Log "YAxUnit (конфиг: tests\yaxunit.json)"
    $yaxReport   = Join-Path $RepoRoot "artifacts\yaxunit-junit.xml"
    $yaxExitFile = Join-Path $RepoRoot "artifacts\yaxunit-exit.txt"
    $yaxRunConfig = Join-Path $RepoRoot "artifacts\yaxunit-run.json"
    $yaxEngineLog = Join-Path $RepoRoot "artifacts\yaxunit.log"
    foreach ($stale in @($yaxReport, $yaxExitFile, $yaxEngineLog)) { if (Test-Path $stale) { Remove-Item $stale -Force } }
    $yaxConfig = Get-Content (Join-Path $RepoRoot "tests\yaxunit.json") -Raw -Encoding UTF8 | ConvertFrom-Json
    $yaxConfig | Add-Member -NotePropertyName reportFormat -NotePropertyValue "jUnit" -Force
    $yaxConfig | Add-Member -NotePropertyName reportPath -NotePropertyValue $yaxReport -Force
    $yaxConfig | Add-Member -NotePropertyName exitCode -NotePropertyValue $yaxExitFile -Force
    $yaxConfig | Add-Member -NotePropertyName closeAfterTests -NotePropertyValue $true -Force
    # Лог движка: почему модуль тестов пропущен (ошибка компиляции), в отчёт не попадает — только сюда.
    $yaxConfig | Add-Member -NotePropertyName logging -NotePropertyValue ([pscustomobject]@{ file = $yaxEngineLog; level = "debug" }) -Force
    [System.IO.File]::WriteAllText($yaxRunConfig, ($yaxConfig | ConvertTo-Json -Depth 10), (New-Object System.Text.UTF8Encoding $false))
    $vrunnerArgs = @("test", "yaxunit", "--yaxunit-config", $yaxRunConfig) + $connArgs
    # vrunner ждёт тест-клиент без таймаута: когда в базе нет расширения YAxUnit, клиент
    # с ключом RunUnitTests просто открывается и висит. Запускаем в фоновом задании и ждём
    # не дольше таймаута, затем снимаем процессы тестовой базы.
    $yaxStarted = Get-Date
    $yaxJob = Start-Job -ScriptBlock {
        param($Vrunner, $VrunnerArgs)
        [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
        & $Vrunner @VrunnerArgs
        "EXITCODE=$LASTEXITCODE"
    } -ArgumentList $vrunner, $vrunnerArgs
    $yaxDone = [bool](Wait-Job $yaxJob -Timeout $YaxTimeoutSec)
    if (-not $yaxDone) {
        Write-Log "YAxUnit: тест-клиент не завершился за $YaxTimeoutSec с. В базе нет расширения YAxUnit (ключ RunUnitTests никто не обрабатывает), либо тесты зависли" "Red"
        Stop-Job $yaxJob -ErrorAction SilentlyContinue
    }
    $yaxExit = 1
    $yaxLines = @(Receive-Job $yaxJob -ErrorAction SilentlyContinue)
    if ($yaxDone) {
        $codeLine = $yaxLines | Where-Object { "$_" -like "EXITCODE=*" } | Select-Object -Last 1
        if ($codeLine) { $yaxExit = [int]("$codeLine" -replace '^EXITCODE=', '') }
    }
    $yaxLines | Where-Object { "$_" -notlike "EXITCODE=*" } | ForEach-Object { Write-Host "$_" }
    Remove-Job $yaxJob -Force -ErrorAction SilentlyContinue
    Stop-TestBaseClients -Since $yaxStarted
    if ($yaxExit -ne 0) { $failed = $true }
    # Итог — по отчёту: движок считает успехом и прогон без единого теста (модуль с ошибкой
    # компиляции он молча пропускает), поэтому пустой отчёт — тоже провал.
    $summary = Get-JunitSummary -Path $yaxReport
    if (-not $summary) {
        if ($yaxExit -eq 0) { Write-Log "YAxUnit: отчёт не создан - тесты не запускались" "Red" }
        $failed = $true
    } elseif ($summary.Tests -eq 0) {
        Write-Log "YAxUnit: в отчёте нет ни одного теста — расширение тестов не загружено (scripts\build.ps1 -TestsOnly), его модуль пропущен из-за ошибки компиляции (artifacts\yaxunit.log) или платформа не применяет расширение в сеансе (причина — в журнале регистрации базы, tests\README.md)" "Red"
        $failed = $true
    } else {
        Write-Log ("YAxUnit: тестов {0}, упавших {1}, пропущено {2}" -f $summary.Tests, $summary.Failed, $summary.Skipped)
    }
}

if ($failed) { throw "Есть упавшие проверки (артефакты: artifacts\)" }
Write-Log "Проверки пройдены" "Green"
