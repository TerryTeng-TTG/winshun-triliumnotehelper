# Trilium 笔记助手：Win顺 常驻插件（Windows PowerShell 5.1），通过 TriliumNext 的 ETAPI 搜索、打开、新建笔记和日记。
# 这个文件要保存为带 BOM 的 UTF-8（Windows PowerShell 5.1 才能读对中文）。
Import-Module "$PSScriptRoot\WinShun.psm1"
Add-Type -AssemblyName System.Net.Http
try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }

$script:Client = $null
$script:ClientKey = ''
$script:TitleCache = @{}
$script:LastOk = $null
$script:DownUntil = $null
$script:DownMessage = ''
$script:TokenHelp = '在 Trilium 的 选项 → ETAPI 里新建令牌，填到 Win顺 → 设置 → 插件 → Trilium 笔记助手。'

# ---- 设置 -------------------------------------------------------------------------

function Test-On($Value, [bool]$Default) {
    if ($null -eq $Value -or "$Value" -eq '') { return $Default }
    if ($Value -is [bool]) { return $Value }
    return ("$Value" -match '^(?i:true|1|yes|on)$')
}

function ConvertTo-NoteId([string]$Text) {
    # 接受 noteId、#root/a/b、完整网址：取最后一段。
    $t = ($Text -replace '\?.*$', '').Trim().TrimEnd('/')
    if (-not $t) { return '' }
    $t = ($t -split '[/#]')[-1]
    return $t.Trim()
}

function Get-TnConfig($plugin) {
    $s = $plugin.settings
    if ($null -eq $s) { $s = [pscustomobject]@{} }
    $server = ([string]$s.server_url).Trim().TrimEnd('/')
    if (-not $server) { $server = 'http://127.0.0.1:37840' }
    if ($server -notmatch '^(?i)https?://') { $server = "http://$server" }
    $limit = 20
    try { if ("$($s.result_limit)" -ne '') { $limit = [int][double]$s.result_limit } } catch { }
    $limit = [Math]::Max(5, [Math]::Min(50, $limit))
    $exe = ([string]$s.trilium_exe).Trim().Trim('"')
    if (-not $exe) { $exe = Join-Path $env:LOCALAPPDATA 'trilium\trilium.exe' }
    if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { $exe = '' }
    $mode = [string]$s.open_mode
    if ($mode -ne 'browser') { $mode = 'desktop' }
    $isLocal = $false
    try { $isLocal = ([Uri]$server).Host -in @('127.0.0.1', 'localhost', '::1', '[::1]') } catch { }
    [pscustomobject]@{
        server          = $server
        isLocal         = $isLocal
        token           = ([string]$s.etapi_token).Trim()
        openMode        = $mode
        focus           = (Test-On $s.focus_window $true)
        exe             = $exe
        parent          = (ConvertTo-NoteId ([string]$s.default_parent))
        searchContent   = (Test-On $s.search_content $true)
        limit           = $limit
        timePrefix      = (Test-On $s.daily_time_prefix $true)
        openAfterCreate = (Test-On $s.open_after_create $true)
    }
}

# ---- ETAPI ------------------------------------------------------------------------

function Get-TnClient($cfg) {
    $key = "$($cfg.server)|$($cfg.token)"
    if ($script:Client -and $script:ClientKey -eq $key) { return $script:Client }
    if ($script:Client) { try { $script:Client.Dispose() } catch { } }
    $handler = New-Object System.Net.Http.HttpClientHandler
    # 公司代理通常不放行本机地址：本机的 Trilium 不走代理。
    if ($cfg.isLocal) { $handler.UseProxy = $false }
    $client = New-Object System.Net.Http.HttpClient($handler)
    $client.Timeout = [TimeSpan]::FromSeconds(4)
    [void]$client.DefaultRequestHeaders.TryAddWithoutValidation('Authorization', $cfg.token)
    $script:Client = $client
    $script:ClientKey = $key
    return $client
}

