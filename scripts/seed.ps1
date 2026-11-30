# Сидинг тестовой базы: запуск seeder.epf в пакетном режиме предприятия.
# Обработка (в отличие от клиента тестирования) и создаёт объекты, и ПРОВОДИТ
# документы (остатки, взаиморасчёты), без GUI.
# Использование: scripts\seed.ps1 -Profile minimal|full
param(
    [ValidateSet("minimal", "full")][string]$Profile = "minimal"
)

. (Join-Path $PSScriptRoot "params.ps1")
Assert-Env @("V8_BIN", "V8_ENT_USER")   # пароль может быть пустым

$epf = Join-Path $RepoRoot "seeds\seeder.epf"
if (-not (Test-Path $epf)) {
    throw "Нет seeds\seeder.epf — соберите сидер: scripts\compile-seeder.ps1 (исходник: seeds\src\Seeder)"
}

$paramsFile = Join-Path $RepoRoot "seeds\params\$Profile.json"
$logDir = Join-Path $RepoRoot "artifacts"
New-Item $logDir -ItemType Directory -Force | Out-Null
$log = Join-Path $logDir "seed-$Profile-$(Get-Date -Format yyyyMMdd-HHmmss).log"

Write-Log "Сид '$Profile' -> $Srvr\$RefName (лог: $log)"
# Пароль может быть пустым — тогда /P не передаём вовсе
$creds = @("/N", $EntUser)
if ($EntPass) { $creds += @("/P", $EntPass) }
# Строка подключения через /IBConnectionString: против автономного сервера форма /S
# упирается в редирект кластера на машинное имя (snbook) и падает («не является
# адресом кластера»); /IBConnectionString работает — проверено скиллом ibsrv.
$ibConn = "Srvr=$Srvr;Ref=$RefName;Usr=$EntUser;"
if ($EntPass) { $ibConn = "Srvr=$Srvr;Ref=$RefName;Usr=$EntUser;Pwd=$EntPass;" }
& (Join-Path $V8Bin "1cv8.exe") ENTERPRISE `
    /IBConnectionString $ibConn @creds `
    /Execute $epf /C $paramsFile /Out $log | Out-Null

# Сидер обязан писать в лог итог; ошибки помечать словом "Ошибка" (см. seeds/README.md).
# 1cv8 при невозможности подключиться может не записать в /Out НИЧЕГО и вернуть 0 —
# поэтому успех проверяем по маркеру завершения из самого сидера.
$text = Get-Content $log -Raw -ErrorAction SilentlyContinue
if (-not ("$text".Contains("Сид '$Profile' завершен"))) {
    if ("$text" -match "(?i)ошибка|error") { Write-Host $text -ForegroundColor Red }
    throw "Сид '$Profile' не подтвердил завершение в логе (нет маркера 'Сид ... завершен': $log). " +
        "Вероятные причины: клиент не смог подключиться к базе, упал на диалоге, или сидер прервался до итога."
}
if ($text -match "(?i)ошибка|error") {
    Write-Host $text -ForegroundColor Red
    throw "Сид завершился с ошибками (лог: $log)"
}
Write-Log "Сид '$Profile' выполнен" "Green"
