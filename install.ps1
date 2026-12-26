<#
.SYNOPSIS
    Установка команды субагентов agent-core-team в ZCode.

.DESCRIPTION
    Раскладывает агентов ядра и выбранных паков в <домашняя папка>/.zcode/agents,
    подставляя модели по уровням из models.json (+ models.local.json), и собирает
    блок команды в <домашняя папка>/.zcode/AGENTS.md между маркерами agent-core-team.

    Ничего не устанавливает в систему. Чужие файлы не удаляет: управляет только теми,
    что записаны в манифесте .zcode/agent-core-team.manifest.json. Переписываемые файлы
    копирует в .zcode/backup/agent-core-team/<дата-время>/.

.PARAMETER Source
    Папка репозитория. По умолчанию — папка, где лежит скрипт.

.PARAMETER TargetHome
    Домашняя папка пользователя (для проверки в песочнице). По умолчанию $env:USERPROFILE.

.PARAMETER Packs
    Паки специалистов через запятую: gamedev, web, backend, mobile, decision или all.
    Без параметра ставится только ядро. Повторная установка с другим набором паков
    убирает агентов паков, которые больше не выбраны.

.PARAMETER Plan
    ID тарифа Z.AI для моделей вида account:<тариф>/<модель>. По умолчанию — defaultPlan
    из models.json.

.PARAMETER Check
    Только показать, что будет сделано, ничего не записывая.

.PARAMETER Force
    Заменить AGENTS.md, в котором нет маркеров agent-core-team (старая копия уйдёт в бэкап).

.EXAMPLE
    powershell -File install.ps1 -Packs gamedev,web

.EXAMPLE
    powershell -File install.ps1 -Check -Packs all
#>
[CmdletBinding()]
param(
    [string]$Source = '',
    [string]$TargetHome = $env:USERPROFILE,
    [string[]]$Packs = @(),
    [string]$Plan = '',
    [switch]$Check,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }
$Utf8 = New-Object System.Text.UTF8Encoding($false)

if (-not $Source) { $Source = Split-Path -Parent $MyInvocation.MyCommand.Path }
$Source = (Resolve-Path -LiteralPath $Source).Path

$script:Notes = New-Object System.Collections.Generic.List[string]

function Read-Text([string]$Path) { [System.IO.File]::ReadAllText($Path, $Utf8) }

function Write-Utf8([string]$Path, [string]$Text) {
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [System.IO.File]::WriteAllText($Path, $Text, $Utf8)
}

function Get-Sha([string]$Text) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $bytes = $sha.ComputeHash($Utf8.GetBytes($Text)) } finally { $sha.Dispose() }
    return ([System.BitConverter]::ToString($bytes) -replace '-', '').ToLowerInvariant()
}

function Fail([string]$Message) {
    [Console]::Error.WriteLine('ОШИБКА: ' + $Message)
    exit 1
}

function Note([string]$Message) { $script:Notes.Add($Message) }

# Запись файла: в режиме -Check только печатается. Существующий файл сначала уходит в бэкап.
function Save-File([string]$Path, [string]$Text) {
    if ($Check) { Write-Host ('[проверка] записан  {0}' -f $Path); return }
    if (Test-Path -LiteralPath $Path) { Backup-File $Path }
    Write-Utf8 $Path $Text
    Write-Host ('записан      {0}' -f $Path)
}

# Удаление файла, которым управляет установщик (есть в манифесте).
function Remove-ManagedFile([string]$Path) {
    if ($Check) { Write-Host ('[проверка] удалён   {0}' -f $Path); return }
    Remove-Item -LiteralPath $Path
    Write-Host ('удалён       {0}' -f $Path)
}

