# Сверка «сеанс против исходников» для планов видов характеристик (ПВХ) и определяемых типов:
# состав типов каждого объекта в работающем сеансе (artifacts\probe-result.txt - отчёт зонда
# scripts\probes\pvh-types.bsl, его запускает scripts\probe.ps1) сравнивается с тем, что должно
# получиться из XML: собственные типы объекта в ядре (config\) плюс расширение типа из каждого
# расширения (ext\*\ChartsOfCharacteristicTypes, ext\*\DefinedTypes).
#
# Зачем: применённое расширение может незаметно «наградить» заимствованный ПВХ чужим составом
# типов - сохранённое расширение при этом чистое, а в сеансе (например) СтатьиРасходов получают
# Число/Строку/Дату/Булево, и проведение документов падает на «Неверные параметры "-"»
# (РегистрНакопления.СебестоимостьТоваров). Такая порча видна только в сеансе.
#
# Код возврата: 0 - расхождений нет, 1 - есть (печатаются построчно: что добавилось, что пропало).
# Использование: scripts\check-metadata.ps1 [-ResultFile <файл>]
#                обычно - scripts\test.ps1 -Kind metadata (сам запускает зонд и сверку).
param([string]$ResultFile = "")

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$root = Split-Path -Parent $PSScriptRoot
if ($ResultFile -eq "") { $ResultFile = Join-Path $root 'artifacts\probe-result.txt' }
if (-not (Test-Path $ResultFile)) { throw "Нет отчёта зонда: $ResultFile (запустите scripts\probe.ps1 -Code scripts\probes\pvh-types.bsl)" }
$session = Get-Content -Encoding UTF8 $ResultFile

# Префиксы типов в XML (config\, ext\) -> русские имена, как их печатает зонд (ПолноеИмя()
# объекта метаданных или имя примитивного типа).
$prefix = @{
    'CatalogRef' = 'Справочник'; 'DocumentRef' = 'Документ'; 'EnumRef' = 'Перечисление'
    'ChartOfCharacteristicTypesRef' = 'ПланВидовХарактеристик'; 'ChartOfAccountsRef' = 'ПланСчетов'
    'ChartOfCalculationTypesRef' = 'ПланВидовРасчета'; 'BusinessProcessRef' = 'БизнесПроцесс'
    'TaskRef' = 'Задача'; 'ExchangePlanRef' = 'ПланОбмена'
    'CatalogObject' = 'Справочник'; 'DocumentObject' = 'Документ'
    'ChartOfCharacteristicTypesObject' = 'ПланВидовХарактеристик'; 'ChartOfAccountsObject' = 'ПланСчетов'
    'BusinessProcessObject' = 'БизнесПроцесс'; 'TaskObject' = 'Задача'; 'ExchangePlanObject' = 'ПланОбмена'
    # Наборы записей и менеджеры значения: НайтиПоТипу в сеансе даёт сам регистр/константу
    'AccountingRegisterRecordSet' = 'РегистрБухгалтерии'; 'AccumulationRegisterRecordSet' = 'РегистрНакопления'
    'InformationRegisterRecordSet' = 'РегистрСведений'; 'ConstantValueManager' = 'Константа'
    'xs:boolean' = 'Булево'; 'xs:decimal' = 'Число'; 'xs:string' = 'Строка'; 'xs:dateTime' = 'Дата'
    'xs:hexBinary' = 'ДвоичныеДанные'; 'UUID' = 'Уникальный идентификатор'   # v8:UUID зонд печатает как Строка(Тип)
}
function ConvertFrom-Cfg([string]$name) {
    $name = $name -replace '^(cfg|v8):', ''   # v8:UUID зонд печатает как Строка(Тип) = «UUID»
    if ($prefix.ContainsKey($name)) { return $prefix[$name] }
    $i = $name.IndexOf('.')
    if ($i -lt 1) { return $name }
    $head = $name.Substring(0, $i); $tail = $name.Substring($i + 1)
    if ($prefix.ContainsKey($head)) { return $prefix[$head] + '.' + $tail }
    return $name
}

# Типы объекта в одном XML-файле: все <v8:Type> до <ChildObjects> - для файла ядра это
# собственный тип объекта, для файла расширения - добавляемые типы (внутри ExtendValue
# у заимствованного объекта либо целиком у собственного объекта расширения).
function Get-XmlTypes([string]$file) {
    $text = [System.IO.File]::ReadAllText($file, [System.Text.Encoding]::UTF8)
    $cut = $text.IndexOf('<ChildObjects>'); if ($cut -lt 0) { $cut = $text.Length }
    $props = $text.Substring(0, $cut)
    $types = @(); $sets = @()
    foreach ($m in [regex]::Matches($props, '<v8:Type>([^<]+)</v8:Type>')) { $types += ConvertFrom-Cfg $m.Groups[1].Value }
    foreach ($m in [regex]::Matches($props, '<v8:TypeSet>([^<]+)</v8:TypeSet>')) { $sets += $m.Groups[1].Value }
    [pscustomobject]@{ Types = $types; Sets = $sets }
}

