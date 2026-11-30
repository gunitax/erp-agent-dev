# Прогон проверок на тестовой базе: syntax-check / Vanessa-фичи / YAxUnit.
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

$failed = $false

if ($Kind -in @("syntax", "all")) {
    Write-Log "Syntax-check"
    & $vrunner syntax-check --ibconnection $ib --username $EntUser --password $EntPass
    if ($LASTEXITCODE -ne 0) { $failed = $true }
}

if ($Kind -in @("vanessa", "all")) {
    Write-Log "Vanessa-фичи: features\"
    & $vrunner vanessa --path (Join-Path $RepoRoot "features") `
        --ibconnection $ib --username $EntUser --password $EntPass `
        --junitout (Join-Path $RepoRoot "artifacts\vanessa-junit.xml")
    if ($LASTEXITCODE -ne 0) { $failed = $true }
}

if ($Kind -in @("yaxunit", "all")) {
    # TODO(уточнить по testing-with-yaxunit): прогон YAxUnit через runner расширения тестов.
    # Конфиг прогона: tests\yaxunit.json, отчёт -> artifacts\yaxunit-junit.xml.
    # Схема подключения к автономному серверу задаётся в конфиге запуска (tests/README.md).
    Write-Warning "YAxUnit: заготовка — настройте по скиллу testing-with-yaxunit, конфиг: tests\yaxunit.json"
}

if ($failed) { throw "Есть упавшие проверки (артефакты: artifacts\)" }
Write-Log "Проверки пройдены" "Green"