# frontmatter агента: упорядоченный словарь «ключ -> значение» + тело.
function Parse-Agent([string]$Text) {
    $lines = $Text -split "`r?`n"
    $fm = [ordered]@{}
    $bodyStart = 0
    if ($lines.Count -gt 0 -and $lines[0].Trim() -eq '---') {
        $i = 1
        while ($i -lt $lines.Count -and $lines[$i].Trim() -ne '---') {
            $m = [regex]::Match($lines[$i], '^\s*([A-Za-z]+)\s*:\s*(.*?)\s*$')
            if ($m.Success) {
                $v = $m.Groups[2].Value
                if ($v.Length -ge 2 -and (($v[0] -eq '"' -and $v[$v.Length - 1] -eq '"') -or ($v[0] -eq "'" -and $v[$v.Length - 1] -eq "'"))) {
                    $v = $v.Substring(1, $v.Length - 2)
                }
                $fm[$m.Groups[1].Value] = $v
            }
            $i++
        }
        $bodyStart = $i + 1
    }
    if ($bodyStart -ge $lines.Count) { $body = '' } else { $body = ($lines[$bodyStart..($lines.Count - 1)] -join "`n") }
    return @{ fm = $fm; body = $body.TrimStart([char[]]@("`n", "`r", ' ')) }
}

# Доступность модели на этой машине. account:<тариф>/... клиент проверяет сам — «не проверено».
function Get-ModelStatus([string]$ModelId) {
    $m = [regex]::Match($ModelId, '^([A-Za-z0-9_.-]+)/(.+)$')
    $cfgPath = Join-Path $TargetHome '.zcode/cli/config.json'
    if (-not $m.Success -or -not (Test-Path -LiteralPath $cfgPath)) { return @{ Ok = $null; Text = 'не проверено' } }
    $providerKey = $m.Groups[1].Value
    $modelName = $m.Groups[2].Value
    $cfg = Read-Text $cfgPath | ConvertFrom-Json
    $prov = $cfg.provider.PSObject.Properties[$providerKey]
    if (-not $prov -or -not $prov.Value.options.baseURL) { return @{ Ok = $null; Text = 'не проверено' } }
    $headers = @{}
    if ($prov.Value.options.apiKey) { $headers['Authorization'] = 'Bearer ' + [string]$prov.Value.options.apiKey }
    try {
        $resp = Invoke-RestMethod -Uri (([string]$prov.Value.options.baseURL).TrimEnd('/') + '/models') -Headers $headers -TimeoutSec 3
    } catch {
        return @{ Ok = $false; Text = 'НЕДОСТУПНА: сервер не отвечает' }
    }
    foreach ($x in @($resp.data)) {
        if ([string]$x.id -eq $modelName) { return @{ Ok = $true; Text = 'доступна' } }
    }
    return @{ Ok = $false; Text = ('НЕДОСТУПНА: сервер отвечает, но модели нет в списке (есть: {0})' -f ((@($resp.data) | ForEach-Object { [string]$x.id }) -join ', ')) }
}

# --- 1. Уровни моделей -------------------------------------------------------
$modelsFile = Join-Path $Source 'models.json'
$localFile = Join-Path $Source 'models.local.json'
if (-not (Test-Path -LiteralPath $modelsFile)) { Fail ('не найден ' + $modelsFile) }
$config = Read-Text $modelsFile | ConvertFrom-Json
$local = $null
if (Test-Path -LiteralPath $localFile) { $local = Read-Text $localFile | ConvertFrom-Json }

if (-not $Plan) { $Plan = [string]$config.defaultPlan }
$tiers = [ordered]@{}
foreach ($p in $config.tiers.PSObject.Properties) {
    $tiers[$p.Name] = @{ model = [string]$p.Value.model; thoughtLevel = [string]$p.Value.thoughtLevel }
}
if ($local -and $local.tiers) {
    foreach ($p in $local.tiers.PSObject.Properties) {
        $t = @{ model = ''; thoughtLevel = '' }
        if ($tiers.Contains($p.Name)) { $t = @{ model = $tiers[$p.Name].model; thoughtLevel = $tiers[$p.Name].thoughtLevel } }
        if ($p.Value.PSObject.Properties['model']) { $t.model = [string]$p.Value.model }
        if ($p.Value.PSObject.Properties['thoughtLevel']) { $t.thoughtLevel = [string]$p.Value.thoughtLevel }
        $tiers[$p.Name] = $t
    }
}
foreach ($k in @($tiers.Keys)) { $tiers[$k].model = $tiers[$k].model.Replace('{plan}', $Plan) }

