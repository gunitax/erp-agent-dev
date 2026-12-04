# Сидинг тестовой базы: прогрев (обновление ИБ пакетным сеансом), затем запуск
# seeder.epf в пакетном режиме предприятия. Обработка (в отличие от клиента
# тестирования) и создаёт объекты, и ПРОВОДИТ
# документы (остатки, взаиморасчёты), без GUI.
# Использование: scripts\seed.ps1 -Profile minimal|full
#
# ВАЖНО (проверено 30.11.2026): сеем в ФАЙЛОВОМ режиме при остановленном тестовом
# ibsrv. Причины:
#  1) полный клиент (1cv8.exe) против автономного сервера падает на редиректе кластера
#     на машинное имя («tcp://snbook:1551 не является адресом кластера»);
#  2) первое открытие свежей базы запускает тяжёлую первичную инициализацию ERP,
#     на которой ibsrv неоднократно погибал; файловый клиент эту же работу выполняет
#     надёжно (сама erp_we сеялась в файловом режиме до переноса на ibsrv).
# Пока сеем — серверные клиенты к базе не подключаются; после сида ibsrv стартует снова.
param(
    [ValidateSet("minimal", "full")][string]$Profile = "minimal"
)

. (Join-Path $PSScriptRoot "params.ps1")
Assert-Env @("V8_BIN", "V8_ENT_USER")   # пароль может быть пустым
# PowerShell пишет в stdout в кодировке консоли, и при захвате вывода кириллица на этой машине
# портится (то «╨Ш╨Э...», то «????»); логи нужны читаемыми - ставим UTF-8, как в build.ps1.
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# Пути тестового контура — зеркало scripts\ibsrv-test.bat и scripts\build.ps1
$TestBaseDir  = "Q:\projects\vvp\temp_bases\erp_test"
$IbsrvDataDir = "Q:\projects\vvp\temp_bases\ibsrv-data-test"
$IbsrvPort    = 1551
$DbFile       = Join-Path $TestBaseDir "1Cv8.1CD"

$epf = Join-Path $RepoRoot "seeds\seeder.epf"
if (-not (Test-Path $epf)) {
    throw "Нет seeds\seeder.epf — соберите сидер: scripts\compile-seeder.ps1 (исходник: seeds\src\Seeder)"
}
if (-not (Test-Path $DbFile)) {
    throw "Нет файла базы $DbFile — пересоберите: scripts\build.ps1 -Clean"
}

$paramsFile = Join-Path $RepoRoot "seeds\params\$Profile.json"
$resultFile = Join-Path $RepoRoot "seeds\params\seed-result.log"
Remove-Item $resultFile -Force -ErrorAction SilentlyContinue   # не читать чужой итог от прошлого прогона
$logDir = Join-Path $RepoRoot "artifacts"
New-Item $logDir -ItemType Directory -Force | Out-Null
$log = Join-Path $logDir "seed-$Profile-$(Get-Date -Format yyyyMMdd-HHmmss).log"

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

# 1. Остановить тестовый ibsrv (по cmdline — см. build.ps1: по образу убивать нельзя)
$proc = Get-CimInstance Win32_Process -Filter "name='ibsrv.exe'" |
    Where-Object { $_.CommandLine -like "*$IbsrvDataDir*" }
if ($proc) {
    Write-Log "Останавливаю тестовый ibsrv (PID $($proc.ProcessId)) — сеем в файловом режиме"
    Stop-Process -Id $proc.ProcessId -Force
    $deadline = (Get-Date).AddSeconds(30)
    while ((Get-Date) -lt $deadline -and (Test-Port -Port $IbsrvPort)) { Start-Sleep -Seconds 1 }
} else {
    Write-Log "Тестовый ibsrv не запущен — база свободна" "DarkGray"
}

