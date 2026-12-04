# Диагностический зонд для тестовой базы: выполняет серверную функцию из BSL-файла
# в сеансе предприятия и печатает её результат. Нужен, когда вопрос вида «что реально
# видит сеанс в метаданных/данных» не закрыть по исходникам — чтобы не вставлять
# временные диагностики в сидер.
#
# Контракт BSL-файла (параметр -Code): в нём определена серверная функция
#   &НаСервере
#   Функция ВыполнитьЗондНаСервере()
#       ...
#       Возврат <строка - текст отчёта>;
#   КонецФункции
# Функция вызывается из формы обработки-зонда сразу после открытия; возвращённая строка
# пишется в artifacts\probe-result.txt, после чего сеанс закрывается сам. Ошибка внутри
# функции тоже попадает в этот файл (текст исключения) - зонд всегда оставляет итог.
#
# Как работает: генерирует исходники внешней обработки Probe (artifacts\probe\src),
# собирает её в .epf через vanessa-runner (как compile-seeder.ps1), останавливает
# тестовый ibsrv (сеанс идёт в файловом режиме - так же, как seed.ps1), запускает
# пакетный тонкий клиент с /Execute, ждёт завершения (либо простоя - клиент висит на
# диалоге, например при ошибке компиляции модуля формы), поднимает ibsrv обратно
# и печатает итог. База тестовая одноразовая, но зонд ничего в ней не меняет,
# пока это не делает сам код зонда.
#
# Использование: scripts\probe.ps1 -Code <файл.bsl> [-TimeoutMin 10] [-Server]
#   -Server    - сеанс через автономный сервер (/S), без остановки ibsrv. По умолчанию сеанс
#                файловый, как у seed.ps1; ключ нужен, чтобы сравнить поведение двух режимов.
#   -BaseDir   - другая файловая база (например, частная копия рабочей - только по разрешению
#                пользователя): сеанс файловый, тестовый ibsrv не трогается, вход под учёткой
#                конфигуратора (V8_CONF_USER) - она заведомо есть в такой базе.
#   -OutFile   - куда писать итог (по умолчанию artifacts\probe-result.txt).
#                Сверка типов: scripts\test.ps1 -Kind metadata (scripts\check-metadata.ps1).

param(
    [Parameter(Mandatory)][string]$Code,   # BSL-файл с функцией ВыполнитьЗондНаСервере
    [int]$TimeoutMin = 10,
    [switch]$Server,
    [string]$BaseDir = "",
    [string]$OutFile = ""
)

. (Join-Path $PSScriptRoot "params.ps1")
Assert-Env @("V8_BIN", "V8_ENT_USER")   # пароль может быть пустым

# ibcmd/vrunner пишут в stdout UTF-8; PS 5.1 декодирует вывод нативных команд
# по [Console]::OutputEncoding (дефолт OEM/cp866 ломает кириллицу).
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# Пути тестового контура - зеркало scripts\ibsrv-test.bat и build.ps1
$foreign      = [bool]$BaseDir
$TestBaseDir  = if ($foreign) { (Resolve-Path -LiteralPath $BaseDir).Path } else { "Q:\projects\vvp\temp_bases\erp_test" }
$IbsrvDataDir = "Q:\projects\vvp\temp_bases\ibsrv-data-test"
$IbsrvPort    = 1551
$DbFile       = Join-Path $TestBaseDir "1Cv8.1CD"

$ArtifactsDir = Join-Path $RepoRoot "artifacts"
$WorkDir      = Join-Path $ArtifactsDir "probe"          # генерируемые исходники + Probe.epf
$SrcDir       = Join-Path $WorkDir "src\Probe"
$ResultFile   = if ($OutFile) { $OutFile } else { Join-Path $ArtifactsDir "probe-result.txt" }
$Utf8Bom      = New-Object System.Text.UTF8Encoding $true