# --- 2. Выбор агентов --------------------------------------------------------
$agentsRoot = Join-Path $Source 'agents'
$packList = @()
foreach ($p in $Packs) { foreach ($q in ($p -split ',')) { $q = $q.Trim().ToLowerInvariant(); if ($q) { $packList += $q } } }
$packList = @($packList | Select-Object -Unique)
if ($packList -contains 'all') {
    $packList = @(Get-ChildItem -LiteralPath $agentsRoot -Directory | Where-Object { $_.Name -ne 'core' } | Sort-Object Name | ForEach-Object { $_.Name })
}
$available = @(Get-ChildItem -LiteralPath $agentsRoot -Directory | Where-Object { $_.Name -ne 'core' } | Sort-Object Name | ForEach-Object { $_.Name })
foreach ($p in $packList) {
    if (-not (Test-Path -LiteralPath (Join-Path $agentsRoot $p))) {
        Fail ('неизвестный пак «{0}». Доступные паки: {1}' -f $p, ($available -join ', '))
    }
}

$selected = New-Object System.Collections.Generic.List[object]
$skipped = New-Object System.Collections.Generic.List[string]
$names = @{}
foreach ($g in (@('core') + $packList)) {
    $dir = Join-Path $agentsRoot $g
    foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter '*.md' | Sort-Object Name)) {
        $parsed = Parse-Agent (Read-Text $f.FullName)
        $fm = $parsed.fm
        foreach ($req in @('name', 'description', 'tier', 'route', 'color')) {
            if (-not $fm.Contains($req) -or -not $fm[$req]) { Fail ('в {0} нет поля «{1}» во frontmatter' -f $f.FullName, $req) }
        }
        $tierName = [string]$fm['tier']
        if (-not $tiers.Contains($tierName)) { Fail ('в {0} неизвестный уровень модели «{1}»' -f $f.FullName, $tierName) }
        $tier = $tiers[$tierName]
        if (-not $tier.model) {
            $skipped.Add(('{0} — уровень модели «{1}» не задан' -f $fm['name'], $tierName))
            continue
        }
        if ($names.ContainsKey([string]$fm['name'])) { Fail ('повторяющееся имя агента «{0}» в {1}' -f $fm['name'], $f.FullName) }
        $names[[string]$fm['name']] = $true
        $inject = 'true'
        if ($fm.Contains('injectAgentsMd') -and $fm['injectAgentsMd']) { $inject = [string]$fm['injectAgentsMd'] }

        $lines = New-Object System.Collections.Generic.List[string]
        $lines.Add('---')
        $lines.Add(('name: "{0}"' -f $fm['name']))
        $lines.Add(('description: "{0}"' -f $fm['description']))
        $lines.Add(('color: {0}' -f $fm['color']))
        $lines.Add(('model: "{0}"' -f $tier.model))
        $lines.Add(('thoughtLevel: {0}' -f $tier.thoughtLevel))
        $lines.Add(('injectAgentsMd: {0}' -f $inject))
        if ($fm.Contains('tools') -and $fm['tools']) { $lines.Add(('tools: {0}' -f $fm['tools'])) }
        $lines.Add('---')
        $text = ($lines -join "`n") + "`n" + $parsed.body
        if (-not $text.EndsWith("`n")) { $text += "`n" }
        $selected.Add([pscustomobject]@{
                Pack = $g; Name = [string]$fm['name']; File = ([string]$fm['name']).ToLowerInvariant() + '.md'
                Text = $text; Route = [string]$fm['route']; Tier = $tierName
            })
    }
}

