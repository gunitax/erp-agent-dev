# Сборка сидера: исходники (seeds\src\Seeder, формат выгрузки внешней обработки)
# -> seeds\seeder.epf. Использует vanessa-runner (OneScript).
# Обратная операция: vrunner decompileepf <epf> --ibconnection ... --out seeds\src\Seeder
# Использование: scripts\compile-seeder.ps1 [-IBConnection "/F<база>"]
param(
    # compileepf собирает обработку через ИБ; нужна любая файловая база, где можно
    # создавать внешние обработки. По умолчанию — временная в %TEMP%.
    [string]$IBConnection
)

. (Join-Path $PSScriptRoot "params.ps1")

if (-not $IBConnection) { $IBConnection = "/F$env:TEMP\1c-compile-base" }

$vrunner = if ($env:V8_VRUNNER) { $env:V8_VRUNNER } else { "vrunner" }
if (-not (Get-Command $vrunner -ErrorAction SilentlyContinue)) {
    throw "vrunner не найден. Установите OneScript и vanessa-runner: opm install vanessa-runner"
}

$src = Join-Path $RepoRoot "seeds\src\Seeder"
if (-not (Test-Path $src)) {
    throw "Нет исходников $src. Создайте внешнюю обработку 'Seeder' в конфигураторе и выгрузите её в файлы в этот каталог (см. seeds/README.md)."
}

Write-Log "Сборка сидера ($src -> seeds\seeder.epf), база сборки: $IBConnection"
& $vrunner compileepf $src --ibconnection $IBConnection --out (Join-Path $RepoRoot "seeds\seeder.epf")
if ($LASTEXITCODE -ne 0) { throw "compileepf завершился с кодом $LASTEXITCODE" }
Write-Log "seeder.epf собран" "Green"
