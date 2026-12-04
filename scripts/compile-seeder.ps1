# Сборка сидера: исходники (seeds\src\Seeder, формат выгрузки внешней обработки)
# -> seeds\<ИмяОбработки>.epf (обычно seeder.epf). Использует vanessa-runner 3.x (OneScript).
# Обратная операция: vrunner epf decompile <epf> --ibconnection ... --out seeds\src\Seeder
# (в vanessa-runner 3.x команды compileepf/decompileepf заменены на epf compile / epf decompile).
# Использование: scripts\compile-seeder.ps1 [-IBConnection "/F<база>"]
param(
    # epf compile собирает обработку через ИБ; нужна любая файловая база, где можно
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

# vanessa-runner 3.x: --out принимает КАТАЛОГ, в который кладётся <ИмяОбработки>.epf
$outDir = Join-Path $RepoRoot "seeds"

Write-Log "Сборка сидера ($src -> $outDir), база сборки: $IBConnection"
# vrunner пишет в stdout UTF-8, а PS 5.1 декодирует перехваченный вывод нативных команд по
# [Console]::OutputEncoding (дефолт cp866 даёт «╨Ш╨Э...»); без перехвата вывод вообще идёт
# мимо PowerShell. Поэтому вывод собирается и печатается только при сбое; то же в build.ps1.
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
# vrunner 3.x: позиционный аргумент (SRC) должен идти ПОСЛЕДНИМ — иначе «ошибка чтения параметров команды»
$out = & $vrunner epf compile --ibconnection $IBConnection --out $outDir $src 2>&1
if ($LASTEXITCODE -ne 0) {
    $out | ForEach-Object { Write-Log "    $_" "DarkGray" }
    throw "vrunner epf compile завершился с кодом $LASTEXITCODE"
}

# Имя файла даёт сама обработка (seeder.epf / Seeder.epf) — ищем любой .epf в seeds\.
$epf = Get-ChildItem $outDir -Filter *.epf | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $epf) { throw "После 'vrunner epf compile' в $outDir нет ни одного .epf" }
if ($epf.Length -le 0) { throw "Собранный $($epf.Name) в $outDir пустой (0 байт)" }
Write-Log "$($epf.Name) собран ($($epf.Length) байт)" "Green"