# --- 3. Проверка моделей -----------------------------------------------------
Write-Host ('План моделей: {0}' -f $Plan)
$modelReport = New-Object System.Collections.Generic.List[string]
$unavailable = $false
foreach ($groupName in @($selected | ForEach-Object { $_.Tier } | Select-Object -Unique)) {
    $status = Get-ModelStatus $tiers[$groupName].model
    if ($status.Ok -eq $false) { $unavailable = $true }
    $modelReport.Add(('  {0,-7} {1,-45} {2}' -f $groupName, $tiers[$groupName].model, $status.Text))
}

# --- 4. Файлы агентов --------------------------------------------------------
$zcodeDir = Join-Path $TargetHome '.zcode'
$agentsDir = Join-Path $zcodeDir 'agents'
$manifestPath = Join-Path $zcodeDir 'agent-core-team.manifest.json'
$agentsMdPath = Join-Path $zcodeDir 'AGENTS.md'
$backupDir = Join-Path (Join-Path $zcodeDir 'backup/agent-core-team') (Get-Date -Format 'yyyyMMdd-HHmmss')

function Backup-File([string]$Path) {
    if ($Check) { return }
    $dest = Join-Path $backupDir (Split-Path -Leaf $Path)
    New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
    Copy-Item -LiteralPath $Path -Destination $dest -Force
}

$oldFiles = @{}
if (Test-Path -LiteralPath $manifestPath) {
    $old = Read-Text $manifestPath | ConvertFrom-Json
    foreach ($p in $old.files.PSObject.Properties) { $oldFiles[$p.Name] = [string]$p.Value }
}

# --- 5. AGENTS.md (до записи файлов: конфликт = выход без изменений) ----------------
$template = Read-Text (Join-Path $Source 'AGENTS.template.md')
$routes = ($selected | ForEach-Object { '- ' + $_.Route }) -join "`n"
$localAgents = (($selected | Where-Object { $_.Tier -eq 'local' } | ForEach-Object { $_.Name }) -join ', ')
$localRule = ''
if ($localAgents) {
    $localRule = 'Если в списке агентов нет {0} (локальный сервер модели не запущен) — их работу выполняет LiteHelper; предупеди меня об этом одной строкой.' -f $localAgents
}
$body = $template.Replace('{{ROUTES}}', $routes).Replace('{{LOCAL_RULE}}', $localRule).TrimEnd() + "`n"
foreach ($a in $selected) {
    if ($a.Text.Contains('{{')) { Fail ('в подготовленном файле агента {0} остался шаблонный плейсхолдер «{{»' -f $a.File) }
}
if ($body.Contains('{{')) { Fail 'в подготовленном AGENTS.md остался шаблонный placeholder «{{»' }
$block = "<!-- agent-core-team:start -->`n" + $body + "<!-- agent-core-team:end -->`n"
$startMarker = '<!-- agent-core-team:start -->'
$endMarker = '<!-- agent-core-team:end -->'

$agentsMdState = 'создан'
if (Test-Path -LiteralPath $agentsMdPath) {
    $existing = Read-Text $agentsMdPath
    $s = $existing.IndexOf($startMarker)
    $e = $existing.IndexOf($endMarker)
    if ($s -ge 0 -and $e -gt $s) {
        $block = $existing.Substring(0, $s) + $block.TrimEnd("`n") + $existing.Substring($e + $endMarker.Length)
        $agentsMdState = 'обновлён (текст вне маркеров сохранён)'
        if ($block -eq $existing) { $agentsMdState = 'без изменений' } else {
            Save-File $agentsMdPath $block
        }
    } elseif ($s -ge 0 -or $e -ge 0) {
        Fail ('в {0} только один из маркеров agent-core-team — восстановите оба или удалите файл' -f $agentsMdPath)
    } elseif ($existing.Trim()) {
        if (-not $Force) {
            [Console]::Error.WriteLine(('ОШИБКА: {0} существует и не содержит маркеров agent-core-team.' -f $agentsMdPath))
            [Console]::Error.WriteLine('Чтобы заменить его (старая копия уйдёт в бэкап), повторите с -Force. Выход 2.')
            exit 2
        }
        $agentsMdState = 'заменён целиком (без маркеров)'
        Save-File $agentsMdPath $block
    } else {
        $agentsMdState = 'создан'
        Save-File $agentsMdPath $block
    }
} else {
    Save-File $agentsMdPath $block
}

