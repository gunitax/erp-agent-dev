# Сидинг тестовой базы: запуск seeder.epf в пакетном режиме предприятия.
# Обработка (в отличие от клиента тестирования) и создаёт объекты, и ПРОВОДИТ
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

# 2. Сид файловым клиентом (/F). Два попытки подключения: свежая база ещё
#    БЕЗ пользователей ИБ — явный /N там вызывает диалог и молчаливую смерть,
#    поэтому первый заход БЕЗ /N; после создания пользователя (шаг 4а) заход с /N.
# Пароль может быть пустым — /P не передаём вовсе.
$argSets = @(
    @(),
    @("/N", $EntUser)
)
if ($EntPass) {
    $argSets[1] = @("/N", $EntUser, "/P", $EntPass)
}

$seededOk = $false
foreach ($credSet in $argSets) {
    Write-Log "Заход сида: $(if ($credSet.Count -gt 0) { 'с /N ' + $EntUser } else { 'без /N (база без пользователей)' })"
    & (Join-Path $V8Bin "1cv8c.exe") ENTERPRISE `
        /DisableStartupDialogs /DisableStartupMessages `
        /F "$TestBaseDir" @credSet `
        /Execute $epf /C $paramsFile /Out $log | Out-Null
    $result = Get-Content $resultFile -Raw -ErrorAction SilentlyContinue
    if ("$result".Contains("RESULT: OK")) { $seededOk = $true; break }
}

# 3. Проверка по факту: сидер пишет итог в seed-result.log РЯДОМ С ПРОФИЛЕМ
# (Сообщить() не попадает в /Out тонкого клиента; там только системные ошибки).
$text = Get-Content $log -Raw -ErrorAction SilentlyContinue
$result = Get-Content $resultFile -Raw -ErrorAction SilentlyContinue
if (-not $seededOk) {
    if ("$text" -match "(?i)ошибка|error") { Write-Host $text -ForegroundColor Red }
    if ("$result" -match "(?i)ошибка") { Write-Host $result -ForegroundColor Red }
    throw "Сид '$Profile' не подтвердил завершение (нет RESULT: OK в $resultFile). " +
        "Вероятные причины: клиент погас на диалоге авторизации/подключения, или сидер прервался до итога."
}
if ("$result" -match "(?i)ошибка") {
    Write-Host $result -ForegroundColor Red
    throw "Сид завершился с ошибками (лог: $resultFile)"
}

# 4а. Пользователь ИБ: создаём ТОЛЬКО ПОСЛЕ завершённой инициализации (первый
#     сеанс сида её доделывает). До неё БСП не может назначить роли — пользователь
#     выйдет без прав и заблокирует все сеансы. Роли по умолчанию vrunner:
#     ПолныеПрава + АдминистраторСистемы.
$vrunner = if ($env:V8_VRUNNER) { $env:V8_VRUNNER } else { "vrunner" }
if (Get-Command $vrunner -ErrorAction SilentlyContinue) {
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

# 4. Поднять тестовый ibsrv снова (серверный режим для клиентов/Vanessa)
Write-Log "Запускаю тестовый ibsrv (scripts\ibsrv-test.bat)"
Start-Process cmd.exe -ArgumentList "/c", "`"$(Join-Path $PSScriptRoot "ibsrv-test.bat")`" >> C:\temp\ibsrv-test-console.log 2>&1" -WindowStyle Hidden
$deadline = (Get-Date).AddSeconds(90)
while ((Get-Date) -lt $deadline) {
    if (Test-Port -Port $IbsrvPort) {
        Write-Log "Тестовый ibsrv поднялся (порт $IbsrvPort)" "Green"
        break
    }
    Start-Sleep -Seconds 2
}
if (-not (Test-Port -Port $IbsrvPort)) {
    throw "Тестовый ibsrv не открыл порт $IbsrvPort за 90 секунд (лог: C:\temp\ibsrv-test-console.log)"
}

Write-Log "Сид '$Profile' выполнен" "Green"