$vrunner = if ($env:V8_VRUNNER) { $env:V8_VRUNNER } else { "vrunner" }
if (-not (Get-Command $vrunner -ErrorAction SilentlyContinue)) {
    throw "vrunner не найден. Установите OneScript и vanessa-runner: opm install vanessa-runner"
}
if (-not (Test-Path -LiteralPath $Code)) { throw "Нет файла зонда: $Code" }
if (-not (Test-Path $DbFile)) { throw "Нет файла базы $DbFile - пересоберите: scripts\build.ps1 -Clean" }
$Code = (Resolve-Path -LiteralPath $Code).Path
$CodeText = [System.IO.File]::ReadAllText($Code, [System.Text.Encoding]::UTF8)
if ($CodeText -notmatch "(?m)^\s*Функция\s+ВыполнитьЗондНаСервере\s*\(") {
    throw "В $Code нет функции 'ВыполнитьЗондНаСервере' (см. контракт в шапке scripts\probe.ps1)"
}

function Write-File {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Text)
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path $dir)) { New-Item $dir -ItemType Directory -Force | Out-Null }
    [System.IO.File]::WriteAllText($Path, $Text, $Utf8Bom)
}

function Test-Port {
    param([string]$HostName = "localhost", [Parameter(Mandatory)][int]$Port)
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $connect = $client.ConnectAsync($HostName, $Port)
        return ($connect.Wait(1000) -and $client.Connected)
    } catch {
        return $false
    } finally {
        $client.Close()
    }
}

# Остановить ТЕСТОВЫЙ ibsrv (по командной строке: по образу убивать нельзя - тот же
# образ обслуживает рабочую erp_we). См. build.ps1, Stop-TestIbsrv.
function Stop-TestIbsrv {
    $proc = Get-CimInstance Win32_Process -Filter "name='ibsrv.exe'" |
        Where-Object { $_.CommandLine -like "*$IbsrvDataDir*" -or $_.CommandLine -like "*$TestBaseDir*" }
    if ($proc) {
        Write-Log "Останавливаю тестовый ibsrv (PID $($proc.ProcessId)) - зонд идёт в файловом режиме"
        Stop-Process -Id $proc.ProcessId -Force
    } else {
        Write-Log "Тестовый ibsrv не запущен - база свободна" "DarkGray"
    }
    $deadline = (Get-Date).AddSeconds(30)
    while ((Get-Date) -lt $deadline) {
        if (-not (Test-Port -Port $IbsrvPort)) { return }
        Start-Sleep -Seconds 1
    }
    throw "Порт $IbsrvPort не освободился за 30 секунд - его держит посторонний процесс."
}

# Запустить тестовый ibsrv снова (через scripts\ibsrv-test.bat; вывод - в артефакты).
function Start-TestIbsrv {
    $bat    = Join-Path $PSScriptRoot "ibsrv-test.bat"
    $outLog = Join-Path $ArtifactsDir "ibsrv-test.log"
    $errLog = Join-Path $ArtifactsDir "ibsrv-test.err.log"
    Write-Log "Запускаю тестовый ibsrv ($bat)"
    Start-Process cmd.exe -ArgumentList "/c", "`"$bat`"" -WindowStyle Hidden `
        -RedirectStandardOutput $outLog -RedirectStandardError $errLog
    $deadline = (Get-Date).AddSeconds(60)
    while ((Get-Date) -lt $deadline) {
        if (Test-Port -Port $IbsrvPort) {
            Write-Log "Тестовый ibsrv поднялся (порт $IbsrvPort)" "Green"
            return
        }
        Start-Sleep -Seconds 1
    }
    $tail = (Get-Content $outLog -Tail 15 -ErrorAction SilentlyContinue) -join " | "
    throw "Тестовый ibsrv не открыл порт $IbsrvPort за 60 секунд. Хвост лога: $tail"
}

