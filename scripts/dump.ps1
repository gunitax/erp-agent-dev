# Выгрузка ядра и расширений в XML из РАБОЧЕЙ базы (источник — V8_PROD_*).
# Запускать только осознанно: это подключение к рабочей базе.
# Использование: scripts\dump.ps1 [-Commit]
param([switch]$Commit)

. (Join-Path $PSScriptRoot "params.ps1")
Assert-Env @("V8_BIN", "V8_CONF_USER", "V8_CONF_PASS", "V8_PROD_SRV", "V8_PROD_REF")

Write-Log "Источник: рабочая база $ProdSrvr\$ProdRef" "Yellow"

# Ядро
Invoke-Designer -Base prod @(
    "/DumpConfigToFiles", "`"$RepoRoot\config`"",
    "-Format", $DumpFormat, "-force"
)

# Расширения — по одному, ключом -Extension.
# Ключ -AllExtensions НЕ используем: в ряде версий платформы он глючит
# (выгружает основную конфигурацию вместо расширений).
foreach ($dir in $Extensions.Keys) {
    $target = Join-Path $RepoRoot "ext\$dir"
    New-Item $target -Force | Out-Null
    Invoke-Designer -Base prod @(
        "/DumpConfigToFiles", "`"$target`"",
        "-Format", $DumpFormat,
        "-Extension", "`"$($Extensions[$dir])`"",
        "-force"
    )
}

if ($Commit) {
    git -C $RepoRoot add -A
    git -C $RepoRoot commit -m "dump: ядро и расширения из $ProdSrvr\$ProdRef"
    Write-Log "Изменения закоммичены" "Green"
}
Write-Log "Выгрузка завершена" "Green"