function Invoke-Trilium {
    param(
        [Parameter(Mandatory = $true)] $Cfg,
        [string] $Method = 'GET',
        [Parameter(Mandatory = $true)] [string] $Path,
        $Json,
        [string] $Text,
        [switch] $Raw
    )
    if (-not $Cfg.token) { throw "还没有填 ETAPI 令牌。$script:TokenHelp" }
    # 刚连不上（Windows 上被拒绝的连接要等约 2 秒）：5 秒内直接报同样的错，打字时不用每键都等。
    if ($script:DownUntil -and (Get-Date) -lt $script:DownUntil) { throw $script:DownMessage }
    $client = Get-TnClient $Cfg
    $req = New-Object System.Net.Http.HttpRequestMessage((New-Object System.Net.Http.HttpMethod($Method)), ($Cfg.server + $Path))
    if ($null -ne $Json) {
        $body = ConvertTo-Json -InputObject $Json -Depth 8 -Compress
        $req.Content = New-Object System.Net.Http.StringContent($body, [Text.Encoding]::UTF8, 'application/json')
    } elseif ($PSBoundParameters.ContainsKey('Text')) {
        $req.Content = New-Object System.Net.Http.StringContent($Text, [Text.Encoding]::UTF8, 'text/plain')
    }
    try {
        $resp = $client.SendAsync($req).GetAwaiter().GetResult()
    } catch {
        $e = $_.Exception
        while ($e.InnerException) { $e = $e.InnerException }
        Write-WinShunDebug "Trilium $Method $Path failed: $($e.GetType().Name): $($e.Message)"
        if ($e -is [System.Threading.Tasks.TaskCanceledException] -or $e -is [TimeoutException]) {
            throw "Trilium 没有及时响应（超时）：$($Cfg.server)"
        }
        $script:DownMessage = "连不上 Trilium（$($Cfg.server)）：请确认 Trilium 已启动、地址和端口正确。"
        $script:DownUntil = (Get-Date).AddSeconds(5)
        throw $script:DownMessage
    } finally {
        $req.Dispose()
    }
    try {
        $bytes = $resp.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult()
        $text = [Text.Encoding]::UTF8.GetString($bytes)
        $code = [int]$resp.StatusCode
        if (-not $resp.IsSuccessStatusCode) {
            $msg = $text
            try { $msg = ($text | ConvertFrom-Json).message } catch { }
            if ($code -eq 401) { throw "ETAPI 令牌无效或已删除。$script:TokenHelp" }
            if ($code -eq 404 -and -not $msg) { $msg = '找不到' }
            throw "Trilium 返回错误 ${code}：$msg"
        }
        if ($Raw) { return $text }
        if (-not $text.Trim()) { return $null }
        return ($text | ConvertFrom-Json)
    } finally {
        $resp.Dispose()
    }
}

function Find-Notes($cfg, [string]$Search, [int]$Limit, [switch]$Fast, [string]$OrderBy, [string]$Direction = 'desc') {
    $path = '/etapi/notes?search=' + [Uri]::EscapeDataString($Search) + "&limit=$Limit"
    if ($Fast) { $path += '&fastSearch=true' }
    if ($OrderBy) { $path += "&orderBy=$OrderBy&orderDirection=$Direction" }
    $r = Invoke-Trilium -Cfg $cfg -Path $path
    if ($null -eq $r -or $null -eq $r.results) { return , @() }
    return , @($r.results)
}

function Select-BestNotes($Notes, [string]$Text, [int]$Limit) {
    # ETAPI 按日期给出结果：标题等于、以它开头、包含全部关键词的排在前面，其余保持原顺序。
    $q = $Text.Trim().ToLowerInvariant()
    $words = @($q -split '\s+' | Where-Object { $_ -and $_ -notmatch '^[#~]' -and $_ -notmatch '[=<>%*]' })
    $i = 0
    $ranked = foreach ($n in @($Notes)) {
        $t = ([string]$n.title).ToLowerInvariant()
        $rank = 4
        if ($words.Count -gt 0) {
            if ($t -eq $q) { $rank = 0 }
            elseif ($t.StartsWith($q)) { $rank = 1 }
            elseif (@($words | Where-Object { $t.Contains($_) }).Count -eq $words.Count) { $rank = 2 }
            elseif (@($words | Where-Object { $t.Contains($_) }).Count -gt 0) { $rank = 3 }
        }
        [pscustomobject]@{ note = $n; rank = $rank; pos = $i }
        $i++
    }
    , @(@($ranked) | Where-Object { $_ } | Sort-Object rank, pos | Select-Object -First $Limit | ForEach-Object { $_.note })
}