# Ждать клиента до $TimeoutMin; возвращает статус:
#   exited  - сеанс завершился сам (нормальное завершение зонда)
#   idle    - 90 секунд без нагрузки на процессор: клиент ждёт скрытый диалог
#   timeout - истекло $TimeoutMin
# Оставшегося клиента закрывает принудительно.
function Wait-ProbeClient {
    param([System.Diagnostics.Process]$Client, [int]$TimeoutMin)
    $deadline = (Get-Date).AddMinutes($TimeoutMin)
    $lastCpu = 0.0
    $lastCpuTime = Get-Date
    $status = "timeout"
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 3
        if ($Client.HasExited) { $status = "exited"; break }
        try { $cpu = $Client.TotalProcessorTime.TotalSeconds } catch { $status = "exited"; break }
        if ($cpu -gt ($lastCpu + 0.5)) {
            $lastCpu = $cpu
            $lastCpuTime = Get-Date
        } elseif (((Get-Date) - $lastCpuTime).TotalSeconds -gt 90) {
            $status = "idle"
            break
        }
    }
    if (-not $Client.HasExited) {
        Stop-Process -Id $Client.Id -Force -ErrorAction SilentlyContinue
        Write-Log "Клиент $($Client.Id) закрыт принудительно (статус: $status)" "Yellow"
    }
    return $status
}

# === 1. Исходники обработки-зонда (генерируются заново при каждом запуске) ===
New-Item $ArtifactsDir -ItemType Directory -Force | Out-Null
if (Test-Path $WorkDir) { Remove-Item $WorkDir -Recurse -Force }

$ns = 'xmlns="http://v8.1c.ru/8.3/MDClasses" xmlns:app="http://v8.1c.ru/8.2/managed-application/core" xmlns:cfg="http://v8.1c.ru/8.1/data/enterprise/current-config" xmlns:cmi="http://v8.1c.ru/8.2/managed-application/cmi" xmlns:ent="http://v8.1c.ru/8.1/data/enterprise" xmlns:lf="http://v8.1c.ru/8.2/managed-application/logform" xmlns:style="http://v8.1c.ru/8.1/data/ui/style" xmlns:sys="http://v8.1c.ru/8.1/data/ui/fonts/system" xmlns:v8="http://v8.1c.ru/8.1/data/core" xmlns:v8ui="http://v8.1c.ru/8.1/data/ui" xmlns:web="http://v8.1c.ru/8.1/data/ui/colors/web" xmlns:win="http://v8.1c.ru/8.1/data/ui/colors/windows" xmlns:xen="http://v8.1c.ru/8.3/xcf/enums" xmlns:xpr="http://v8.1c.ru/8.3/xcf/predef" xmlns:xr="http://v8.1c.ru/8.3/xcf/readable" xmlns:xs="http://www.w3.org/2001/XMLSchema" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"'

# Структура - как у seeds\src\Seeder (ExternalDataProcessor с одной управляемой формой),
# идентификаторы фиксированные: обработка пересобирается целиком, ссылок на неё нет.
Write-File "$SrcDir\Probe.xml" @"
<?xml version="1.0" encoding="UTF-8"?>
<MetaDataObject $ns version="2.4">
	<ExternalDataProcessor uuid="6f1e2d3c-4b5a-49c8-8d7e-9f0a1b2c3d4e">
		<InternalInfo>
			<xr:ContainedObject>
				<xr:ClassId>c3831ec8-d8d5-4f93-8a22-f9bfae07327f</xr:ClassId>
				<xr:ObjectId>2a3b4c5d-6e7f-48a9-b0c1-d2e3f4a5b6c7</xr:ObjectId>
			</xr:ContainedObject>
			<xr:GeneratedType name="ExternalDataProcessorObject.Probe" category="Object">
				<xr:TypeId>3c4d5e6f-7a8b-49c0-a1b2-c3d4e5f6a7b8</xr:TypeId>
				<xr:ValueId>4d5e6f7a-8b9c-4a1b-b2c3-d4e5f6a7b8c9</xr:ValueId>
			</xr:GeneratedType>
		</InternalInfo>
		<Properties>
			<Name>Probe</Name>
			<Synonym>
				<v8:item>
					<v8:lang>ru</v8:lang>
					<v8:content>Probe - диагностический зонд</v8:content>
				</v8:item>
			</Synonym>
			<Comment/>
			<DefaultForm>ExternalDataProcessor.Probe.Form.Форма</DefaultForm>
			<AuxiliaryForm/>
		</Properties>
		<ChildObjects>
			<Form>Форма</Form>
		</ChildObjects>
	</ExternalDataProcessor>