$kinds = @(
    @{ Tag = 'ПВХ'; Item = 'ТИП'; CoreDir = 'ChartsOfCharacteristicTypes' },
    @{ Tag = 'ОПР'; Item = 'ОТИП'; CoreDir = 'DefinedTypes' }
)
$extDirs = @{}
foreach ($e in (Get-ChildItem (Join-Path $root 'ext') -Directory | Sort-Object Name)) {
    foreach ($k in $kinds) {
        $d = Join-Path $e.FullName $k.CoreDir
        if (Test-Path $d) {
            if (-not $extDirs.ContainsKey($k.CoreDir)) { $extDirs[$k.CoreDir] = New-Object System.Collections.ArrayList }
            [void]$extDirs[$k.CoreDir].Add(@{ Name = $e.Name; Dir = $d })
        }
    }
}

$total = 0
foreach ($k in $kinds) {
    # Сеанс: «<Tag> <Имя> | <число типов>» и по строке «<Item> <Имя> <тип>» на каждый тип
    $count = @{}; $types = @{}
    foreach ($line in $session) {
        if ($line -match ('^' + $k.Tag + ' (\S+) \| (\d+)')) {
            $count[$Matches[1]] = [int]$Matches[2]
            if (-not $types.ContainsKey($Matches[1])) { $types[$Matches[1]] = New-Object 'System.Collections.Generic.HashSet[string]' }
        } elseif ($line -match ('^' + $k.Item + ' (\S+) (.+)$')) {
            if (-not $types.ContainsKey($Matches[1])) { $types[$Matches[1]] = New-Object 'System.Collections.Generic.HashSet[string]' }
            [void]$types[$Matches[1]].Add($Matches[2])
        }
    }
    if ($count.Count -eq 0) { throw "В отчёте зонда нет раздела «$($k.Tag)»: $ResultFile" }

    # Ожидание: ядро + все расширения, у которых есть файл этого объекта
    $expected = @{}
    foreach ($f in (Get-ChildItem (Join-Path $root ('config\' + $k.CoreDir)) -Filter *.xml)) {
        $set = New-Object 'System.Collections.Generic.HashSet[string]'
        $hasSet = $false
        $x = Get-XmlTypes $f.FullName
        foreach ($t in $x.Types) { [void]$set.Add($t) }
        if ($x.Sets.Count -gt 0) { $hasSet = $true }
        $expected[$f.BaseName] = @{ Types = $set; HasSet = $hasSet }
    }
    foreach ($ed in @($extDirs[$k.CoreDir])) {
        foreach ($f in (Get-ChildItem $ed.Dir -Filter *.xml)) {
            if (-not $expected.ContainsKey($f.BaseName)) { $expected[$f.BaseName] = @{ Types = (New-Object 'System.Collections.Generic.HashSet[string]'); HasSet = $false } }
            $x = Get-XmlTypes $f.FullName
            foreach ($t in $x.Types) { [void]$expected[$f.BaseName].Types.Add($t) }
            if ($x.Sets.Count -gt 0) { $expected[$f.BaseName].HasSet = $true }
        }
    }

    $diffs = 0; $skipSets = 0
    foreach ($name in ($expected.Keys | Sort-Object)) {
        if ($expected[$name].HasSet) { $skipSets++; continue }   # тип с TypeSet в сеансе разворачивается - по составу не сравниваем
        if (-not $count.ContainsKey($name)) { "ОТСУТСТВУЕТ В СЕАНСЕ: $name"; $diffs++; continue }
        $want = $expected[$name].Types
        if ($want.SetEquals($types[$name])) { continue }
        $diffs++
        $added = @($types[$name] | Where-Object { -not $want.Contains($_) } | Sort-Object)
        $missing = @($want | Where-Object { -not $types[$name].Contains($_) } | Sort-Object)
        "РАСХОЖДЕНИЕ $name : ожидается $($want.Count) типов, в сеансе $($count[$name])"
        if ($added.Count) { '  + ' + ($added -join ', ') }
        if ($missing.Count) { '  - ' + ($missing -join ', ') }
    }
    foreach ($name in ($count.Keys | Sort-Object)) {
        if (-not $expected.ContainsKey($name)) { "ТОЛЬКО В СЕАНСЕ: $name ($($count[$name]))"; $diffs++ }
    }
    "$($k.Tag): объектов $($count.Count), расхождений $diffs, пропущено с TypeSet $skipSets"
    $total += $diffs
}

if ($total -gt 0) { exit 1 }
Write-Host "Типы ПВХ и определяемых типов в сеансе соответствуют исходникам"
exit 0