function Get-NoteTitle($cfg, [string]$NoteId) {
    if (-not $NoteId) { return '' }
    if ($script:TitleCache.ContainsKey($NoteId)) { return $script:TitleCache[$NoteId] }
    $title = ''
    try { $title = [string](Invoke-Trilium -Cfg $cfg -Path "/etapi/notes/$NoteId").title } catch { return '' }
    if ($script:TitleCache.Count -gt 2000) { $script:TitleCache.Clear() }
    $script:TitleCache[$NoteId] = $title
    return $title
}

function Get-NoteUrl($cfg, [string]$NoteId) { "$($cfg.server)/#root/$NoteId" }

function Assert-TnConnection($cfg) {
    # 不发别的请求的查询（tnew 标题）也要尽早报出连不上、令牌错；成功后 30 秒内不再问。
    if ($script:LastOk -and ((Get-Date) - $script:LastOk).TotalSeconds -lt 30) { return }
    [void](Invoke-Trilium -Cfg $cfg -Path '/etapi/app-info')
    $script:LastOk = Get-Date
}

# ---- 结果行 -----------------------------------------------------------------------

function New-ErrorItem([string]$Message, [string]$Hint = '请检查插件设置或输入') {
    New-WinShunItem -Id ('error:' + $Message.GetHashCode()) -Title $Message -Subtitle $Hint -Icon 'glyph:U+E783' -Invalid
}

function New-SettingsItem {
    New-WinShunItem -Id 'settings' -Title '打开插件设置' -Subtitle '填写 Trilium 地址和 ETAPI 令牌' -Icon 'glyph:U+E713' -Url 'winshun:settings'
}

function Test-CanLaunchApp($cfg) { $cfg.openMode -eq 'desktop' -and [bool]$cfg.exe }

function New-AppItem($cfg, [string]$Title = '打开 Trilium 主界面', [string]$Subtitle) {
    if (-not $Subtitle) {
        $Subtitle = if (Test-CanLaunchApp $cfg) { '启动 Trilium 桌面版；已经开着就切到它的窗口' }
        elseif ($cfg.openMode -eq 'desktop' -and $cfg.isLocal) { "找不到 trilium.exe，Enter 改用浏览器打开 $($cfg.server)；可在插件设置里指定它的位置" }
        else { "在浏览器打开 $($cfg.server)" }
    }
    # 一直不变的 id + favorite：可以加入 Win顺 收藏夹，一点就打开。
    New-WinShunItem -Id 'app:open' -Title $Title -Subtitle $Subtitle -Icon 'glyph:U+E8A7' -Score 100 -Copy $cfg.server `
        -Data @{ kind = 'app' } -Favorite `
        -Actions @((New-WinShunAction -Id 'open' -Title '打开' -Key 'Enter'), (New-WinShunAction -Id 'browser' -Title '在浏览器中打开' -Key 'Ctrl+Enter'))
}

function Get-ErrorItems($cfg, [string]$Message, [switch]$NoApp) {
    New-ErrorItem $Message
    # 本机的 Trilium 没开：给一行直接把它启动起来。
    if (-not $NoApp -and $Message -match '连不上' -and $cfg.isLocal -and (Test-CanLaunchApp $cfg)) {
        New-AppItem $cfg '启动 Trilium' '启动 Trilium 桌面版，等它打开后再试一次'
    }
    if ($Message -match '令牌|连不上') { New-SettingsItem }
}

function Get-NoteIcon([string]$Type) {
    switch ($Type) {
        'code' { 'glyph:U+E943' }
        'book' { 'glyph:U+E8F1' }
        'image' { 'glyph:U+EB9F' }
        'file' { 'glyph:U+E7C3' }
        'canvas' { 'glyph:U+EE56' }
        'mermaid' { 'glyph:U+E9D9' }
        'search' { 'glyph:U+E721' }
        default { 'glyph:U+E8A5' }
    }
}

function ConvertTo-IsoTime([string]$Utc) {
    # ETAPI: "2024-11-26 05:25:21.715Z" -> "2024-11-26T05:25:21.715Z"
    if (-not $Utc) { return $null }
    return ($Utc.Trim() -replace ' ', 'T')
}

function Get-NoteActions {
    @(
        (New-WinShunAction -Id 'open' -Title '在 Trilium 中打开' -Key 'Enter'),
        (New-WinShunAction -Id 'browser' -Title '在浏览器中打开' -Key 'Ctrl+Enter'),
        (New-WinShunAction -Id 'copy-link' -Title '复制笔记链接' -Key 'Shift+Enter')
    )
}