$newFiles = [ordered]@{}
foreach ($a in $selected) { $newFiles[$a.File] = $a.Text }
$actionCounts = @{ new = 0; same = 0; replace = 0; remove = 0 }

foreach ($name in $newFiles.Keys) {
    $path = Join-Path $agentsDir $name
    if (-not (Test-Path -LiteralPath $path)) {
        Save-File $path $newFiles[$name]
        $actionCounts.new++
    } elseif ((Get-Sha (Read-Text $path)) -eq (Get-Sha $newFiles[$name])) {
        Write-Host ('без изменений {0}' -f $path)
        $actionCounts.same++
    } else {
        if (-not $oldFiles.ContainsKey($name)) { Note ('{0} существовал до установки — старая копия в бэкапе' -f $path) }
        Save-File $path $newFiles[$name]
        $actionCounts.replace++
    }
}

foreach ($name in $oldFiles.Keys) {
    if ($newFiles.Contains($name)) { continue }
    $path = Join-Path $agentsDir $name
    if (-not (Test-Path -LiteralPath $path)) { continue }
    if ((Get-Sha (Read-Text $path)) -ne $oldFiles[$name]) {
        Note ('{0} больше не входит в выборку, но изменён вручную — оставлен, удалите сами' -f $path)
        continue
    }
    Remove-ManagedFile $path
    $actionCounts.remove++
}

$manifestText = "{`n  `"version`": 1,`n  `"packs`": [" + (($packList | ForEach-Object { '"' + $_ + '"' }) -join ', ') + "],`n  `"files`": {`n" +
    (($newFiles.Keys | ForEach-Object { '    "' + $_ + '": "' + (Get-Sha $newFiles[$_]) + '"' }) -join ",`n") + "`n  }`n}`n"
if ($Check) { Write-Host ('[проверка] записан  {0}' -f $manifestPath) } else { Write-Utf8 $manifestPath $manifestText }

# --- 6. Итог -----------------------------------------------------------------
Write-Host ''
Write-Host 'Модели:'
foreach ($line in $modelReport) { Write-Host $line }
Write-Host ''
Write-Host ('Агенты ({0}: core + {1}):' -f $selected.Count, $(if ($packList.Count) { $packList -join ', ' } else { 'без паков' }))
foreach ($a in $selected) { Write-Host ('  {0,-14} {1,-8} {2}' -f $a.Name, $a.Tier, $a.File) }
if ($skipped.Count) {
    Write-Host ''
    Write-Host 'Не установлены:'
    foreach ($s in $skipped) { Write-Host ('  ' + $s) }
}
if (-not $Check -and ($actionCounts.replace -or $actionCounts.remove)) { Write-Host ('Бэкап: {0}' -f $backupDir) }
if ($script:Notes.Count) {
    Write-Host ''
    Write-Host 'Замечания:'
    foreach ($n in $script:Notes) { Write-Host ('  - ' + $n) }
}
if ($unavailable) {
    Write-Host ''
    Write-Host 'ВНИМАНИЕ: какая-то из моделей недоступна. ZCode не показывает агентов, чья модель не отвечает, —'
    Write-Host 'запустите сервер локальной модели и повторите установку или выберите другую модель в models.local.json.'
}
if ($Check) { Write-Host ''; Write-Host 'Режим проверки: ничего не записано.' } else {
    Write-Host ''; Write-Host 'Дальше: перезапустите ZCode и проверьте Settings -> Subagents.'
}
exit 0
