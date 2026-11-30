# Прогон проверок на тестовой базе: syntax-check / Vanessa-фичи / YAxUnit.
# vanessa-runner 3.x: validate syntax-check, test vanessa, test yaxunit.
# Использование: scripts\test.ps1 -Kind syntax|vanessa|yaxunit|all
param(
    [ValidateSet("syntax", "vanessa", "yaxunit", "all")][string]$Kind = "all"
)

. (Join-Path $PSScriptRoot "params.ps1")
Assert-Env @("V8_BIN", "V8_ENT_USER")   # пароль может быть пустым

$vrunner = if ($env:V8_VRUNNER) { $env:V8_VRUNNER } else { "vrunner" }
if (-not (Get-Command $vrunner -ErrorAction SilentlyContinue)) {
    throw "vrunner не найден. Установите OneScript и vanessa-runner: opm install vanessa-runner"
}

New-Item (Join-Path $RepoRoot "artifacts") -ItemType Directory -Force | Out-Null
$ib = "/S$Srvr\$RefName"

# Общие опции подключения 3.x (--username/--password заменены на --db-user/--db-pwd).
# Пустой пароль НЕ передаём вовсе — пустая --db-pwd ломает парсинг аргументов.
$connArgs = @("--ibconnection", $ib, "--db-user", $EntUser)
if ($EntPass) { $connArgs += @("--db-pwd", $EntPass) }

$failed = $false

if ($Kind -in @("syntax", "all")) {
    Write-Log "Syntax-check"
    & $vrunner validate syntax-check @connArgs `
        --report-format junit --report-path (Join-Path $RepoRoot "artifacts\syntax-junit.xml")
    if ($LASTEXITCODE -ne 0) { $failed = $true }
}

if ($Kind -in @("vanessa", "all")) {
    Write-Log "Vanessa-фичи: features\"
    & $vrunner test vanessa --feature-path (Join-Path $RepoRoot "features") @connArgs `
        --report-format junit --report-path (Join-Path $RepoRoot "artifacts\vanessa-junit.xml")
    if ($LASTEXITCODE -ne 0) { $failed = $true }
}

if ($Kind -in @("yaxunit", "all")) {
    # Нативная поддержка в 3.x: vrunner test yaxunit. Конфиг tests\yaxunit.json
    # используется как есть (--yaxunit-config); --report-format/--report-path
    # перекрывают путь отчёта из конфига. Формат junit — единственный, по которому
    # runner сам разбирает итог и возвращает ненулевой код при провале тестов.
    Write-Log "YAxUnit (конфиг: tests\yaxunit.json)"
    & $vrunner test yaxunit --yaxunit-config (Join-Path $RepoRoot "tests\yaxunit.json") @connArgs `
        --report-format junit --report-path (Join-Path $RepoRoot "artifacts\yaxunit-junit.xml")
    if ($LASTEXITCODE -ne 0) { $failed = $true }
}

if ($failed) { throw "Есть упавшие проверки (артефакты: artifacts\)" }
Write-Log "Проверки пройдены" "Green"