function New-NoteItem($cfg, $Note, [int]$Score, $Budget) {
    $id = [string]$Note.noteId
    $title = [string]$Note.title
    if (-not $title) { $title = '(无标题)' }
    $parts = @()
    $parentId = @($Note.parentNoteIds) | Select-Object -First 1
    if ($parentId) {
        $parentTitle = ''
        if ($script:TitleCache.ContainsKey([string]$parentId)) {
            $parentTitle = $script:TitleCache[[string]$parentId]
        } elseif ($Budget.lookups -gt 0 -and $Budget.clock.ElapsedMilliseconds -lt $Budget.maxMs) {
            # 每次查询补查父笔记标题有个数和耗时上限（远程服务器冷缓存时串行请求会很慢），其余等下次（有缓存）。
            $Budget.lookups--
            $parentTitle = Get-NoteTitle $cfg ([string]$parentId)
        }
        if ($parentTitle) { $parts += "在「$parentTitle」" }
    }
    $mod = [string]$Note.dateModified
    if ($mod.Length -ge 16) { $parts += ('修改于 ' + $mod.Substring(0, 16)) }
    if ($Note.isProtected) { $parts += '受保护' }
    $url = Get-NoteUrl $cfg $id
    New-WinShunItem -Id "note:$id" -Title $title -Subtitle ($parts -join ' · ') -Icon (Get-NoteIcon ([string]$Note.type)) `
        -Score $Score -Copy $url -Data @{ kind = 'note'; noteId = $id; title = $title } -Actions (Get-NoteActions) `
        -Modified (ConvertTo-IsoTime ([string]$Note.utcDateModified)) -Created (ConvertTo-IsoTime ([string]$Note.utcDateCreated))
}

function Get-NoteItems($cfg, $Notes) {
    $budget = @{ lookups = 20; maxMs = 1500; clock = [Diagnostics.Stopwatch]::StartNew() }
    $i = 0
    foreach ($n in @($Notes)) {
        New-NoteItem $cfg $n ([Math]::Max(1, 95 - $i)) $budget
        $i++
    }
}

function Get-ParentLabel($cfg) {
    if (-not $cfg.parent) { return '收集箱（#inbox 笔记，没有则为今日日记）' }
    $t = Get-NoteTitle $cfg $cfg.parent
    if (-not $t) { throw "默认父笔记「$($cfg.parent)」不存在，请检查插件设置。" }
    return "「$t」"
}

