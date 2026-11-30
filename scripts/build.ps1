# Сборка тестовой ИБ из выгрузки: ядро -> расширения -> применение к БД.
# По умолчанию инкрементально на живой базе; -Clean — инструкция по пересозданию.
# Использование: scripts\build.ps1 [-Clean] [-Strict]
param(
    [switch]$Clean,
    [switch]$Strict   # предупреждения обновления БД считать ошибками
)

. (Join-Path $PSScriptRoot "params.ps1")
Assert-Env @("V8_BIN", "V8_CONF_USER")   # пароль может быть пустым

if ($Clean) {
    # Пересоздание ИБ на автономном сервере (8.3.22+):
    # TODO(уточнить по вашей установке): остановить ibsrv, удалить каталог базы,
    # запустить ibsrv заново (--dir <каталог>), после чего эта база пуста.
    # Штатный CREATEINFOBASE для автономного сервера не требуется — базу создаёт ibsrv.
    Write-Warning "-Clean: пересоздайте ИБ автономного сервера вручную и повторите сборку без -Clean."
    return
}

# 1. Ядро. Путь БЕЗ зашитых кавычек: PS 5.1 передаёт их 1cv8 буквально.
Invoke-Designer -Base test @(
    "/LoadConfigFromFiles", "$RepoRoot\config"
)

# 2. Расширения
foreach ($dir in $Extensions.Keys) {
    Invoke-Designer -Base test @(
        "/LoadConfigFromFiles", (Join-Path $RepoRoot "ext\$dir"),
        "-Extension", $Extensions[$dir]
    )
}

# 3. Применение к базе данных
$upd = @("/UpdateDBCfg")
if ($Strict) { $upd += "-WarningsAsErrors" }
Invoke-Designer -Base test $upd

# TODO(проверить после первой сборки): состояние расширений после пакетной загрузки.
# Перехваты форм не работают, если у расширения включён "Безопасный режим".
# Проверяется в конфигураторе (свойства расширения) или прогоном smoke-фичи из features/.
Write-Log "Сборка завершена: $Srvr\$RefName" "Green"