# Поднять тестовый ibsrv снова (серверный режим для клиентов, Vanessa и scripts\test.ps1).
# Вызывается в finally после сида при любом исходе: неудачный сид не должен оставлять базу
# без сервера - по ней нужно разбирать поломку.
function Start-TestIbsrv {
    Write-Log "Запускаю тестовый ibsrv (scripts\ibsrv-test.bat)"
    Start-Process cmd.exe -ArgumentList "/c", "`"$(Join-Path $PSScriptRoot "ibsrv-test.bat")`" >> C:\temp\ibsrv-test-console.log 2>&1" -WindowStyle Hidden
    $deadline = (Get-Date).AddSeconds(90)
    while ((Get-Date) -lt $deadline) {
        if (Test-Port -Port $IbsrvPort) {
            Write-Log "Тестовый ibsrv поднялся (порт $IbsrvPort)" "Green"
            return
        }
        Start-Sleep -Seconds 2
    }
    throw "Тестовый ibsrv не открыл порт $IbsrvPort за 90 секунд (лог: C:\temp\ibsrv-test-console.log)"
}

# 2. Прогрев: обновление ИБ пакетным сеансом. На свежесобранной базе нужно начальное
#    заполнение ERP (обработчики «ПервыйЗапуск», предопределённые данные, классификаторы)
#    и отложенные обработчики обновления - пока они не выполнены, в сеансах сыплются
#    «Конфликт блокировок» и ошибки, и сеять рано. Используется штатный параметр запуска
#    БСП: клиент доводит обновление до конца (в файловой базе все отложенные обработчики
#    выполняются в этом же сеансе) и завершает работу сам; диалог «Региональные
#    настройки» при этом параметре закрывается сам. На прогретой базе сеанс закрывается
#    быстро, поэтому прогрев идёт всегда. Сидер перепроверяет готовность базы первой
#    стадией.
# Порядок попыток входа общий для прогрева и сида: build.ps1 создаёт пользователя ИБ
# ДО первого запуска (WE МодульСеанса требует ТекущийПользователь) - первый заход с /N;
# запасной заход БЕЗ /N на случай базы без пользователей (там явный /N несуществующего
# юзера вызывает диалог и молчаливую смерть).
# Пароль может быть пустым - /P не передаём вовсе.
# ВАЖНО: запятая перед массивом обязательна - @() без неё разворачивает вложенный
# массив, и foreach уходит по строкам "/N"/имени как по отдельным «заходам».
$argSets = ,@("/N", $EntUser)
if ($EntPass) {
    $argSets[0] = @("/N", $EntUser, "/P", $EntPass)
}
$argSets += ,@()

$clientArgs = @("ENTERPRISE", "/DisableStartupDialogs", "/DisableStartupMessages", "/F", $TestBaseDir)
$warmupParam = "ВыполнитьОбновлениеИЗавершитьРаботу"   # параметр запуска БСП: довести нужное обновление ИБ до конца и завершить сеанс
$warmupTimeoutMin = 60     # начальное заполнение полной ERP в файловом режиме - десятки минут
$seedTimeoutMin = 40       # обновление параметров работы программы (если прогрев не сделал) + сид
$progressFile = Join-Path $RepoRoot "seeds\params\seed-progress.log"

# Пакетный клиент предприятия: запуск (общее для прогрева и сида).
function Start-TestClient {
    param([string[]]$SessionArgs, [string]$Label)
    $client = Start-Process -FilePath (Join-Path $V8Bin "1cv8c.exe") -ArgumentList $SessionArgs -PassThru
    Write-Log "${Label}: клиент запущен (PID $($client.Id))" "DarkGray"
    return $client
}

# Живые клиенты запуска: исходный и - если задан $RestartMarker - перезапущенные вместо
# него копии. БСП сама перезапускает клиент («для применения изменений требуется
# перезапустить»): исходный процесс завершает работу, вместо него стартует новый с той
# же командной строкой и добавкой «;РегламентныеЗаданияОтключены».
function Get-AliveClients {
    param([System.Diagnostics.Process]$Client, [string]$RestartMarker)
    $alive = @()
    if (-not $Client.HasExited) { $alive += $Client }
    if ($RestartMarker -ne "") {
        $restarted = @(Get-CimInstance Win32_Process -Filter "name='1cv8c.exe'" | Where-Object {
            $_.ProcessId -ne $Client.Id -and $_.CommandLine -like "*$RestartMarker*" -and $_.CommandLine -like "*$TestBaseDir*"
        })
        foreach ($p in $restarted) {
            try { $alive += [System.Diagnostics.Process]::GetProcessById($p.ProcessId) } catch { }   # уже завершился
        }
    }
    return ,$alive
}

# Ждёт клиентов запуска (исходный и перезапущенные) до $TimeoutMin и возвращает статус:
#   exited      - все клиенты завершили сеанс сами
#   result      - в $ResultFile появился итог с маркером RESULT: (успешный сидер после
#                 этого завершает сеанс сам, при провале форма остаётся открытой)
#   notstarted  - задан $ProgressFile, а записей в нём после запуска нет уже 5 минут:
#                 сидер не стартовал (например, нет пользователя ИБ) - ждать нечего
#   idle        - клиенты 3 минуты не нагружали процессор: ждут скрытый диалог
#   timeout     - истекло $TimeoutMin
# Оставшихся клиентов закрывает принудительно: иначе пакетный прогон висит на открытой
# форме. Ход работы сопровождает строкой каждую минуту.
function Wait-TestClient {
    param(
        [System.Diagnostics.Process]$Client,
        [int]$TimeoutMin,
        [string]$Label,
        [string]$ProgressFile = "",
        [string]$ResultFile = "",
        [string]$RestartMarker = ""
    )
    $startedAt = Get-Date
    $deadline = $startedAt.AddMinutes($TimeoutMin)
    $nextHeartbeat = $startedAt.AddMinutes(1)
    $started = ($ProgressFile -eq "")
    $cpuWindow = New-Object 'System.Collections.Generic.Queue[object]'   # пары (время, секунды CPU клиентов) за последние 3 минуты
    $clientIds = ""
    $status = "timeout"
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 5
        $alive = Get-AliveClients $Client $RestartMarker
        if ($alive.Count -eq 0) { $status = "exited"; break }
        $cpu = 0.0
        foreach ($c in $alive) { try { $cpu += $c.TotalProcessorTime.TotalSeconds } catch { } }
        $ids = ($alive | ForEach-Object { $_.Id } | Sort-Object) -join ","
        if ($ids -ne $clientIds) { $cpuWindow.Clear(); $clientIds = $ids }   # клиент перезапущен - окно наблюдения начинаем заново
        $now = Get-Date
        $cpuWindow.Enqueue(@($now, $cpu))
        while ((($now - $cpuWindow.Peek()[0]).TotalSeconds) -gt 180) { [void]$cpuWindow.Dequeue() }
        $oldest = $cpuWindow.Peek()
        if ((($now - $oldest[0]).TotalSeconds -ge 170) -and (($cpu - $oldest[1]) -lt 2)) {
            $status = "idle"
            break
        }
        if (-not $started) {
            $progressTime = (Get-Item $ProgressFile -ErrorAction SilentlyContinue).LastWriteTime
            if ($progressTime -and $progressTime -ge $startedAt) {
                $started = $true
            } elseif ((($now - $startedAt).TotalMinutes) -ge 5) {
                $status = "notstarted"
                break
            } else {
                continue
            }
        }
        if ($ResultFile -ne "") {
            $result = Get-Content $ResultFile -Raw -ErrorAction SilentlyContinue
            if ("$result".Contains("RESULT:")) {
                Start-Sleep -Seconds 5   # успешный сидер завершает сеанс сам - даём ему это сделать
                $status = "result"
                break
            }
        }
        if ($now -ge $nextHeartbeat) {
            Write-Log "${Label}: идёт $([int]($now - $startedAt).TotalMinutes) мин" "DarkGray"
            $nextHeartbeat = $nextHeartbeat.AddMinutes(1)
        }
    }
    foreach ($c in (Get-AliveClients $Client $RestartMarker)) {
        Stop-Process -Id $c.Id -Force -ErrorAction SilentlyContinue
        Write-Log "${Label}: клиент $($c.Id) закрыт принудительно (статус: $status)" "Yellow"
    }
    return $status
}

# Прогрев и сид идут в файловом режиме (ibsrv остановлен в шаге 1). Оба - в try: после них
# ibsrv поднимается снова при любом исходе (finally).
try {
    # === Прогрев ===
    $warmupDone = $false
    foreach ($credSet in $argSets) {
        $warmupLog = Join-Path $logDir "warmup-$(Get-Date -Format yyyyMMdd-HHmmss).log"
        $warmupArgs = $clientArgs + $credSet + @('/C "' + $warmupParam + '"', "/Out", $warmupLog)
        Write-Log "Прогрев базы: обновление ИБ пакетным сеансом (лог: $warmupLog)"
        $status = Wait-TestClient -Client (Start-TestClient -SessionArgs $warmupArgs -Label "Прогрев") `
            -TimeoutMin $warmupTimeoutMin -Label "Прогрев" -RestartMarker $warmupParam
        if ($status -ne "exited") {
            Write-Log "Прогрев: заход не завершён (статус: $status)" "Yellow"
            continue
        }
        $warmupText = "$(Get-Content $warmupLog -Raw -ErrorAction SilentlyContinue)".Trim()
        if ($warmupText -match "не идентифицирован") {
            Write-Log "Прогрев: с этими учётными данными клиент не вошёл" "Yellow"
            continue
        }
        # Нормальный прогрев оставляет /Out-лог пустым. Повреждение файла базы - остановка: так
        # однажды «Файл базы данных поврежден» посчитали «база прошла обновление ИБ», а причину
        # потом искали в сидере. Другой текст бывает и безобидным - его только показывают.
        if ($warmupText -match "(?i)поврежд") {
            throw "Прогрев базы не выполнен: файл базы повреждён (лог: $warmupLog). Данные не чинят - базу пересобирают: scripts\build.ps1 -Clean. Так бывает, когда процессы 1С сняли посреди записи. Текст: $warmupText"
        }
        if ($warmupText -ne "") {
            Write-Log "Прогрев: клиент написал в лог то, чего у нормального прогрева не бывает (лог: $warmupLog): $warmupText" "Yellow"
        }
        $warmupDone = $true
        break
    }
    if (-not $warmupDone) {
        $tail = (Get-Content $warmupLog -Tail 15 -ErrorAction SilentlyContinue) -join " | "
        throw "Прогрев базы не выполнен: обновление ИБ пакетным сеансом не завершилось (лог: $warmupLog). Хвост: $tail"
    }
    Write-Log "Прогрев завершён: база прошла обновление ИБ" "Green"

    # === Сид ===
    $seededOk = $false
    $seededWithUser = $false   # шёл ли сид под /N (автор засеянных документов = этот пользователь)
    $lastResult = ""          # итог последнего захода, в котором сидер успел его записать
    foreach ($credSet in $argSets) {
        Write-Log "Заход сида: $(if ($credSet.Count -gt 0) { 'с /N ' + $EntUser } else { 'без /N (база без пользователей)' })"
        Remove-Item $resultFile -Force -ErrorAction SilentlyContinue   # итог прошлой попытки - не результат этой
        $seedArgs = $clientArgs + $credSet + @("/Execute", $epf, "/C", $paramsFile, "/Out", $log)
        $status = Wait-TestClient -Client (Start-TestClient -SessionArgs $seedArgs -Label "Сид") `
            -TimeoutMin $seedTimeoutMin -Label "Сид" -ProgressFile $progressFile -ResultFile $resultFile `
            -RestartMarker $epf
        $result = Get-Content $resultFile -Raw -ErrorAction SilentlyContinue
        if ("$result".Contains("RESULT:")) { $lastResult = "$result" }
        if ("$result".Contains("RESULT: OK")) { $seededOk = $true; $seededWithUser = ($credSet.Count -gt 0); break }
        $tail = (Get-Content $progressFile -Tail 15 -ErrorAction SilentlyContinue) -join " | "
        if ($status -eq "idle" -or $status -eq "timeout") {
            throw "Сид прерван (статус: $status). Хвост прогресса: $tail"
        }
        if ($status -eq "result") {
            break   # сидер отработал и сам сообщил о провале: заход с другими учётными данными ничего не изменит
        }
        Write-Log "Заход сида не удался (статус: $status). Хвост прогресса: $tail" "Yellow"
    }

    # 4. Проверка по факту: сидер пишет итог в seed-result.log РЯДОМ С ПРОФИЛЕМ
    # (Сообщить() не попадает в /Out тонкого клиента; там только системные ошибки).
    $text = Get-Content $log -Raw -ErrorAction SilentlyContinue
    if (-not $seededOk) {
        if ("$text" -match "(?i)ошибка|error") { Write-Host $text -ForegroundColor Red }
        if ($lastResult) {
            Write-Host $lastResult -ForegroundColor Red
            throw "Сид '$Profile' завершился с ошибками (итог и сообщения стадий: $resultFile)"
        }
        throw "Сид '$Profile' не выполнен (нет RESULT: OK в $resultFile). " +
            "Вероятные причины: клиент не вошёл в базу, или сидер прервался до итога."
    }
    if ("$lastResult" -match "(?i)ошибка") {
        Write-Host $lastResult -ForegroundColor Red
        throw "Сид завершился с ошибками (лог: $resultFile)"
    }

    # 5. Пользователь ИБ — только если сид шёл БЕЗ /N (база собиралась без
    #     пользователя: vrunner отсутствовал при build). В штатном порядке пользователь
    #     создан build.ps1 ДО сида, сид идёт под ним и все документы получают его
    #     автором — здесь делать нечего (create-user авторов существующих документов
    #     не переписывает). До завершённой первичной инициализации БСП роли назначить
    #     не может, поэтому fallback только здесь, на инициализированной базе.
    $vrunner = if ($env:V8_VRUNNER) { $env:V8_VRUNNER } else { "vrunner" }
    if ($seededWithUser) {
        Write-Log "Пользователь ИБ '$EntUser' уже был до сида (создан в build.ps1) — автор документов он же" "DarkGray"
    } elseif (Get-Command $vrunner -ErrorAction SilentlyContinue) {
        Write-Log "Создаю пользователя ИБ '$EntUser' (vrunner infobase create-user)"
        & $vrunner infobase create-user --ibconnection "/F$TestBaseDir" $EntUser | Out-Null
        if ($LASTEXITCODE -ne 0) {
            Write-Warning "Не удалось создать пользователя ИБ '$EntUser' (код $LASTEXITCODE). Серверные клиенты с /N будут падать."
        } else {
            Write-Log "Пользователь ИБ '$EntUser' создан" "Green"
        }
    } else {
        Write-Warning "vrunner не найден — пользователь ИБ не создан (см. README: opm install vanessa-runner)."
    }

} finally {
    Start-TestIbsrv
}

Write-Log "Сид '$Profile' выполнен" "Green"