function New-CreateItem($cfg, [string]$Title, [string]$Content, [string]$ParentId, [string]$ParentLabel, [int]$Score = 50) {
    $sub = "新建到 $ParentLabel"
    if ($Content) { $sub += ' · 含正文' }
    $preview = if ($Content) { "$Title`n`n$Content" } else { $Title }
    New-WinShunItem -Id ('create:' + $ParentId + ':' + $Title) -Title "新建笔记「$Title」" -Subtitle $sub -Icon 'glyph:U+E710' `
        -Score $Score -Copy $Title -Preview $preview `
        -Data @{ kind = 'create'; title = $Title; content = $Content; parentId = $ParentId } `
        -Actions @((New-WinShunAction -Id 'create' -Title '新建' -Key 'Enter'))
}

# ---- 命令：搜索 --------------------------------------------------------------------

function Get-SearchItems($cfg, [string]$Text) {
    if (-not $Text) {
        New-WinShunItem -Id 'hint:search' -Title '输入关键词搜索 Trilium 笔记' -Subtitle '支持 Trilium 搜索语法，如 #标签、note.title %= …；下面是最近 7 天修改的笔记' -Icon 'glyph:U+E721' -Invalid
        New-AppItem $cfg
        $recent = Find-Notes $cfg 'note.dateModified >= TODAY-7' $cfg.limit -Fast -OrderBy 'dateModified'
        Get-NoteItems $cfg $recent
        return
    }
    $pool = Find-Notes $cfg $Text ([Math]::Min(100, $cfg.limit * 4)) -Fast:(-not $cfg.searchContent)
    $notes = Select-BestNotes $pool $Text $cfg.limit
    Get-NoteItems $cfg $notes
    if (@($notes).Count -eq 0) {
        New-WinShunItem -Id 'search:empty' -Title "没有找到「$Text」" -Subtitle '可以直接新建一篇（下一行）' -Icon 'glyph:U+E721' -Invalid
    }
    if ($Text -match '^[#~]|\bnote\.|[=<>]') { return }   # 搜索语法不当标题
    $parentId = $cfg.parent
    $label = '收集箱'
    try { $label = Get-ParentLabel $cfg } catch { $parentId = '' }
    New-CreateItem $cfg $Text '' $parentId $label 1
}

# ---- 命令：新建 --------------------------------------------------------------------

function Split-NewNoteText([string]$Text) {
    $content = ''
    $head = $Text
    $m = [regex]::Match($Text, '[|｜]')
    if ($m.Success) {
        $head = $Text.Substring(0, $m.Index)
        $content = $Text.Substring($m.Index + 1).Trim()
    }
    $parentKw = $null
    $pm = [regex]::Match($head, '(?:^|\s)[@＠](.*)$')
    if ($pm.Success) {
        $parentKw = $pm.Groups[1].Value.Trim()
        $head = $head.Substring(0, $pm.Index)
    }
    [pscustomobject]@{ title = $head.Trim(); content = $content; parentKw = $parentKw }
}

function Get-NewItems($cfg, [string]$Text) {
    if (-not $Text) {
        New-WinShunItem -Id 'hint:new' -Title '输入新笔记的标题' -Subtitle '标题 @父笔记关键词 | 正文；不写 @ 就放到默认位置' -Icon 'glyph:U+E710' -Invalid
        return
    }
    $p = Split-NewNoteText $Text
    if (-not $p.title) {
        New-WinShunItem -Id 'hint:new-title' -Title '先写标题' -Subtitle '例如：tnew 会议纪要 @项目 | 今天讨论了…' -Icon 'glyph:U+E710' -Invalid
        return
    }
    if ($null -eq $p.parentKw) {
        Assert-TnConnection $cfg
        New-CreateItem $cfg $p.title $p.content $cfg.parent (Get-ParentLabel $cfg) 90
        return
    }
    if (-not $p.parentKw) {
        New-WinShunItem -Id 'hint:new-parent' -Title "在 @ 后面输入父笔记的关键词" -Subtitle "笔记「$($p.title)」会建在选中的笔记下面" -Icon 'glyph:U+E8B7' -Invalid
        return
    }
    $parents = Select-BestNotes (Find-Notes $cfg $p.parentKw 40 -Fast) $p.parentKw 10
    if (@($parents).Count -eq 0) {
        New-ErrorItem "没有标题匹配「$($p.parentKw)」的笔记" '换个关键词，或去掉 @ 放到默认位置'
        return
    }
    $i = 0
    foreach ($n in $parents) {
        $label = "「$($n.title)」"
        New-CreateItem $cfg $p.title $p.content ([string]$n.noteId) $label (90 - $i)
        $i++
    }
}

# ---- 命令：日记 --------------------------------------------------------------------

$script:RelativeDays = @{
    '今天' = 0; '今日' = 0; 'today' = 0; '昨天' = -1; '昨日' = -1; 'yesterday' = -1; '前天' = -2
    '明天' = 1; '明日' = 1; 'tomorrow' = 1; '后天' = 2
}

function Resolve-DayArg([string]$Text) {
    $t = $Text.Trim()
    $today = (Get-Date).Date
    if (-not $t) { return [pscustomobject]@{ kind = 'day'; date = $today; offset = 0 } }
    $low = $t.ToLowerInvariant()
    if ($script:RelativeDays.ContainsKey($low)) {
        $o = $script:RelativeDays[$low]
        return [pscustomobject]@{ kind = 'day'; date = $today.AddDays($o); offset = $o }
    }
    if ($t -match '^[+-]\d{1,4}$') {
        $o = [int]$t
        return [pscustomobject]@{ kind = 'day'; date = $today.AddDays($o); offset = $o }
    }
    if ($low -in @('本月', '这个月', 'month')) {
        return [pscustomobject]@{ kind = 'month'; date = $today; offset = 0 }
    }
    $formats = [string[]]@('yyyy-M-d', 'yyyy/M/d', 'yyyy.M.d', 'yyyyMMdd', 'yyyy年M月d日', 'yyyy年M月d号')
    $d = [datetime]::MinValue
    if ([datetime]::TryParseExact($t, $formats, [Globalization.CultureInfo]::InvariantCulture, 'None', [ref]$d)) {
        return [pscustomobject]@{ kind = 'day'; date = $d.Date; offset = $null }
    }
    if ([datetime]::TryParseExact($t, [string[]]@('M-d', 'M/d', 'M月d日', 'M月d号'), [Globalization.CultureInfo]::InvariantCulture, 'None', [ref]$d)) {
        return [pscustomobject]@{ kind = 'day'; date = (Get-Date -Year $today.Year -Month $d.Month -Day $d.Day).Date; offset = $null }
    }
    if ([datetime]::TryParseExact($t, [string[]]@('yyyy-M', 'yyyy/M', 'yyyy年M月'), [Globalization.CultureInfo]::InvariantCulture, 'None', [ref]$d)) {
        return [pscustomobject]@{ kind = 'month'; date = $d.Date; offset = $null }
    }
    return [pscustomobject]@{ kind = 'text'; date = $today; offset = 0; text = $t }
}

function Get-DayLabel($Arg) {
    if ($Arg.kind -eq 'month') { return $Arg.date.ToString('yyyy-MM', [Globalization.CultureInfo]::InvariantCulture) + ' 月记' }
    $names = @{ 0 = '今天'; -1 = '昨天'; -2 = '前天'; 1 = '明天'; 2 = '后天' }
    $days = [int]($Arg.date - (Get-Date).Date).TotalDays
    $week = '日一二三四五六'[[int]$Arg.date.DayOfWeek]
    $s = $Arg.date.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) + " 周$week"
    if ($names.ContainsKey($days)) { $s += "（$($names[$days])）" }
    return $s
}

function Find-DateNote($cfg, $Arg) {
    $search = if ($Arg.kind -eq 'month') { '#monthNote="' + $Arg.date.ToString('yyyy-MM', [Globalization.CultureInfo]::InvariantCulture) + '"' } else { '#dateNote="' + $Arg.date.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) + '"' }
    $found = Find-Notes $cfg $search 1 -Fast
    return (@($found) | Select-Object -First 1)
}

function New-DayItem($cfg, $Arg, [int]$Score, [switch]$Favorite) {
    $existing = Find-DateNote $cfg $Arg
    $label = Get-DayLabel $Arg
    $sub = if ($existing) { "已有笔记「$($existing.title)」 · Enter 打开" } else { '还没有这篇，Enter 会按 Trilium 的日历模板创建并打开' }
    $data = @{ kind = 'daily'; period = $Arg.kind; date = $Arg.date.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) }
    if ($null -ne $Arg.offset) { $data.offset = $Arg.offset }
    $id = if ($null -ne $Arg.offset) { "daily:$($Arg.kind):$($Arg.offset)" } else { "daily:$($Arg.kind):$($data.date)" }
    $title = if ($Arg.kind -eq 'month') { "打开 $label" } else { "打开日记 · $label" }
    New-WinShunItem -Id $id -Title $title -Subtitle $sub -Icon 'glyph:U+E787' -Score $Score -Data $data -Favorite:$Favorite `
        -Actions @((New-WinShunAction -Id 'open' -Title '打开' -Key 'Enter'), (New-WinShunAction -Id 'browser' -Title '在浏览器中打开' -Key 'Ctrl+Enter'))
}

