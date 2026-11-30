# Выгрузка ядра и расширений в XML из РАБОЧЕЙ базы (источник — V8_PROD_*).
# Запускать только осознанно: это подключение к рабочей базе.
# Использование: scripts\dump.ps1 [-Commit]
param([switch]$Commit)

. (Join-Path $PSScriptRoot "params.ps1")
Assert-Env @("V8_BIN", "V8_CONF_USER", "V8_PROD_SRV", "V8_PROD_REF")   # пароль может быть пустым

Write-Log "Источник: рабочая база $ProdSrvr\$ProdRef" "Yellow"

# 1cv8 при провале может вернуть 0 и не написать ничего в /Out,
# поэтому успех каждой операции проверяем по факту выгрузки.

# Ядро. Путь БЕЗ зашитых кавычек: PS 5.1 передаёт их 1cv8 буквально
# (аргументы с пробелами он закавычит сам).
Invoke-Designer -Base prod @(
    "/DumpConfigToFiles", "$RepoRoot\config",
    "-Format", $DumpFormat, "-force"
)
if (-not (Test-Path (Join-Path $RepoRoot "config\Configuration.xml"))) {
    throw "Ядро не выгружено: в config\ нет Configuration.xml (см. artifacts\designer-*.log)"
}

# Расширения — по одному, ключом -Extension.
# Ключ -AllExtensions НЕ используем: в ряде версий платформы он глючит
# (выгружает основную конфигурацию вместо расширений).
foreach ($dir in $Extensions.Keys) {
    $target = Join-Path $RepoRoot "ext\$dir"
    New-Item $target -ItemType Directory -Force | Out-Null
    Invoke-Designer -Base prod @(
        "/DumpConfigToFiles", "$target",
        "-Format", $DumpFormat,
        "-Extension", $Extensions[$dir],
        "-force"
    )
    if (-not (Test-Path (Join-Path $target "Configuration.xml"))) {
        throw "Расширение '$($Extensions[$dir])' не выгружено (см. artifacts\designer-*.log)"
    }
}

if ($Commit) {
    git -C $RepoRoot add -A
    git -C $RepoRoot commit -m "dump: ядро и расширения из $ProdSrvr\$ProdRef"
    Write-Log "Изменения закоммичены" "Green"
}
Write-Log "Выгрузка завершена" "Green"
