# === Общие параметры пайплайна. Единственное место настроек машины ===
# Секреты и адреса — через переменные окружения (не коммитить!).

# Каталог bin платформы 8.3.27
$script:V8Bin = if ($env:V8_BIN) { $env:V8_BIN } else { "C:\Program Files\1cv8\8.3.27.xxxx\bin" }

# Тестовая ИБ: серверная на автономном сервере
# TODO(проверить на вашей установке ibsrv): адрес и имя базы
$script:Srvr    = "localhost:1541"
$script:RefName = "erp_test"

# Рабочая база — источник дампа (только для dump.ps1!)
$script:ProdSrvr = $env:V8_PROD_SRV
$script:ProdRef  = $env:V8_PROD_REF

# Учётки
$script:ConfUser = $env:V8_CONF_USER   # конфигуратор
$script:ConfPass = $env:V8_CONF_PASS
$script:EntUser  = $env:V8_ENT_USER    # предприятие (сид/тесты)
$script:EntPass  = $env:V8_ENT_PASS

# Каталог ext/ -> имя расширения в базе (расширение "мрмввп" живёт в каталоге mrmvvp)
$script:Extensions = [ordered]@{
    "we"     = "we"
    "mrmvvp" = "мрмввп"
}
# Новые расширения добавлять сюда (и создать каталог ext/<dir>).

$script:DumpFormat = "Hierarchical"     # иерархическая выгрузка (удобно для diff и bsl-context)
$script:RepoRoot   = Split-Path -Parent $PSScriptRoot

function Write-Log {
    param([string]$m, [string]$Color = "Gray")
    Write-Host "[$(Get-Date -Format HH:mm:ss)] $m" -ForegroundColor $Color
}

function Assert-Env {
    param([string[]]$Need)
    $missing = @()
    foreach ($n in $Need) {
        if (-not [Environment]::GetEnvironmentVariable($n)) { $missing += $n }
    }
    if ($missing) { throw "Не заданы переменные окружения: $($missing -join ', ')." }
}

# Подключение к ИБ для пакетных команд: "prod" или "test"
function Get-BaseArgs {
    param([ValidateSet("prod", "test")][string]$Base = "test")
    if ($Base -eq "prod") {
        if (-not ($ProdSrvr -and $ProdRef)) { throw "Не заданы V8_PROD_SRV / V8_PROD_REF." }
        return @("/S", "$ProdSrvr\$ProdRef")
    }
    return @("/S", "$Srvr\$RefName")
}

# Запуск пакетного конфигуратора + контроль лога.
# Код возврата 1cv8 малоинформативен, поэтому сканируем /Out на ошибки.
function Invoke-Designer {
    param(
        [ValidateSet("prod", "test")][string]$Base = "test",
        [Parameter(Mandatory)][string[]]$Batch
    )
    $logDir = Join-Path $RepoRoot "artifacts"
    New-Item $logDir -Force | Out-Null
    $log = Join-Path $logDir "designer-$(Get-Date -Format yyyyMMdd-HHmmss).log"

    $argsList = @("DESIGNER") + (Get-BaseArgs $Base) +
        @("/N", $ConfUser, "/P", $ConfPass, "/Out", $log) + $Batch

    Write-Log "DESIGNER $($Batch -join ' ') [база: $Base]"
    & (Join-Path $V8Bin "1cv8.exe") @argsList | Out-Null

    $text = Get-Content $log -Raw -ErrorAction SilentlyContinue
    if ($text -match "(?i)ошибка|error") {
        Write-Host $text -ForegroundColor Red
        throw "Конфигуратор сообщил об ошибке (лог: $log)"
    }
    Write-Log "Готово (лог: $log)" "DarkGray"
}