function Get-DailyItems($cfg, [string]$Text) {
    $arg = Resolve-DayArg $Text
    if ($arg.kind -eq 'text') {
        $stamp = if ($cfg.timePrefix) { (Get-Date).ToString('HH:mm') + ' ' } else { '' }
        New-WinShunItem -Id 'daily:append' -Title "追加到今日日记：$($arg.text)" -Subtitle "Enter 写入 $((Get-Date).ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)) 的日记末尾" `
            -Icon 'glyph:U+E70F' -Score 95 -Preview ($stamp + $arg.text) -Copy $arg.text `
            -Data @{ kind = 'append'; text = $arg.text } -Actions @((New-WinShunAction -Id 'append' -Title '追加' -Key 'Enter'))
        New-DayItem $cfg ([pscustomobject]@{ kind = 'day'; date = (Get-Date).Date; offset = 0 }) 60 -Favorite
        return
    }
    New-DayItem $cfg $arg 95 -Favorite:($null -ne $arg.offset)
    if (-not $Text.Trim()) {
        $today = (Get-Date).Date
        New-DayItem $cfg ([pscustomobject]@{ kind = 'day'; date = $today.AddDays(-1); offset = -1 }) 80 -Favorite
        New-DayItem $cfg ([pscustomobject]@{ kind = 'day'; date = $today.AddDays(1); offset = 1 }) 70 -Favorite
        New-DayItem $cfg ([pscustomobject]@{ kind = 'month'; date = $today; offset = 0 }) 60 -Favorite
        New-WinShunItem -Id 'hint:append' -Title 'tday 后面写文字 = 追加到今日日记' -Subtitle '也可以写日期：昨天、-3、2026-12-01、12-01、本月、2026-11' -Icon 'glyph:U+E946' -Invalid
    }
}