</MetaDataObject>
"@

Write-File "$SrcDir\Probe\Forms\Форма.xml" @"
<?xml version="1.0" encoding="UTF-8"?>
<MetaDataObject $ns version="2.4">
	<Form uuid="5e6f7a8b-9c0d-4b2c-c3d4-e5f6a7b8c9d0">
		<Properties>
			<Name>Форма</Name>
			<Synonym>
				<v8:item>
					<v8:lang>ru</v8:lang>
					<v8:content>Форма</v8:content>
				</v8:item>
			</Synonym>
			<Comment/>
			<FormType>Managed</FormType>
			<IncludeHelpInContents>false</IncludeHelpInContents>
			<UsePurposes>
				<v8:Value xsi:type="app:ApplicationUsePurpose">PersonalComputer</v8:Value>
			</UsePurposes>
			<ExtendedPresentation/>
		</Properties>
	</Form>
</MetaDataObject>
"@

Write-File "$SrcDir\Probe\Forms\Форма\Ext\Form.xml" @"
<?xml version="1.0" encoding="UTF-8"?>
<Form xmlns="http://v8.1c.ru/8.3/xcf/logform" xmlns:app="http://v8.1c.ru/8.2/managed-application/core" xmlns:cfg="http://v8.1c.ru/8.1/data/enterprise/current-config" xmlns:dcscor="http://v8.1c.ru/8.1/data-composition-system/core" xmlns:dcsset="http://v8.1c.ru/8.1/data-composition-system/settings" xmlns:ent="http://v8.1c.ru/8.1/data/enterprise" xmlns:lf="http://v8.1c.ru/8.2/managed-application/logform" xmlns:style="http://v8.1c.ru/8.1/data/ui/style" xmlns:sys="http://v8.1c.ru/8.1/data/ui/fonts/system" xmlns:v8="http://v8.1c.ru/8.1/data/core" xmlns:v8ui="http://v8.1c.ru/8.1/data/ui" xmlns:web="http://v8.1c.ru/8.1/data/ui/colors/web" xmlns:win="http://v8.1c.ru/8.1/data/ui/colors/windows" xmlns:xr="http://v8.1c.ru/8.3/xcf/readable" xmlns:xs="http://www.w3.org/2001/XMLSchema" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" version="2.4">
	<Title>
		<v8:item>
			<v8:lang>ru</v8:lang>
			<v8:content>Probe - диагностический зонд</v8:content>
		</v8:item>
	</Title>
	<AutoCommandBar name="ФормаКоманднаяПанель" id="-1"/>
	<Events>
		<Event name="OnOpen">ПриОткрытии</Event>
	</Events>
	<Attributes>
		<Attribute name="Объект" id="1">
			<Type>
				<v8:Type>cfg:ExternalDataProcessorObject.Probe</v8:Type>
			</Type>
			<MainAttribute>true</MainAttribute>
		</Attribute>
	</Attributes>
</Form>
"@

# Клиентская часть модуля формы; серверную (функцию зонда) дописывает -Code.
# Результат пишет сервер: в файловой базе это та же машина (как лог сида).
$formModule = @"
////////////////////////////////////////////////////////////////////////////////
// Модуль формы обработки-зонда. ГЕНЕРИРУЕТСЯ scripts\probe.ps1 - не править здесь:
// клиентская часть всегда эта, серверная берётся из файла параметра -Code.
// Пакетный запуск: 1cv8c ENTERPRISE /F <база> /Execute Probe.epf /C<файл-результат>
////////////////////////////////////////////////////////////////////////////////

&НаКлиенте
Процедура ПриОткрытии(Отказ)

	ТекстЗонда = "";
	Попытка
		ТекстЗонда = ВыполнитьЗондНаСервере();
	Исключение
		ТекстЗонда = "ОШИБКА ЗОНДА: " + ПодробноеПредставлениеОшибки(ИнформацияОбОшибке());
	КонецПопытки;

	Попытка
		ЗаписатьРезультатНаСервере(СокрЛП(ПараметрЗапуска), ТекстЗонда);
	Исключение
		Сообщить("Зонд: не удалось записать результат: " + ПодробноеПредставлениеОшибки(ИнформацияОбОшибке()));
	КонецПопытки;
	ЗавершитьРаботуСистемы(Ложь);

