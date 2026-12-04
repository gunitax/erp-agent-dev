# === Общие параметры пайплайна. Единственное место настроек машины ===
# Секреты и адреса — через переменные окружения (не коммитить!).

# Локальный .env (в корне репо, не коммитится): строки KEY=VALUE, # — комментарий.
# Значения в кавычки не брать. Переменные, уже заданные в окружении, не перекрываем.
# Загружается ДО чтения $env: ниже.
$script:RepoRoot = Split-Path -Parent $PSScriptRoot
$envFile = Join-Path $RepoRoot ".env"
if (Test-Path $envFile) {
    foreach ($line in Get-Content $envFile -Encoding UTF8) {
        $t = $line.Trim()
        if (-not $t -or $t.StartsWith("#")) { continue }
        $i = $t.IndexOf("=")
        if ($i -lt 1) { continue }
        $k = $t.Substring(0, $i).Trim()
        $v = $t.Substring($i + 1).Trim()
        if (-not [Environment]::GetEnvironmentVariable($k)) {
            [Environment]::SetEnvironmentVariable($k, $v)
        }
    }
}

# Каталог bin платформы 8.3.27
$script:V8Bin = if ($env:V8_BIN) { $env:V8_BIN } else { "C:\Program Files\1cv8\8.3.27.xxxx\bin" }

# Тестовая ИБ: серверная на СВОЁМ автономном сервере (см. scripts\ibsrv-test.bat).
# 1541 занят рабочей erp_we — тестовому ibsrv отдали кластер 1551 (диапазон 1660:1691).
$script:Srvr    = "localhost:1551"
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

# === Проверки ===
# Движок YAxUnit: официальный релиз bia-technologies/yaxunit (файл в vendor\yaxunit — в репозитории,
# но вне исходников конфигурации; не выгружать в XML и не править). Версия и sha256 — в AGENTS.md.
$script:YaxunitCfe    = Join-Path $script:RepoRoot "vendor\yaxunit\YAxUnit-25.12.cfe"
$script:YaxunitSha256 = "805A2277C997A3C24BE0B0D080696479E91E4A15ED7E27AAF3991A7346522D70"
$script:YaxunitName   = "YAXUNIT"        # имя расширения движка в базе — как в самом .cfe
# Расширение тестов: отдельное от продуктовых, исходники tests\src (формат выгрузки Конфигуратора).
# build.ps1 загружает его в тестовую базу прямо из файлов.
$script:TestsExtName  = "tests"
$script:TestsExtSrc   = Join-Path $script:RepoRoot "tests\src"

# Vanessa Automation (скилл testing-with-vanessa): обработка из релизов Pr-Mex/vanessa-automation
# (путь можно задать в V8_VANESSA_EPF), пустая база-менеджер пакетного прогона и профиль клиента
# тестирования — на его имя ссылаются сценарии в features\.
$script:VanessaEpf         = if ($env:V8_VANESSA_EPF) { $env:V8_VANESSA_EPF } else { "C:\vanessa\vanessa-automation-single.epf" }
$script:VanessaManagerBase = "Q:\projects\vvp\temp_bases\va-manager"   # пустая файловая база, создаётся при первом прогоне
$script:VanessaProfile     = "erp_test"
$script:VanessaPort        = 48050           # 48000-48049 занимает стек MCP рабочей базы
$script:VanessaPortRange   = "48050-48099"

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
    New-Item $logDir -ItemType Directory -Force | Out-Null
    $log = Join-Path $logDir "designer-$(Get-Date -Format yyyyMMdd-HHmmss).log"

    # Пароль может быть пустым — тогда /P не передаём вовсе
    $creds = @("/N", $ConfUser)
    if ($ConfPass) { $creds += @("/P", $ConfPass) }

    $argsList = @("DESIGNER") + (Get-BaseArgs $Base) + $creds + @("/Out", $log) + $Batch

    Write-Log "DESIGNER $($Batch -join ' ') [база: $Base]"
    & (Join-Path $V8Bin "1cv8.exe") @argsList | Out-Null

    $text = Get-Content $log -Raw -ErrorAction SilentlyContinue
    # /Out может быть пустым даже при успехе; при провале проверка эффекта —
    # на вызывающей стороне (см. dump.ps1). Здесь ловим только слова об ошибке.
    if ($text -match "(?i)ошибка|error") {
        Write-Host $text -ForegroundColor Red
        throw "Конфигуратор сообщил об ошибке (лог: $log)"
    }
    Write-Log "Готово (лог: $log)" "DarkGray"
}