# ---- 动作 -------------------------------------------------------------------------

function Get-OpenEffects($cfg, [string]$NoteId, [string]$Notice, [switch]$Browser) {
    $effects = New-Object System.Collections.ArrayList
    if ($Notice) { [void]$effects.Add((New-WinShunEffect -Notify $Notice)) }
    $inDesktop = $false
    if (-not $Browser -and $cfg.openMode -eq 'desktop') {
        try {
            $r = Invoke-Trilium -Cfg $cfg -Method 'POST' -Path "/api/clipper/open/$NoteId"
            $inDesktop = ($null -ne $r -and $r.result -eq 'ok')
        } catch {
            Write-WinShunDebug "clipper/open failed, falling back to the browser: $_"
        }
    }
    if ($inDesktop) {
        # 再起一次 trilium.exe：单实例锁让它只把已开着的窗口带到前台，然后退出。
        if ($cfg.focus -and $cfg.exe) { [void]$effects.Add((New-WinShunEffect -OpenPath $cfg.exe)) }
    } else {
        [void]$effects.Add((New-WinShunEffect -OpenUrl (Get-NoteUrl $cfg $NoteId)))
    }
    [void]$effects.Add((New-WinShunEffect -Hide))
    $effects.ToArray()
}

function ConvertTo-NoteHtml([string]$Text) {
    $lines = $Text -split "`r?`n"
    ($lines | ForEach-Object { '<p>' + [System.Net.WebUtility]::HtmlEncode($_) + '</p>' }) -join ''
}

function Get-DateNote($cfg, [string]$Period, [datetime]$Date) {
    if ($Period -eq 'month') { return Invoke-Trilium -Cfg $cfg -Path ('/etapi/calendar/months/' + $Date.ToString('yyyy-MM', [Globalization.CultureInfo]::InvariantCulture)) }
    return Invoke-Trilium -Cfg $cfg -Path ('/etapi/calendar/days/' + $Date.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture))
}

function Invoke-Create($cfg, $Data) {
    $title = ([string]$Data.title).Trim()
    if (-not $title) { throw '标题不能为空' }
    $parentId = [string]$Data.parentId
    if (-not $parentId) {
        $inbox = Invoke-Trilium -Cfg $cfg -Path ('/etapi/inbox/' + (Get-Date).ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture))
        $parentId = [string]$inbox.noteId
    }
    $content = [string]$Data.content
    $body = @{ parentNoteId = $parentId; title = $title; type = 'text'; content = (ConvertTo-NoteHtml $content) }
    if (-not $content) { $body.content = '' }
    $r = Invoke-Trilium -Cfg $cfg -Method 'POST' -Path '/etapi/create-note' -Json $body
    $noteId = [string]$r.note.noteId
    $parentTitle = Get-NoteTitle $cfg $parentId
    $notice = "已新建「$title」" + $(if ($parentTitle) { "（在「$parentTitle」下）" } else { '' })
    if ($cfg.openAfterCreate -and $noteId) { return (Get-OpenEffects $cfg $noteId $notice) }
    @((New-WinShunEffect -Notify $notice), (New-WinShunEffect -Hide))
}