КонецПроцедуры

&НаСервере
Процедура ЗаписатьРезультатНаСервере(ПутьКРезультату, ТекстЗонда)

	ТекстДокумент = Новый ТекстовыйДокумент;
	ТекстДокумент.УстановитьТекст(ТекстЗонда);
	ТекстДокумент.Записать(ПутьКРезультату, КодировкаТекста.UTF8);

КонецПроцедуры

"@
Write-File "$SrcDir\Probe\Forms\Форма\Ext\Form\Module.bsl" ($formModule + "`r`n" + $CodeText)

# === 2. Сборка .epf (vanessa-runner 3.x: SRC - последний позиционный, --out - каталог) ===
$compileBase = "/F$env:TEMP\1c-compile-base"   # та же база сборки, что у compile-seeder.ps1
Write-Log "Собираю зонд: $Code -> $WorkDir (база сборки: $compileBase)"
& $vrunner epf compile --ibconnection $compileBase --out $WorkDir $SrcDir
if ($LASTEXITCODE -ne 0) { throw "vrunner epf compile завершился с кодом $LASTEXITCODE" }
$epf = Get-ChildItem $WorkDir -Filter *.epf | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $epf -or $epf.Length -le 0) { throw "После 'vrunner epf compile' в $WorkDir нет собранной обработки" }
Write-Log "$($epf.Name) собран ($($epf.Length) байт)" "Green"

# === 3. Сеанс: файловый режим (ibsrv останавливается на время зонда) или серверный (-Server) ===
Remove-Item $ResultFile -Force -ErrorAction SilentlyContinue   # не читать чужой итог
$log = Join-Path $ArtifactsDir "probe-$(Get-Date -Format yyyyMMdd-HHmmss).log"
$creds = if ($foreign) { @("/N", $ConfUser) } else { @("/N", $EntUser) }
if ($foreign -and $ConfPass) { $creds += @("/P", $ConfPass) }
if (-not $foreign -and $EntPass) { $creds += @("/P", $EntPass) }
$connection = if ($Server) { @("/S", "$Srvr\$RefName") } else { @("/F", $TestBaseDir) }
$clientArgs = @("ENTERPRISE", "/DisableStartupDialogs", "/DisableStartupMessages") + $connection + `
    $creds + @("/Execute", $epf.FullName, "/C", $ResultFile, "/Out", $log)

if (-not $Server -and -not $foreign) { Stop-TestIbsrv }
try {
    $client = Start-Process -FilePath (Join-Path $V8Bin "1cv8c.exe") -ArgumentList $clientArgs -PassThru
    Write-Log "Клиент запущен (PID $($client.Id), $(if ($Server) { 'серверный' } else { 'файловый' }) сеанс; лог: $log)" "DarkGray"
    $status = Wait-ProbeClient -Client $client -TimeoutMin $TimeoutMin
} finally {
    if (-not $Server -and -not $foreign) { Start-TestIbsrv }   # база должна остаться доступной для тестов, чем бы ни кончился зонд
}

# === 4. Итог ===
$result = Get-Content $ResultFile -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
if ($status -ne "exited") {
    Get-Content $log -ErrorAction SilentlyContinue | Where-Object { $_ } | Select-Object -Last 20 | ForEach-Object { Write-Host $_ }
    throw "Зонд не завершился (статус: $status; лог клиента: $log). Итог, если успел записать: $result"
}
if (-not $result) { throw "Зонд завершился, но не записал итог в $ResultFile (лог клиента: $log)" }
Write-Host $result
if ($result -match "^ОШИБКА ЗОНДА") { throw "Зонд упал внутри функции (итог: $ResultFile)" }
Write-Log "Зонд выполнен (итог: $ResultFile)" "Green"