function Invoke-Append($cfg, [string]$Text) {
    $Text = $Text.Trim()
    if (-not $Text) { throw '要追加的内容是空的' }
    $note = Get-DateNote $cfg 'day' (Get-Date).Date
    if ($note.isProtected) { throw '今日日记是受保护的笔记，ETAPI 不能修改它' }
    $id = [string]$note.noteId
    $content = [string](Invoke-Trilium -Cfg $cfg -Path "/etapi/notes/$id/content" -Raw)
    $stamp = (Get-Date).ToString('HH:mm')
    if ([string]$note.mime -eq 'text/markdown') {
        $line = if ($cfg.timePrefix) { "**$stamp** $Text" } else { $Text }
        $new = $content.TrimEnd() + $(if ($content.Trim()) { "`n`n" } else { '' }) + $line + "`n"
    } else {
        $enc = [System.Net.WebUtility]::HtmlEncode($Text) -replace "`r?`n", '<br>'
        $line = if ($cfg.timePrefix) { "<p><strong>$stamp</strong> $enc</p>" } else { "<p>$enc</p>" }
        $new = $content + $line
    }
    [void](Invoke-Trilium -Cfg $cfg -Method 'PUT' -Path "/etapi/notes/$id/content" -Text $new)
    @((New-WinShunEffect -Notify "已追加到日记「$($note.title)」"), (New-WinShunEffect -Hide))
}

function Invoke-TnAction($cfg, $a) {
    $d = $a.item.data
    if ($null -eq $d) { throw '这一行没有可执行的动作' }
    switch ([string]$d.kind) {
        'app' {
            # 刚启动的 Trilium 要几秒才能连上：不再沿用“连不上”的 5 秒缓存。
            $script:DownUntil = $null
            if ($a.action -ne 'browser' -and (Test-CanLaunchApp $cfg)) {
                # trilium.exe 有单实例锁：没开就启动，开着就把已有窗口带到前台。
                return @((New-WinShunEffect -OpenPath $cfg.exe), (New-WinShunEffect -Hide))
            }
            return @((New-WinShunEffect -OpenUrl $cfg.server), (New-WinShunEffect -Hide))
        }
        'note' {
            $id = [string]$d.noteId
            switch ($a.action) {
                'browser' { return @((New-WinShunEffect -OpenUrl (Get-NoteUrl $cfg $id)), (New-WinShunEffect -Hide)) }
                'copy-link' { return @((New-WinShunEffect -Copy (Get-NoteUrl $cfg $id)), (New-WinShunEffect -Notify '已复制笔记链接'), (New-WinShunEffect -Hide)) }
                default { return (Get-OpenEffects $cfg $id '') }
            }
        }
        'daily' {
            $date = if ($null -ne $d.offset) { (Get-Date).Date.AddDays([int]$d.offset) } else { [datetime]::ParseExact([string]$d.date, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) }
            $note = Get-DateNote $cfg ([string]$d.period) $date
            return (Get-OpenEffects $cfg ([string]$note.noteId) '' -Browser:($a.action -eq 'browser'))
        }
        'create' { return (Invoke-Create $cfg $d) }
        'append' { return (Invoke-Append $cfg ([string]$d.text)) }
    }
    throw "不认识的动作：$($d.kind)"
}

# ---- 入口 -------------------------------------------------------------------------

Start-WinShunPlugin -Name 'terryteng.triliumnotehelper' -OnQuery {
    param($q, $plugin)
    $cfg = Get-TnConfig $plugin
    $text = ([string]$q.text).Trim()
    # tn 空着时第一行是“打开 Trilium 主界面”（Get-SearchItems 先给出它，再去取最近的笔记）；打开主界面不需要令牌。
    $appRow = ($q.command -notin @('new', 'daily') -and -not $text)
    if (-not $cfg.token) {
        New-ErrorItem '还没有填 ETAPI 令牌' $script:TokenHelp
        New-SettingsItem
        if ($appRow) { New-AppItem $cfg }
        return
    }
    try {
        switch ($q.command) {
            'new' { Get-NewItems $cfg $text }
            'daily' { Get-DailyItems $cfg $text }
            default { Get-SearchItems $cfg $text }
        }
    } catch {
        Write-WinShunDebug "query failed: $($_.Exception.Message)"
        Get-ErrorItems $cfg ([string]$_.Exception.Message) -NoApp:$appRow
    }
} -OnAction {
    param($a, $plugin)
    $cfg = Get-TnConfig $plugin
    try {
        Invoke-TnAction $cfg $a
    } catch {
        Write-WinShunDebug "action failed: $($_.Exception.Message)"
        @((New-WinShunEffect -Notify "操作失败：$($_.Exception.Message)"), (New-WinShunEffect -Keep))
    }
} -OnSettings {
    param($settings, $plugin)
    if ($script:Client) { try { $script:Client.Dispose() } catch { } }
    $script:Client = $null
    $script:ClientKey = ''
    $script:LastOk = $null
    $script:DownUntil = $null
    $script:TitleCache.Clear()
}
