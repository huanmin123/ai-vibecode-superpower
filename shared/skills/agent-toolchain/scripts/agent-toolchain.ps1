[CmdletBinding()]
param(
  [Parameter(Position = 0)]
  [string]$Action,
  [Parameter(ValueFromRemainingArguments = $true)]
  [string[]]$DriverArgs
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Fail([string]$Message) { throw "agent-toolchain: $Message" }
function Note([string]$Message) { Write-Output "agent-toolchain: $Message" }

function Show-Usage {
  @'
Usage:
  agent-toolchain.ps1 configure --project PATH [--client codex|zcode|both]
  agent-toolchain.ps1 doctor --project PATH [--quick]
  agent-toolchain.ps1 bootstrap --project PATH --dry-run|--apply
  agent-toolchain.ps1 upgrade --project PATH --dry-run|--apply
  agent-toolchain.ps1 init-codegraph --project PATH
  agent-toolchain.ps1 maintain --project PATH [--sync]
  agent-toolchain.ps1 rollback rtk VERSION
'@ | Write-Output
}

if (-not $IsWindows) { Fail '此驱动仅适用于 Windows PowerShell 7；macOS/Linux 请使用 agent-toolchain.sh' }
if (-not [Environment]::Is64BitProcess) { Fail '需要 64 位 PowerShell 7' }

$localAppData = [Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)
if ([string]::IsNullOrWhiteSpace($localAppData)) { Fail '无法确定 LocalApplicationData' }
$ToolchainHome = if ($env:AGENT_TOOLCHAIN_HOME) { $env:AGENT_TOOLCHAIN_HOME } else { Join-Path $localAppData 'agent-toolchain' }
$ToolchainBin = if ($env:AGENT_TOOLCHAIN_BIN) { $env:AGENT_TOOLCHAIN_BIN } else { Join-Path $ToolchainHome 'bin' }

$script:Project = $null
$script:Apply = $false
$script:DryRun = $false
$script:Quick = $false
$script:Sync = $false
$script:Client = $null
$script:RollbackTool = $null
$script:RollbackVersion = $null
$script:PlatformName = $null
$script:Manifest = $null
$script:ConnectTimeout = $null
$script:RequestTimeout = $null
$script:DownloadProxy = $null
$script:DownloadProxySource = 'direct'

function Get-PlatformName {
  $architecture = [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString().ToLowerInvariant()
  switch ($architecture) {
    'x64' { return 'win32-x64' }
    'arm64' { Fail 'Windows arm64 不受支持：RTK 0.46.0 没有官方 Windows arm64 发布资产，不能安装半套工具链' }
    default { Fail "不支持的 Windows 架构：$architecture" }
  }
}

function Parse-Arguments {
  if ($null -eq $DriverArgs) { $DriverArgs = @() }
  $script:Action = if ($Action) { $Action } else { '' }
  if ($script:Action -eq '' -and $DriverArgs.Count -eq 1 -and $DriverArgs[0] -in @('help', '-h', '--help')) {
    $script:Action = $DriverArgs[0]
    $DriverArgs = @()
  }
  $index = 0
  while ($index -lt $DriverArgs.Count) {
    $argument = $DriverArgs[$index]
    switch ($argument) {
      '--project' {
        if ($index + 1 -ge $DriverArgs.Count) { Fail '--project 缺少路径' }
        $script:Project = $DriverArgs[$index + 1]
        $index += 2
      }
      '--apply' { $script:Apply = $true; $index += 1 }
      '--dry-run' { $script:DryRun = $true; $index += 1 }
      '--quick' { $script:Quick = $true; $index += 1 }
      '--sync' { $script:Sync = $true; $index += 1 }
      '--client' {
        if ($index + 1 -ge $DriverArgs.Count) { Fail '--client 缺少取值' }
        $script:Client = $DriverArgs[$index + 1]
        if ($script:Client -notin @('codex', 'zcode', 'both')) { Fail "--client 取值无效：$($script:Client)（可用：codex|zcode|both）" }
        $index += 2
      }
      'codegraph' { if ($script:Action -ne 'rollback') { Fail "未知参数：$argument" }; $script:RollbackTool = $argument; $index += 1 }
      'rtk' { if ($script:Action -ne 'rollback') { Fail "未知参数：$argument" }; $script:RollbackTool = $argument; $index += 1 }
      default {
        if ($script:Action -eq 'rollback' -and -not $script:RollbackVersion) {
          $script:RollbackVersion = $argument
          $index += 1
        } else {
          Fail "未知参数：$argument"
        }
      }
    }
  }
  if (($script:Apply -or $script:DryRun) -and $script:Action -notin @('bootstrap', 'upgrade')) {
    Fail '--dry-run 和 --apply 仅适用于 bootstrap 或 upgrade'
  }
  if ($script:Quick -and $script:Action -ne 'doctor') { Fail '--quick 仅适用于 doctor' }
  if ($script:Client -and $script:Action -ne 'configure') { Fail '--client 仅适用于 configure' }
}

function Check-Project {
  if ([string]::IsNullOrWhiteSpace($script:Project)) { Fail '必须指定 --project' }
  if (-not (Test-Path -LiteralPath $script:Project -PathType Container)) { Fail "项目目录不存在：$script:Project" }
  $script:Project = (Resolve-Path -LiteralPath $script:Project).Path
}

function Assert-PlainFileOrAbsent([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path)) { return }
  $item = Get-Item -LiteralPath $Path -Force
  if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -or $item.PSIsContainer) { Fail "$Path 必须是普通文件" }
}

function Append-ProjectText([string]$Path, [string]$Text) {
  Assert-PlainFileOrAbsent $Path
  $prefix = if ((Test-Path -LiteralPath $Path) -and (Get-Item -LiteralPath $Path -Force).Length -gt 0) { "`r`n" } else { '' }
  [System.IO.File]::AppendAllText($Path, "$prefix$Text`r`n", [System.Text.UTF8Encoding]::new($false))
}

# 受管表的键只含 ASCII。双引号内还允许用 Unicode 转义表示同一个字符。
function Get-TomlKeyPattern([string]$Key) {
  $escaped = foreach ($character in $Key.ToCharArray()) {
    '(?:{0}|\\(?:u00|U000000)(?i:{1:x2}))' -f $character, [int]$character
  }
  return "(?:$Key|'$Key'|""$($escaped -join '')"")"
}

# 仅在字符串和数组之外识别表头，忽略注释和字符串内的括号。
function Get-TomlMultilineDelimiter([string]$Line, [string]$Delimiter, [ref]$ArrayDepth) {
  for ($i = 0; $i -lt $Line.Length; $i++) {
    $c = $Line[$i]
    if (-not $Delimiter) {
      if ($c -eq '#') { break }
      if ($c -eq '[') { $ArrayDepth.Value++ }
      if ($c -eq ']') { $ArrayDepth.Value-- }
      if ($c -ne '"' -and $c -ne "'") { continue }
      $Delimiter = [string]$c
      if ($Line.Substring($i).StartsWith($Delimiter * 3)) {
        $Delimiter = $Delimiter * 3
        $i += 2
      }
    } elseif ($Delimiter[0] -eq '"' -and $c -eq '\') {
      $i++
    } elseif ($c -eq $Delimiter[0] -and $Line.Substring($i).StartsWith($Delimiter)) {
      if ($Delimiter.Length -eq 3) {
        while ($i + 1 -lt $Line.Length -and $Line[$i + 1] -eq $c) { $i++ }
      }
      $Delimiter = ''
    }
  }
  if ($Delimiter.Length -eq 3) { return $Delimiter }
}

function Get-CodeGraphTables([string]$Path) {
  $tables = @{}
  if (-not (Test-Path -LiteralPath $Path)) { return $tables }
  $servers = Get-TomlKeyPattern 'mcp_servers'
  $service = Get-TomlKeyPattern 'codegraph'
  $prefix = '^\s*\[(?<array>\[)?\s*' + $servers + '\s*\.\s*' + $service + '\s*'
  # 已经由赋值定义的键不能通过追加同名表来合并。
  $conflict = '^\s*' + $servers + '\s*(?:=|\.\s*' + $service + '\s*[.=])'
  $header = $prefix + '(?:\.\s*(?<env>' + (Get-TomlKeyPattern 'env') + ')\s*)?\]\s*(?:#.*)?$'
  $active = $null
  $hasChild = $false
  $delimiter = $null
  $arrayDepth = 0
  foreach ($line in Get-Content -LiteralPath $Path) {
    $insideString = [bool]$delimiter
    $insideArray = $arrayDepth -gt 0
    if ($line.Contains('"""') -or $line.Contains("'''") -or $line.Contains('[') -or $line.Contains(']')) {
      $delimiter = Get-TomlMultilineDelimiter $line $delimiter ([ref]$arrayDepth)
    }
    if (-not $insideString -and -not $insideArray -and $conflict -and $line -cmatch $conflict) {
      Fail "$Path 的 CodeGraph 配置已由赋值定义，无法安全追加"
    }
    if ($insideString -or $delimiter) {
      # 不能让 args 数组里的多行字符串消失后恰好只剩两个合法参数。
      if ($active -eq 'main' -and -not $insideString) { $tables.main.Add('<multiline>') }
      continue
    }
    if (-not $insideArray -and $line -match '^\s*\[') {
      $active = $null
      $conflict = $null
      if ($line -cmatch ('^\s*\[(?<array>\[)?\s*' + $servers + '\s*\]')) {
        if ($Matches.ContainsKey('array')) { Fail "$Path 的 mcp_servers 数组表与 CodeGraph 冲突" }
        $conflict = '^\s*' + $service + '\s*[.=]'
        continue
      }
      if ($line -cnotmatch ($prefix + '(?=[.\]]|$)')) { continue }
      if ($Matches.ContainsKey('array')) { Fail "$Path 的 CodeGraph 数组表冲突" }
      if ($line -cnotmatch $header) {
        if ($line -cnotmatch ($prefix + '\.')) { Fail "$Path 的 CodeGraph 表头无效" }
        $hasChild = $true
        continue
      }
      $active = if ($Matches.ContainsKey('env')) { 'env' } else { 'main' }
      if ($tables.ContainsKey($active)) { Fail "$Path 的 CodeGraph $active 表重复" }
      $tables[$active] = [System.Collections.Generic.List[string]]::new()
    } elseif ($active) {
      $tables[$active].Add(($line -replace '#.*$', ''))
    }
  }
  if ($delimiter) { Fail "$Path 的 TOML 多行字符串未闭合" }
  if ($arrayDepth -ne 0) { Fail "$Path 的 TOML 方括号不匹配" }
  if (($hasChild -or $tables.Count) -and $tables.Count -ne 2) { Fail "$Path 存在不完整的 CodeGraph 表" }
  return $tables
}

function Normalize-AgentsHeadingTitle([string]$Text) {
  return (($Text -replace '[ \t]+', ' ').Trim()).ToUpperInvariant()
}

function Get-AgentsHeadingCandidates([string[]]$Lines, [string]$Heading) {
  $headingTitle = Normalize-AgentsHeadingTitle $Heading.Substring(3)
  $atxPattern = '^[ ]{0,3}##[ \t]+(?<content>.*)$'
  $setextUnderlinePattern = '^[ ]{0,3}-+[ \t]*$'
  $candidates = [System.Collections.Generic.List[object]]::new()
  for ($index = 0; $index -lt $Lines.Count; $index += 1) {
    $atxMatch = [regex]::Match($Lines[$index], $atxPattern)
    if ($atxMatch.Success) {
      $atxTitle = $atxMatch.Groups['content'].Value -replace '[ \t]+#+[ \t]*$', ''
      if ((Normalize-AgentsHeadingTitle $atxTitle) -eq $headingTitle) {
        [void]$candidates.Add([pscustomobject]@{ Index = $index; Kind = 'atx' })
      }
    }
    if ($index + 1 -lt $Lines.Count -and (Normalize-AgentsHeadingTitle $Lines[$index]) -eq $headingTitle -and $Lines[$index + 1] -match $setextUnderlinePattern) {
      [void]$candidates.Add([pscustomobject]@{ Index = $index; Kind = 'setext' })
    }
  }
  return $candidates
}

function Test-AgentsH2At([string[]]$Lines, [int]$Index) {
  if ($Lines[$Index] -match '^[ ]{0,3}##[ \t]+') { return $true }
  return $Index + 1 -lt $Lines.Count -and $Lines[$Index] -match '^[ ]{0,3}\S.*$' -and $Lines[$Index + 1] -match '^[ ]{0,3}-+[ \t]*$'
}

function Get-ManagedAgentsSection([string[]]$Lines, [string]$Heading) {
  $headingCandidates = @(Get-AgentsHeadingCandidates $Lines $Heading)
  if ($headingCandidates.Count -ne 1) {
    if ($headingCandidates.Count -eq 0) { return $null }
    Fail 'AGENTS.md 的 CodeGraph 与 RTK 受管标题重复'
  }
  $candidate = $headingCandidates[0]
  if ($candidate.Kind -ne 'atx' -or $Lines[$candidate.Index] -cne $Heading) { Fail 'AGENTS.md 的 CodeGraph 与 RTK 受管标题冲突' }
  $sectionLines = [System.Collections.Generic.List[string]]::new()
  for ($index = $candidate.Index; $index -lt $Lines.Count; $index += 1) {
    if ($index -gt $candidate.Index -and (Test-AgentsH2At $Lines $index)) { break }
    [void]$sectionLines.Add($Lines[$index])
  }
  while ($sectionLines.Count -gt 0 -and [string]::IsNullOrEmpty($sectionLines[$sectionLines.Count - 1])) {
    $sectionLines.RemoveAt($sectionLines.Count - 1)
  }
  return (($sectionLines -join "`n") + "`n")
}

function Assert-GitTargets([string[]]$Paths, [string]$IgnoreText) {
  # 非 Git 项目仍可接入。工作树的 .git 也可能是指向仓库的文件。
  $dir = [IO.DirectoryInfo]$script:Project
  while ($dir -and -not (Test-Path -LiteralPath (Join-Path $dir.FullName '.git'))) { $dir = $dir.Parent }
  if (-not $dir -and -not $env:GIT_DIR) { return }

  $tracked = @(git -C $script:Project ls-files --cached -- @Paths)
  if ($LASTEXITCODE -ne 0) { Fail "Git ls-files 失败（退出码 $LASTEXITCODE）" }
  if ($tracked.Count) { Fail "Git 已跟踪接入目标：$($tracked[0])" }
  # --verbose 同时返回让路径重新可见的最后一条否定规则。
  $rules = @(git -C $script:Project check-ignore --no-index --verbose --non-matching -- @Paths)
  if ($LASTEXITCODE -notin @(0, 1)) { Fail "Git check-ignore 失败（退出码 $LASTEXITCODE）" }
  # 按裸路径、目录、配置的查询顺序处理。目录尚未创建时，以带斜杠的匹配为准。
  $negatedDirectory = $null
  foreach ($rule in $rules) {
    if ($rule -match '^[^\t]*:[0-9]+:![^\t]*\t(.+)$') {
      if ($Matches[1].Contains('/')) { Fail "Git 忽略规则冲突：$rule" }
      $negatedDirectory = $Matches[1] + '/'
      continue
    }
    # Git 对被否定的目录可能返回无匹配，此时还要核对裸路径与目录规则。
    if ($rule -match '^::\t(\.[a-z]+/)$') {
      $folder = $Matches[1]
      if ($folder -ceq $negatedDirectory -or $IgnoreText -cmatch "(?m)^!?/?$([regex]::Escape($folder))\r?$") {
        Fail "Git 忽略规则未生效：$folder"
      }
    }
  }
}

function Configure-Project {
  $codexDirectory = Join-Path $script:Project '.codex'
  $codexConfigPath = Join-Path $codexDirectory 'config.toml'
  $zcodeDirectory = Join-Path $script:Project '.zcode'
  $zcodeConfigPath = Join-Path $zcodeDirectory 'config.json'
  $agentsPath = Join-Path $script:Project 'AGENTS.md'
  $ignorePath = Join-Path $script:Project '.gitignore'

  $wireCodex = $false; $wireZcode = $false
  if ($script:Client) {
    $wireCodex = ($script:Client -eq 'codex') -or ($script:Client -eq 'both')
    $wireZcode = ($script:Client -eq 'zcode') -or ($script:Client -eq 'both')
  } else {
    $wireCodex = Test-Path -LiteralPath $codexDirectory
    $wireZcode = Test-Path -LiteralPath $zcodeDirectory
    if (-not $wireCodex -and -not $wireZcode) {
      if ([Console]::IsInputRedirected) { Fail '未检测到 .codex/ 或 .zcode/ 客户端目录；请用 --client codex|zcode|both 指定要接入的客户端' }
      Write-Host 'Select the client to onboard for this project:'
      Write-Host '  1) Codex'
      Write-Host '  2) ZCode'
      Write-Host '  3) Both'
      $choice = Read-Host 'Enter number or name (q to quit)'
      switch ($choice) {
        '1' { $wireCodex = $true }
        '2' { $wireZcode = $true }
        '3' { $wireCodex = $true; $wireZcode = $true }
        'codex' { $wireCodex = $true }
        'zcode' { $wireZcode = $true }
        'both' { $wireCodex = $true; $wireZcode = $true }
        'q' { Note 'Cancelled: no client selected; nothing was written.'; return }
        default { Fail "Invalid selection: $choice" }
      }
    }
  }

  if ($wireCodex -and (Test-Path -LiteralPath $codexDirectory)) {
    $codexItem = Get-Item -LiteralPath $codexDirectory -Force
    if (($codexItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0 -or -not $codexItem.PSIsContainer) { Fail '.codex 必须是非链接目录' }
  }
  if ($wireZcode -and (Test-Path -LiteralPath $zcodeDirectory)) {
    $zcodeItem = Get-Item -LiteralPath $zcodeDirectory -Force
    if (($zcodeItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0 -or -not $zcodeItem.PSIsContainer) { Fail '.zcode 必须是非链接目录' }
  }
  if ($wireCodex) { Assert-PlainFileOrAbsent $codexConfigPath }
  if ($wireZcode) { Assert-PlainFileOrAbsent $zcodeConfigPath }
  Assert-PlainFileOrAbsent $agentsPath
  Assert-PlainFileOrAbsent $ignorePath

  $needsCodexConfig = $false; $needsZcodeConfig = $false; $needsAgents = $false
  $needsIgnoreCodegraph = $false; $needsIgnoreCodex = $false; $needsIgnoreZcode = $false
  $agentsHeading = '## CodeGraph 与 RTK'
  $agentsBlockPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'references/managed-agents-block.md'
  if (-not (Test-Path -LiteralPath $agentsBlockPath -PathType Leaf)) { Fail "缺少受管段落模板：$agentsBlockPath" }
  $agentsBlock = (Get-Content -LiteralPath $agentsBlockPath -Raw).TrimEnd([char[]]"`r`n")
  if ([string]::IsNullOrWhiteSpace($agentsBlock)) { Fail "受管段落模板为空：$agentsBlockPath" }
  $managedMarker = '<!-- agent-toolchain-managed:v4 -->'

  if ($wireCodex) {
    $tables = Get-CodeGraphTables $codexConfigPath
    if ($tables.Count) {
      $mainBody = $tables.main -join "`n"
      $envBody = $tables.env -join "`n"
      if ($mainBody -cnotmatch '(?m)^\s*command\s*=\s*("codegraph"|''codegraph'')\s*$' -or
          $mainBody -cnotmatch '(?m)^\s*(args|"args"|''args'')\s*=\s*\[\s*("serve"|''serve'')\s*,\s*("--mcp"|''--mcp'')\s*,?\s*\]\s*$' -or
          $envBody -cnotmatch '(?m)^CODEGRAPH_TELEMETRY\s*=\s*"0"\s*$' -or
          $envBody -cnotmatch '(?m)^CODEGRAPH_NO_UPDATE_CHECK\s*=\s*"1"\s*$' -or
          $envBody -cnotmatch '(?m)^DO_NOT_TRACK\s*=\s*"1"\s*$') {
        Fail '.codex/config.toml 的 CodeGraph 配置冲突'
      }
    } else {
      $needsCodexConfig = $true
    }
  }

  $zcodeJson = $null
  if ($wireZcode) {
    if (Test-Path -LiteralPath $zcodeConfigPath) {
      $jsonText = Get-Content -LiteralPath $zcodeConfigPath -Raw
      $jsonOptions = @{ AsHashtable = $true; NoEnumerate = $true }
      if ($PSVersionTable.PSVersion -ge [version]'7.5') { $jsonOptions.DateKind = 'String' }
      try { $zcodeJson = ConvertFrom-Json -InputObject $jsonText @jsonOptions }
      catch { Fail ".zcode/config.json 不是有效的 JSON：$_" }
    } else {
      $zcodeJson = [ordered]@{}
    }
    if ($zcodeJson -isnot [System.Collections.IDictionary]) { Fail '.zcode/config.json 顶层必须是 JSON 对象' }
    if (-not $zcodeJson.Contains('mcp')) { $zcodeJson['mcp'] = [ordered]@{} }
    elseif ($zcodeJson['mcp'] -isnot [System.Collections.IDictionary]) { Fail '.zcode/config.json 的 mcp 必须是对象' }
    if (-not $zcodeJson['mcp'].Contains('servers')) { $zcodeJson['mcp']['servers'] = [ordered]@{} }
    elseif ($zcodeJson['mcp']['servers'] -isnot [System.Collections.IDictionary]) { Fail '.zcode/config.json 的 mcp.servers 必须是对象' }
    $zcodeServers = $zcodeJson['mcp']['servers']
    if ($zcodeServers.Contains('codegraph')) {
      $existing = $zcodeServers['codegraph']
      if ($existing -isnot [System.Collections.IDictionary] -or
          -not [object]::Equals($existing['command'], 'codegraph') -or
          ($existing.Contains('type') -and -not [object]::Equals($existing['type'], 'stdio')) -or
          $existing['args'] -isnot [array] -or $existing['args'].Count -ne 2 -or
          -not [object]::Equals($existing['args'][0], 'serve') -or
          -not [object]::Equals($existing['args'][1], '--mcp') -or
          $existing['env'] -isnot [System.Collections.IDictionary] -or
          -not [object]::Equals($existing['env']['CODEGRAPH_TELEMETRY'], '0') -or
          -not [object]::Equals($existing['env']['CODEGRAPH_NO_UPDATE_CHECK'], '1') -or
          -not [object]::Equals($existing['env']['DO_NOT_TRACK'], '1')) {
        Fail '.zcode/config.json 的 CodeGraph 配置冲突'
      }
    } else {
      $zcodeServers['codegraph'] = [ordered]@{
        type = 'stdio'
        command = 'codegraph'
        args = @('serve', '--mcp')
        env = [ordered]@{ CODEGRAPH_TELEMETRY = '0'; CODEGRAPH_NO_UPDATE_CHECK = '1'; DO_NOT_TRACK = '1' }
      }
      try {
        # 早期 PowerShell 7 截断时不发警告。根容器为第 0 层，解析时计为第 1 层。
        if ($PSVersionTable.PSVersion -lt [version]'7.2' -and (Test-Path -LiteralPath $zcodeConfigPath)) {
          $null = ConvertFrom-Json -InputObject $jsonText -Depth 101 @jsonOptions
        }
        $pendingZcodeConfig = ConvertTo-Json -InputObject $zcodeJson -Depth 100 -WarningAction Stop
      } catch { Fail ".zcode/config.json 无法安全序列化：$_" }
      $needsZcodeConfig = $true
    }
  }

  $agentsText = if (Test-Path -LiteralPath $agentsPath) { Get-Content -LiteralPath $agentsPath -Raw } else { '' }
  $agentsLines = @($agentsText -replace "`r`n", "`n" -split "`n")
  if ($agentsLines.Count -gt 0) { $agentsLines[0] = $agentsLines[0].TrimStart([char]0xFEFF) }
  # 保留行界，屏蔽围栏内的示例标题和标记。
  $fence = $null
  for ($i = 0; $i -lt $agentsLines.Count; $i++) {
    if ($fence) {
      if ($agentsLines[$i] -match $fence) { $fence = $null }
    } elseif ($agentsLines[$i] -match '^ {0,3}(`{3,}(?!`)(?=[^`]*$)|~{3,})') {
      $run = $Matches[1]
      $fence = '^ {0,3}' + $run[0] + '{' + $run.Length + ',}[ \t]*$'
    } else { continue }
    $agentsLines[$i] = ''
  }
  if (@(Get-AgentsHeadingCandidates $agentsLines '## AI 工具').Count -gt 0) {
    Fail 'AGENTS.md 包含旧版 AI 工具注入标题；请人工迁移为当前 CodeGraph 与 RTK 受管标题'
  }
  $managedAgentsSection = Get-ManagedAgentsSection $agentsLines $agentsHeading
  if ($null -ne $managedAgentsSection) {
    if (-not $managedAgentsSection.Contains($managedMarker)) {
      Note "AGENTS.md 的受管段落没有 ${managedMarker}；请让 AI 读取 $agentsBlockPath 并重写该段，保留项目特定补充。"
    }
  } else {
    if ($fence) { Fail 'AGENTS.md 代码围栏未闭合，无法追加受管段落' }
    $needsAgents = $true
  }

  $ignoreText = if (Test-Path -LiteralPath $ignorePath) { Get-Content -LiteralPath $ignorePath -Raw } else { '' }
  $targets = @('.codegraph', '.codegraph/')
  if ($wireCodex) { $targets += '.codex', '.codex/', '.codex/config.toml' }
  if ($wireZcode) { $targets += '.zcode', '.zcode/', '.zcode/config.json' }
  Assert-GitTargets $targets $ignoreText
  if ($ignoreText -cnotmatch '(?m)^/\.codegraph/\s*$') { $needsIgnoreCodegraph = $true }
  if ($wireCodex -and $ignoreText -cnotmatch '(?m)^/\.codex/\s*$') { $needsIgnoreCodex = $true }
  if ($wireZcode -and $ignoreText -cnotmatch '(?m)^/\.zcode/\s*$') { $needsIgnoreZcode = $true }

  if ($wireCodex) {
    if (-not (Test-Path -LiteralPath $codexDirectory)) { New-Item -ItemType Directory -Path $codexDirectory | Out-Null }
    if ($needsCodexConfig) {
      Append-ProjectText $codexConfigPath @'
[mcp_servers.codegraph]
command = "codegraph"
args = [
    "serve",
    "--mcp",
]

[mcp_servers.codegraph.env]
CODEGRAPH_TELEMETRY = "0"
CODEGRAPH_NO_UPDATE_CHECK = "1"
DO_NOT_TRACK = "1"
'@
    }
  }
  if ($wireZcode) {
    if (-not (Test-Path -LiteralPath $zcodeDirectory)) { New-Item -ItemType Directory -Path $zcodeDirectory | Out-Null }
    if ($needsZcodeConfig) {
      [IO.File]::WriteAllText($zcodeConfigPath, "$pendingZcodeConfig`n", [Text.UTF8Encoding]::new($false))
    }
  }
  if ($needsAgents) {
    Append-ProjectText $agentsPath $agentsBlock
  }
  $ignoreWrite = @()
  if ($needsIgnoreCodegraph) { $ignoreWrite += '/.codegraph/' }
  if ($needsIgnoreCodex) { $ignoreWrite += '/.codex/' }
  if ($needsIgnoreZcode) { $ignoreWrite += '/.zcode/' }
  if ($ignoreWrite.Count -gt 0) { Append-ProjectText $ignorePath ($ignoreWrite -join "`n") }
  Note '项目 CodeGraph、RTK 受管配置已就绪'
}

function Load-TrustedManifest {
  $script:Manifest = [ordered]@{
    CODEGRAPH_VERSION = '1.6.2'; CODEGRAPH_NPM_PACKAGE = '@colbymchenry/codegraph'; RTK_VERSION = '1.1.0'
    RTK_WIN32_X64_ASSET = 'rtk-x86_64-pc-windows-msvc.zip'; RTK_WIN32_X64_SHA256 = 'c9a8f7a8bad471e64a343314168f38d2399a06fa327cdf5772fb0e645d99ea6f'
  }
}

function Get-ToolValue([ValidateSet('codegraph', 'rtk')][string]$Tool, [ValidateSet('version', 'asset', 'sha', 'url')][string]$Field) {
  if ($Field -eq 'version') {
    if ($Tool -eq 'codegraph') { return $script:Manifest.CODEGRAPH_VERSION }
    return $script:Manifest.RTK_VERSION
  }
  if ($Tool -eq 'codegraph') { Fail "CodeGraph 只支持 version 字段；其余信息由 npm 管理" }
  $prefix = if ($script:PlatformName -eq 'win32-x64') { 'WIN32_X64' } else { Fail "未实现的平台：$script:PlatformName" }
  $keyPrefix = "RTK_$prefix"
  if ($Field -eq 'asset') { return $script:Manifest["${keyPrefix}_ASSET"] }
  if ($Field -eq 'sha') { return $script:Manifest["${keyPrefix}_SHA256"] }
  $version = Get-ToolValue $Tool 'version'
  $asset = Get-ToolValue $Tool 'asset'
  $repository = if ($Tool -eq 'codegraph') { 'colbymchenry/codegraph' } else { 'rtk-ai/rtk' }
  return "https://github.com/$repository/releases/download/v$version/$asset"
}

function Get-Sha256([string]$Path) { return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }

function Get-ToolDirectory([string]$Tool) { Join-Path $ToolchainHome $Tool }
function Get-VersionDirectory([string]$Tool, [string]$Version) { Join-Path (Get-ToolDirectory $Tool) $Version }
function Get-CurrentFile([string]$Tool) { Join-Path (Get-ToolDirectory $Tool) 'current.txt' }
function Get-NpmCommand {
  $npm = Get-Command npm.cmd -ErrorAction SilentlyContinue | Select-Object -First 1
  if (-not $npm) { $npm = Get-Command npm -ErrorAction SilentlyContinue | Select-Object -First 1 }
  if (-not $npm) { Fail '缺少 npm，无法全局安装 CodeGraph' }
  return $npm.Source
}
function Get-CodeGraphNpmPrefix {
  return (Join-Path $ToolchainHome 'npm')
}
function Get-CodeGraphNpmRoot {
  $output = @(& (Get-NpmCommand) --prefix (Get-CodeGraphNpmPrefix) root -g)
  if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace(($output -join '').Trim())) { Fail '无法确定 npm 全局包目录' }
  return ($output -join "`n").Trim()
}
function Get-CodeGraphNpmBinary { Join-Path (Get-CodeGraphNpmPrefix) 'codegraph.cmd' }
function Get-CodeGraphPackageManifest { Join-Path (Join-Path (Join-Path (Get-CodeGraphNpmRoot) '@colbymchenry') 'codegraph') 'package.json' }
function Get-InstalledCodeGraphVersion {
  $path = Get-CodeGraphPackageManifest
  if (-not (Test-Path -LiteralPath (Split-Path -Parent $path))) { return $null }
  if (-not (Test-Path -LiteralPath $path)) { Fail "CodeGraph 包缺少版本清单：$path" }
  Assert-PlainFileOrAbsent $path
  $package = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable -NoEnumerate
  if ($package -isnot [System.Collections.IDictionary] -or $package['version'] -isnot [string]) {
    Fail "$path 缺少有效的 CodeGraph 版本"
  }
  Assert-SafeVersion $package['version']
  return $package['version']
}

function Get-InstalledRtkVersion {
  $path = Get-CurrentFile 'rtk'
  if (-not (Test-Path -LiteralPath $path)) { return $null }
  Assert-PlainFileOrAbsent $path
  $version = Get-CurrentVersion 'rtk'
  if (-not $version) { Fail "$path 缺少有效的 RTK 版本" }
  return $version
}

function Test-CodeGraphNpmReady {
  try {
    $binary = Get-CodeGraphNpmBinary
    if (-not (Test-Path -LiteralPath $binary -PathType Leaf)) { return $false }
    if ((Get-InstalledCodeGraphVersion) -ne $script:Manifest.CODEGRAPH_VERSION) { return $false }
    $platformManifest = Join-Path (Join-Path (Join-Path (Join-Path (Get-CodeGraphNpmRoot) '@colbymchenry') 'codegraph') 'node_modules/@colbymchenry') "codegraph-$script:PlatformName/package.json"
    if (-not (Test-Path -LiteralPath $platformManifest -PathType Leaf)) { return $false }
    if ((Get-Content -LiteralPath $platformManifest -Raw | ConvertFrom-Json).version -ne $script:Manifest.CODEGRAPH_VERSION) { return $false }
    $publicPath = Join-Path $ToolchainBin 'codegraph.cmd'
    if (-not (Test-Path -LiteralPath $publicPath -PathType Leaf)) { return $false }
    $publicItem = Get-Item -LiteralPath $publicPath -Force
    if ($publicItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { return $false }
    if ((Get-Content -LiteralPath $publicPath -Raw) -cne (Get-CodeGraphLauncher)) { return $false }
    return (Invoke-ToolVersion 'codegraph' $binary) -eq $script:Manifest.CODEGRAPH_VERSION -and (Invoke-ToolVersion 'codegraph' $publicPath) -eq $script:Manifest.CODEGRAPH_VERSION
  } catch { return $false }
}
function Get-Binary([string]$Tool, [string]$Directory) {
  if ($Tool -eq 'codegraph') { return Get-CodeGraphNpmBinary }
  return Join-Path $Directory "$Tool.exe"
}

function Assert-SafeVersion([string]$Version) {
  if ($Version -notmatch '^[0-9]+(?:\.[0-9]+)+(?:-rc[0-9]+)?$') { Fail "不安全的版本号：$Version" }
}

function Get-PeMachine([string]$Path) {
  $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
  try {
    $reader = [System.IO.BinaryReader]::new($stream)
    if ($reader.ReadUInt16() -ne 0x5A4D) { Fail "不是 PE 文件：$Path" }
    $stream.Position = 0x3C
    $headerOffset = $reader.ReadInt32()
    if ($headerOffset -lt 0 -or $headerOffset -gt ($stream.Length - 6)) { Fail "PE 头无效：$Path" }
    $stream.Position = $headerOffset + 4
    return $reader.ReadUInt16()
  } finally {
    $stream.Dispose()
  }
}

function Assert-PeX64([string]$Path, [string]$Description) {
  if ((Get-PeMachine $Path) -ne 0x8664) { Fail "$Description 不是 x64 PE 文件" }
}

function Assert-NoReparsePoints([string]$Directory) {
  if ((Get-Item -LiteralPath $Directory -Force).Attributes -band [System.IO.FileAttributes]::ReparsePoint) { Fail "目录不能是重解析点：$Directory" }
  $reparse = Get-ChildItem -LiteralPath $Directory -Force -Recurse | Where-Object { $_.Attributes -band [System.IO.FileAttributes]::ReparsePoint } | Select-Object -First 1
  if ($reparse) { Fail "目录包含重解析点：$($reparse.FullName)" }
}

function Invoke-ToolVersion([string]$Tool, [string]$Binary) {
  $old = @{ RTK_TELEMETRY_DISABLED = $env:RTK_TELEMETRY_DISABLED; CODEGRAPH_TELEMETRY = $env:CODEGRAPH_TELEMETRY; CODEGRAPH_NO_UPDATE_CHECK = $env:CODEGRAPH_NO_UPDATE_CHECK; DO_NOT_TRACK = $env:DO_NOT_TRACK; CODEGRAPH_NO_DOWNLOAD = $env:CODEGRAPH_NO_DOWNLOAD }
  try {
    if ($Tool -eq 'rtk') { $env:RTK_TELEMETRY_DISABLED = '1' }
    if ($Tool -eq 'codegraph') { $env:CODEGRAPH_TELEMETRY = '0'; $env:CODEGRAPH_NO_UPDATE_CHECK = '1'; $env:DO_NOT_TRACK = '1'; $env:CODEGRAPH_NO_DOWNLOAD = '1' }
    $output = @(& $Binary --version)
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) { return $null }
    return ($output -join "`n").Trim()
  } finally {
    $env:RTK_TELEMETRY_DISABLED = $old.RTK_TELEMETRY_DISABLED; $env:CODEGRAPH_TELEMETRY = $old.CODEGRAPH_TELEMETRY; $env:CODEGRAPH_NO_UPDATE_CHECK = $old.CODEGRAPH_NO_UPDATE_CHECK; $env:DO_NOT_TRACK = $old.DO_NOT_TRACK; $env:CODEGRAPH_NO_DOWNLOAD = $old.CODEGRAPH_NO_DOWNLOAD
  }
}

function Verify-VersionDirectory([string]$Tool, [string]$Version, [string]$Directory = '') {
  if ($Tool -ne 'rtk') { Fail '只有 RTK 使用受管版本目录' }
  Assert-SafeVersion $Version
  if (-not $Directory) { $Directory = Get-VersionDirectory $Tool $Version }
  $toolDirectory = Get-ToolDirectory $Tool
  if (-not (Test-Path -LiteralPath $toolDirectory -PathType Container)) { Fail "安装验证失败：工具目录" }
  if (-not (Test-Path -LiteralPath $Directory -PathType Container)) { Fail "安装验证失败：版本目录" }
  Assert-NoReparsePoints $Directory
  $binary = Get-Binary $Tool $Directory
  $receiptPath = Join-Path $Directory 'receipt'
  if (-not (Test-Path -LiteralPath $binary -PathType Leaf) -or -not (Test-Path -LiteralPath $receiptPath -PathType Leaf)) { Fail '安装验证失败：二进制或 receipt' }
  $receipt = @{}
  foreach ($line in Get-Content -LiteralPath $receiptPath) {
    if ($line -notmatch '^([^=]+)=(.*)$' -or $receipt.ContainsKey($Matches[1])) { Fail '安装验证失败：receipt 格式' }
    $receipt[$Matches[1]] = $Matches[2]
  }
  if ($receipt.tool -ne $Tool -or $receipt.version -ne $Version -or $receipt.archive_sha256 -ne (Get-ToolValue $Tool 'sha') -or $receipt.binary_sha256 -ne (Get-Sha256 $binary)) { Fail '安装验证失败：receipt 摘要' }
  Assert-PeX64 $binary $Tool
  $expectedVersion = Get-ToolValue $Tool 'version'
  $versionOutput = Invoke-ToolVersion $Tool $binary
  if ($versionOutput -ne "rtk $expectedVersion") { Fail '安装验证失败：版本输出' }
}

function Get-CodeGraphLauncher {
@"
@echo off
setlocal
set "CODEGRAPH_TELEMETRY=0"
set "CODEGRAPH_NO_UPDATE_CHECK=1"
set "DO_NOT_TRACK=1"
set "CODEGRAPH_NO_DOWNLOAD=1"
"$ToolchainHome\npm\codegraph.cmd" %*
exit /b %ERRORLEVEL%
"@
}

function Get-LegacyRtkLauncher {
  @"
@echo off
setlocal
set "TOOLCHAIN_HOME=$ToolchainHome"
set "RTK_TELEMETRY_DISABLED=1"
set /p VERSION=<"%TOOLCHAIN_HOME%\rtk\current.txt"
"%TOOLCHAIN_HOME%\rtk\%VERSION%\rtk.exe" %*
exit /b %ERRORLEVEL%
"@
}

function Get-PublicToolBinary([string]$Tool) { return Join-Path $ToolchainBin "$Tool.exe" }

function Test-PublicToolBinary([string]$Tool, [string]$Version) {
  try {
    $publicPath = Get-PublicToolBinary $Tool
    $target = Get-Binary $Tool (Get-VersionDirectory $Tool $Version)
    if (-not (Test-Path -LiteralPath $publicPath -PathType Leaf) -or -not (Test-Path -LiteralPath $target -PathType Leaf)) { return $false }
    $publicItem = Get-Item -LiteralPath $publicPath -Force
    if ($publicItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { return $false }
    return (Get-Sha256 $publicPath) -eq (Get-Sha256 $target)
  } catch { return $false }
}

function Assert-LegacyRtkLauncherSafe {
  $legacyPath = Join-Path $ToolchainBin 'rtk.cmd'
  if (-not (Test-Path -LiteralPath $legacyPath)) { return }
  $legacyItem = Get-Item -LiteralPath $legacyPath -Force
  if (($legacyItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -or $legacyItem.PSIsContainer) { Fail "$legacyPath 必须是普通文件" }
  if ((Get-Content -LiteralPath $legacyPath -Raw) -cne (Get-LegacyRtkLauncher)) { Fail "$legacyPath 已被非受管理目标占用" }
}

function Ensure-CodeGraphLauncher {
  New-Item -ItemType Directory -Path $ToolchainBin -Force | Out-Null
  $path = Join-Path $ToolchainBin 'codegraph.cmd'
  $expected = Get-CodeGraphLauncher
  if (Test-Path -LiteralPath $path) {
    $current = Get-Content -LiteralPath $path -Raw
    if ($current -cne $expected) {
      if ($current -notmatch [regex]::Escape("set `"TOOLCHAIN_HOME=$ToolchainHome`"")) { Fail "$path 已被非受管理目标占用" }
      [System.IO.File]::WriteAllText($path, $expected, [System.Text.UTF8Encoding]::new($false))
    }
    return
  }
  [System.IO.File]::WriteAllText($path, $expected, [System.Text.UTF8Encoding]::new($false))
}

function Ensure-UserPath([string[]]$Directories) {
  $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
  $parts = @($userPath -split ';' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
  $additions = @()
  foreach ($candidate in $Directories) {
    if ([string]::IsNullOrWhiteSpace($candidate)) { continue }
    $alreadyPresent = $parts | Where-Object { $_.TrimEnd('\') -ieq $candidate.TrimEnd('\') } | Select-Object -First 1
    if (-not $alreadyPresent) { $additions += $candidate }
  }
  if ($additions.Count -gt 0) {
    $newUserPath = [string]::Join(';', $additions + $parts)
    [Environment]::SetEnvironmentVariable('Path', $newUserPath, 'User')
    Note '已将受管理命令目录加入当前用户 Path；新开的终端或 Codex task 才会读取该变更。'
  }
  foreach ($directory in $Directories) {
    if (-not (($env:Path -split ';') | Where-Object { $_.TrimEnd('\') -ieq $directory.TrimEnd('\') })) { $env:Path = "$directory;$env:Path" }
  }
}

function Get-CurrentVersion([string]$Tool) {
  $currentFile = Get-CurrentFile $Tool
  if (-not (Test-Path -LiteralPath $currentFile -PathType Leaf)) { return $null }
  $version = (Get-Content -LiteralPath $currentFile -Raw).Trim()
  if ($version -notmatch '^[0-9]+(?:\.[0-9]+)+(?:-rc[0-9]+)?$') { return $null }
  return $version
}

function Assert-RtkPublished([string]$Version) {
  if ((Get-CurrentVersion 'rtk') -ne $Version) { Fail 'RTK 当前版本不匹配' }
  if (Test-Path -LiteralPath (Join-Path $ToolchainBin 'rtk.cmd')) { Fail 'RTK 旧入口仍存在' }
  Verify-VersionDirectory 'rtk' $Version
  if (-not (Test-PublicToolBinary 'rtk' $Version)) { Fail 'RTK 原生公共入口验证失败' }
}

function Set-CurrentVersion([string]$Tool, [string]$Version) {
  Verify-VersionDirectory $Tool $Version
  $toolDirectory = Get-ToolDirectory $Tool
  Assert-NoReparsePoints $toolDirectory
  $currentFile = Get-CurrentFile $Tool
  if ((Test-Path -LiteralPath $currentFile) -and -not (Test-Path -LiteralPath $currentFile -PathType Leaf)) { Fail "current 不是普通文件：$currentFile" }
  Assert-LegacyRtkLauncherSafe
  $legacyPath = Join-Path $ToolchainBin 'rtk.cmd'
  $publicPath = Get-PublicToolBinary $Tool
  $needsBinary = -not (Test-PublicToolBinary $Tool $Version)
  if ($needsBinary -and (Test-Path -LiteralPath $publicPath)) {
    Assert-PlainFileOrAbsent $publicPath
    $currentVersion = Get-CurrentVersion $Tool
    if (-not $currentVersion -or -not (Test-PublicToolBinary $Tool $currentVersion)) { Fail "$publicPath 已被非受管理目标占用" }
  }

  # 只登记已完成的替换。入口、旧启动器和版本记录共用一次验证和回滚。
  $changes = [Collections.Generic.Stack[object]]::new()
  $id = [Guid]::NewGuid().ToString('N')
  function Publish-RtkFile([string]$Path, [string]$Candidate) {
    $backup = $null
    if (Test-Path -LiteralPath $Path) {
      $backup = "$Path.$id.bak"
      if ($Candidate) { [IO.File]::Replace($Candidate, $Path, $backup) }
      else { [IO.File]::Move($Path, $backup) }
    } else {
      [IO.File]::Move($Candidate, $Path)
    }
    $changes.Push(@{ Path = $Path; Backup = $backup })
  }

  New-Item -ItemType Directory -Path $ToolchainBin -Force | Out-Null
  $binaryTemp = "$publicPath.$id.tmp"
  $currentTemp = "$currentFile.$id.tmp"
  try {
    [IO.File]::WriteAllText($currentTemp, "$Version`n", [Text.UTF8Encoding]::new($false))
    if ($needsBinary) {
      $target = Get-Binary $Tool (Get-VersionDirectory $Tool $Version)
      New-Item -ItemType HardLink -Path $binaryTemp -Target $target | Out-Null
      Publish-RtkFile $publicPath $binaryTemp
    }
    if (Test-Path -LiteralPath $legacyPath) { Publish-RtkFile $legacyPath }
    Publish-RtkFile $currentFile $currentTemp
    try { Assert-RtkPublished $Version } catch { Fail "$Tool 发布后验证失败：$_" }
    Ensure-UserPath @($ToolchainBin)
  } catch {
    foreach ($change in $changes) {
      try {
        if ($change.Backup) { [IO.File]::Move($change.Backup, $change.Path, $true) }
        else { [IO.File]::Delete($change.Path) }
      } catch {
        Write-Warning "恢复 $($change.Path) 失败，备份路径 $($change.Backup)：$_"
      }
    }
    throw
  } finally {
    foreach ($file in $binaryTemp, $currentTemp) {
      try { [IO.File]::Delete($file) } catch { Write-Warning "清理 $file 失败：$_" }
    }
  }
  foreach ($change in $changes) {
    if ($change.Backup) {
      try { [IO.File]::Delete($change.Backup) } catch { Write-Warning "清理 $($change.Backup) 失败：$_" }
    }
  }
}

function Test-Ready([string]$Tool) {
  try {
    if ($Tool -eq 'codegraph') { return Test-CodeGraphNpmReady }
    Assert-RtkPublished (Get-ToolValue $Tool 'version')
    return $true
  } catch { return $false }
}

function Test-QuickReady([string]$Tool) {
  try {
    if ($Tool -eq 'codegraph') { return Test-CodeGraphNpmReady }
    $version = Get-ToolValue $Tool 'version'
    if ((Get-CurrentVersion $Tool) -ne $version) { return $false }
    if ($Tool -eq 'rtk' -and (Test-Path -LiteralPath (Join-Path $ToolchainBin 'rtk.cmd'))) { return $false }
    $directory = Get-VersionDirectory $Tool $version
    if (-not (Test-Path -LiteralPath $directory -PathType Container)) { return $false }
    Assert-NoReparsePoints $directory
    $binary = Get-Binary $Tool $directory
    $receiptPath = Join-Path $directory 'receipt'
    if (-not (Test-Path -LiteralPath $binary -PathType Leaf) -or -not (Test-Path -LiteralPath $receiptPath -PathType Leaf)) { return $false }
    $receipt = @{}
    foreach ($line in Get-Content -LiteralPath $receiptPath) {
      if ($line -notmatch '^([^=]+)=(.*)$' -or $receipt.ContainsKey($Matches[1])) { return $false }
      $receipt[$Matches[1]] = $Matches[2]
    }
    if ($receipt.tool -ne $Tool -or $receipt.version -ne $version) { return $false }
    return Test-PublicToolBinary $Tool $version
  } catch { return $false }
}

function Assert-Timeout([string]$Name, [string]$Value) {
  $number = 0
  if (-not [int]::TryParse($Value, [ref]$number) -or $number -lt 1 -or $number -gt 300) { Fail "$Name 必须是 1 到 300 的整数" }
  return $number
}

function Detect-Proxy {
  $script:DownloadProxy = $null; $script:DownloadProxySource = 'direct'
  $explicitProxy = [Environment]::GetEnvironmentVariable('AGENT_TOOLCHAIN_PROXY', 'Process')
  if (-not [string]::IsNullOrWhiteSpace($explicitProxy)) {
    if ($explicitProxy -in @('direct', 'none')) { return }
    $script:DownloadProxy = $explicitProxy; $script:DownloadProxySource = 'explicit'; return
  }
  foreach ($candidate in @(
    @{ Name = 'HTTPS_PROXY'; Source = 'environment' },
    @{ Name = 'https_proxy'; Source = 'environment' },
    @{ Name = 'ALL_PROXY'; Source = 'environment' },
    @{ Name = 'all_proxy'; Source = 'environment' }
  )) {
    $value = [Environment]::GetEnvironmentVariable($candidate.Name, 'Process')
    if (-not [string]::IsNullOrWhiteSpace($value)) { $script:DownloadProxy = $value; $script:DownloadProxySource = $candidate.Source; return }
  }
  try {
    $target = [Uri]'https://github.com/'
    $proxy = [System.Net.WebRequest]::GetSystemWebProxy().GetProxy($target)
    if ($proxy -and $proxy.Host -ne $target.Host) { $script:DownloadProxy = $proxy.AbsoluteUri; $script:DownloadProxySource = 'Windows-system' }
  } catch { }
}

function Network-Preflight {
  $connectValue = if ($env:AGENT_TOOLCHAIN_CONNECT_TIMEOUT_SECONDS) { $env:AGENT_TOOLCHAIN_CONNECT_TIMEOUT_SECONDS } else { '10' }
  $requestValue = if ($env:AGENT_TOOLCHAIN_REQUEST_TIMEOUT_SECONDS) { $env:AGENT_TOOLCHAIN_REQUEST_TIMEOUT_SECONDS } else { '90' }
  $script:ConnectTimeout = Assert-Timeout 'AGENT_TOOLCHAIN_CONNECT_TIMEOUT_SECONDS' $connectValue
  $script:RequestTimeout = Assert-Timeout 'AGENT_TOOLCHAIN_REQUEST_TIMEOUT_SECONDS' $requestValue
  Detect-Proxy
  if ($script:DownloadProxySource -eq 'direct') {
    Note "网络预检：直连 GitHub；未检测到代理。连接超时 $($script:ConnectTimeout)s，请求超时 $($script:RequestTimeout)s。"
    Note '网络提示：若连接或下载缓慢，设置 AGENT_TOOLCHAIN_PROXY=<scheme://host:port> 后重试；系统代理不可用时设置 AGENT_TOOLCHAIN_PROXY=direct 强制直连。'
  } else {
    Note "网络预检：使用 $script:DownloadProxySource 代理；连接超时 $($script:ConnectTimeout)s，请求超时 $($script:RequestTimeout)s。"
  }
}

function Invoke-Curl([string[]]$Arguments) {
  $curl = Get-Command curl.exe -ErrorAction Stop | Select-Object -First 1
  $curlArguments = @()
  if ($script:DownloadProxy) {
    $curlArguments += @('--proxy', $script:DownloadProxy)
  } else {
    $curlArguments += @('--noproxy', '*')
  }
  $curlArguments += $Arguments
  & $curl.Source @curlArguments
  if ($LASTEXITCODE -ne 0) { Fail 'GitHub 下载失败或超时；请检查网络/代理后重试。可设置 AGENT_TOOLCHAIN_PROXY=<scheme://host:port>，或设置 AGENT_TOOLCHAIN_PROXY=direct 强制直连；不会写入项目配置。' }
}

function Download-Archive([string]$Url, [string]$Archive, [string]$WorkDirectory, [string]$Label) {
  $segmentsText = if ($env:AGENT_TOOLCHAIN_DOWNLOAD_WORKERS) { $env:AGENT_TOOLCHAIN_DOWNLOAD_WORKERS } else { '4' }
  $segments = 0
  if (-not [int]::TryParse($segmentsText, [ref]$segments) -or $segments -lt 1 -or $segments -gt 8) { Fail 'AGENT_TOOLCHAIN_DOWNLOAD_WORKERS 必须是 1 到 8 的整数' }
  $headers = Join-Path $WorkDirectory 'range-headers'
  Note "下载 ${Label}：获取受信任 release asset 信息"
  Invoke-Curl @('--fail', '--location', '--silent', '--show-error', '--http1.1', '--retry', '3', '--retry-delay', '2', '--connect-timeout', "$script:ConnectTimeout", '--max-time', "$script:RequestTimeout", '--proto', '=https', '--proto-redir', '=https', '--tlsv1.2', '--range', '0-0', '--dump-header', $headers, '--output', 'NUL', $Url)
  $headerText = Get-Content -LiteralPath $headers -Raw
  $rangeMatch = [regex]::Match($headerText, '(?im)^content-range:\s*bytes\s+\d+-\d+/(\d+)\s*$')
  $locationMatches = [regex]::Matches($headerText, '(?im)^location:\s*(https://\S+)\s*$')
  if (-not $rangeMatch.Success -or $locationMatches.Count -eq 0) { Fail '无法从 Range 响应确定下载大小或 release asset 地址' }
  $total = [int64]$rangeMatch.Groups[1].Value
  $assetUrl = $locationMatches[$locationMatches.Count - 1].Groups[1].Value
  if ($assetUrl -notlike 'https://release-assets.githubusercontent.com/*') { Fail '下载重定向不是受信任的 GitHub release asset' }
  $chunk = [int64][Math]::Ceiling($total / $segments)
  for ($index = 0; $index -lt $segments; $index += 1) {
    $start = [int64]$index * $chunk
    if ($start -ge $total) { break }
    $end = [Math]::Min($total - 1, $start + $chunk - 1)
    Note "下载 ${Label}：分段 $($index + 1)/$segments"
    Invoke-Curl @('--fail', '--location', '--silent', '--show-error', '--http1.1', '--retry', '3', '--retry-delay', '2', '--connect-timeout', "$script:ConnectTimeout", '--max-time', "$script:RequestTimeout", '--proto', '=https', '--proto-redir', '=https', '--tlsv1.2', '--range', "$start-$end", '--output', (Join-Path $WorkDirectory "part-$index"), $assetUrl)
  }
  $output = [System.IO.File]::Open($Archive, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write)
  try {
    for ($index = 0; $index -lt $segments; $index += 1) {
      $part = Join-Path $WorkDirectory "part-$index"
      if (-not (Test-Path -LiteralPath $part -PathType Leaf)) { break }
      $input = [System.IO.File]::OpenRead($part)
      try { $input.CopyTo($output) } finally { $input.Dispose() }
    }
  } finally { $output.Dispose() }
  if ((Get-Item -LiteralPath $Archive).Length -ne $total) { Fail '分段下载大小不匹配' }
}

function Assert-SafeZip([string]$Archive) {
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  $zip = [System.IO.Compression.ZipFile]::OpenRead($Archive)
  try {
    if ($zip.Entries.Count -eq 0) { Fail '归档为空' }
    foreach ($entry in $zip.Entries) {
      $name = $entry.FullName.Replace('\', '/')
      if ($name.StartsWith('/') -or $name -match '^[A-Za-z]:/' -or $name -match '(^|/)\.\.(/|$)') { Fail '归档包含危险路径' }
      $type = ($entry.ExternalAttributes -shr 16) -band 0xF000
      if ($type -eq 0xA000) { Fail '归档包含符号链接' }
    }
  } finally { $zip.Dispose() }
}

function Install-Tool([ValidateSet('codegraph', 'rtk')][string]$Tool) {
  if ($Tool -ne 'rtk') { Fail 'CodeGraph 必须通过官方 npm 包安装' }
  $version = Get-ToolValue $Tool 'version'
  if (Test-Ready $Tool) { Note "$Tool $version 已就绪"; return }
  $destination = Get-VersionDirectory $Tool $version
  if (Test-Path -LiteralPath $destination) {
    if ($script:DryRun) {
      Verify-VersionDirectory $Tool $version
      Note "dry-run: 发布已校验的 $Tool $version 到 $ToolchainBin\\$Tool.exe"
      return
    }
    Set-CurrentVersion $Tool $version
    Note "$Tool $version 已发布"
    return
  }
  if ($script:DryRun) {
    Note "dry-run: 下载 $(Get-ToolValue $Tool 'url')"
    Note "dry-run: 验证 SHA-256 $(Get-ToolValue $Tool 'sha')"
    Note "dry-run: 安装到 $destination 并创建 $ToolchainBin\\$Tool.exe"
    return
  }
  $workDirectory = Join-Path ([System.IO.Path]::GetTempPath()) "agent-toolchain-$([Guid]::NewGuid().ToString('N'))"
  $stage = $null
  try {
    New-Item -ItemType Directory -Path $workDirectory -Force | Out-Null
    $archive = Join-Path $workDirectory (Get-ToolValue $Tool 'asset')
    Download-Archive (Get-ToolValue $Tool 'url') $archive $workDirectory "$Tool $version"
    if ((Get-Sha256 $archive) -ne (Get-ToolValue $Tool 'sha')) { Fail "$Tool 下载摘要不匹配" }
    Assert-SafeZip $archive
    $extract = Join-Path $workDirectory 'extract'
    Expand-Archive -LiteralPath $archive -DestinationPath $extract -Force
    Assert-NoReparsePoints $extract
    $candidates = @(Get-ChildItem -LiteralPath $extract -Filter "$Tool.exe" -File -Recurse)
    if ($candidates.Count -ne 1) { Fail "归档中 $Tool binary 数量异常" }
    Assert-PeX64 $candidates[0].FullName $Tool
    $toolDirectory = Get-ToolDirectory $Tool
    New-Item -ItemType Directory -Path $toolDirectory -Force | Out-Null
    Assert-NoReparsePoints $toolDirectory
    $stage = Join-Path $toolDirectory ".install-$version-$([Guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Path $stage | Out-Null
    $bundleRoot = $candidates[0].Directory.FullName
    Get-ChildItem -LiteralPath $bundleRoot -Force | Copy-Item -Destination $stage -Recurse -Force
    $binary = Get-Binary $Tool $stage
    $receipt = @("tool=$Tool", "version=$version", "archive_sha256=$(Get-Sha256 $archive)", "binary_sha256=$(Get-Sha256 $binary)", "url=$(Get-ToolValue $Tool 'url')")
    [System.IO.File]::WriteAllLines((Join-Path $stage 'receipt'), $receipt, [System.Text.UTF8Encoding]::new($false))
    Verify-VersionDirectory $Tool $version $stage
    Move-Item -LiteralPath $stage -Destination $destination
    $stage = $null
    Set-CurrentVersion $Tool $version
    Note "$Tool $version 已安装"
  } finally {
    if ($stage -and (Test-Path -LiteralPath $stage)) { Remove-Item -LiteralPath $stage -Recurse -Force }
    if (Test-Path -LiteralPath $workDirectory) { Remove-Item -LiteralPath $workDirectory -Recurse -Force }
  }
}

function Install-CodeGraphNpm {
  $npm = Get-NpmCommand
  $node = Get-Command node.exe -ErrorAction SilentlyContinue | Select-Object -First 1
  if (-not $node) { $node = Get-Command node -ErrorAction SilentlyContinue | Select-Object -First 1 }
  if (-not $node) { Fail '缺少 Node.js，无法全局安装 CodeGraph' }
  if (Test-CodeGraphNpmReady) { Note "CodeGraph npm $($script:Manifest.CODEGRAPH_VERSION) 已就绪"; return }
  if ($script:DryRun) {
    Note "dry-run: npm install --global --prefix $(Get-CodeGraphNpmPrefix) --ignore-scripts $($script:Manifest.CODEGRAPH_NPM_PACKAGE)@$($script:Manifest.CODEGRAPH_VERSION)"
    Note 'dry-run: 使用当前 npm registry 和代理设置；RTK 仍使用下方已校验的 GitHub release'
    return
  }
  Note "通过 npm 全局安装 CodeGraph $($script:Manifest.CODEGRAPH_VERSION)"
  New-Item -ItemType Directory -Path (Get-CodeGraphNpmPrefix) -Force | Out-Null
  $npmEnvironmentNames = @('NPM_CONFIG_FETCH_TIMEOUT', 'NPM_CONFIG_FETCH_RETRIES', 'NPM_CONFIG_FETCH_RETRY_MINTIMEOUT', 'NPM_CONFIG_FETCH_RETRY_MAXTIMEOUT')
  $previousNpmEnvironment = @{}
  foreach ($name in $npmEnvironmentNames) { $previousNpmEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }
  try {
    if (-not $env:NPM_CONFIG_FETCH_TIMEOUT) { $env:NPM_CONFIG_FETCH_TIMEOUT = "$($script:RequestTimeout * 1000)" }
    if (-not $env:NPM_CONFIG_FETCH_RETRIES) { $env:NPM_CONFIG_FETCH_RETRIES = '1' }
    if (-not $env:NPM_CONFIG_FETCH_RETRY_MINTIMEOUT) { $env:NPM_CONFIG_FETCH_RETRY_MINTIMEOUT = '1000' }
    if (-not $env:NPM_CONFIG_FETCH_RETRY_MAXTIMEOUT) { $env:NPM_CONFIG_FETCH_RETRY_MAXTIMEOUT = '10000' }
    & $npm install --global --prefix (Get-CodeGraphNpmPrefix) --ignore-scripts --no-audit --no-fund "$($script:Manifest.CODEGRAPH_NPM_PACKAGE)@$($script:Manifest.CODEGRAPH_VERSION)"
    if ($LASTEXITCODE -ne 0) { Fail 'CodeGraph npm 安装失败或超时；请检查 npm registry、代理和 Node 环境' }
  } finally {
    foreach ($name in $npmEnvironmentNames) {
      if ($null -eq $previousNpmEnvironment[$name]) { Remove-Item -Path "Env:$name" -ErrorAction SilentlyContinue } else { Set-Item -Path "Env:$name" -Value $previousNpmEnvironment[$name] }
    }
  }
  Ensure-CodeGraphLauncher
  Ensure-UserPath @($ToolchainBin)
  if (-not (Test-CodeGraphNpmReady)) { Fail 'CodeGraph npm 安装后验证失败' }
  Note "CodeGraph $($script:Manifest.CODEGRAPH_VERSION) 已通过 npm 全局安装"
}

function Invoke-WithCodeGraphEnvironment([scriptblock]$Block) {
  $old = @{ CODEGRAPH_TELEMETRY = $env:CODEGRAPH_TELEMETRY; CODEGRAPH_NO_UPDATE_CHECK = $env:CODEGRAPH_NO_UPDATE_CHECK; DO_NOT_TRACK = $env:DO_NOT_TRACK; CODEGRAPH_NO_DOWNLOAD = $env:CODEGRAPH_NO_DOWNLOAD }
  try {
    $env:CODEGRAPH_TELEMETRY = '0'; $env:CODEGRAPH_NO_UPDATE_CHECK = '1'; $env:DO_NOT_TRACK = '1'; $env:CODEGRAPH_NO_DOWNLOAD = '1'
    & $Block
  } finally {
    $env:CODEGRAPH_TELEMETRY = $old.CODEGRAPH_TELEMETRY; $env:CODEGRAPH_NO_UPDATE_CHECK = $old.CODEGRAPH_NO_UPDATE_CHECK; $env:DO_NOT_TRACK = $old.DO_NOT_TRACK; $env:CODEGRAPH_NO_DOWNLOAD = $old.CODEGRAPH_NO_DOWNLOAD
  }
}

function Assert-CodeGraphIndexSafe {
  $indexDirectory = Join-Path $script:Project '.codegraph'
  if (-not (Test-Path -LiteralPath $indexDirectory)) { return }
  $item = Get-Item -LiteralPath $indexDirectory -Force
  if (-not $item.PSIsContainer) { Fail '.codegraph 必须是目录' }
  Assert-NoReparsePoints $indexDirectory
}

function Invoke-Doctor {
  $failed = $false
  if ($script:Quick) {
    foreach ($tool in @('codegraph', 'rtk')) {
      if (Test-QuickReady $tool) { Note "$($tool): ready ($(Get-Binary $tool (Get-VersionDirectory $tool (Get-ToolValue $tool 'version'))))" } else { Note "$($tool): missing"; $failed = $true }
    }
    Note 'codegraph-index: skipped (--quick)'
    if ($failed) { Fail '健康检查未通过' }
    return
  }
  Assert-CodeGraphIndexSafe
  foreach ($tool in @('codegraph', 'rtk')) {
    if (Test-Ready $tool) { Note "$($tool): ready ($(Get-Binary $tool (Get-VersionDirectory $tool (Get-ToolValue $tool 'version'))))" } else { Note "$($tool): missing"; $failed = $true }
  }
  $indexDirectory = Join-Path $script:Project '.codegraph'
  if ((Test-Ready 'codegraph') -and (Test-Path -LiteralPath $indexDirectory -PathType Container) -and (Get-ChildItem -LiteralPath $indexDirectory -Force | Where-Object { $_.Name -ne '.gitignore' } | Select-Object -First 1)) {
    Invoke-WithCodeGraphEnvironment { Push-Location -LiteralPath $script:Project; try { & (Get-Binary 'codegraph' (Get-VersionDirectory 'codegraph' (Get-ToolValue 'codegraph' 'version'))) status; if ($LASTEXITCODE -ne 0) { Fail 'CodeGraph 索引状态异常' } } finally { Pop-Location } }
  } else { Note 'codegraph-index: needs_init'; $failed = $true }
  if ($failed) { Fail '健康检查未通过' }
}

function Invoke-Bootstrap {
  if ($script:Apply -eq $script:DryRun) { Fail 'bootstrap 必须且只能指定 --dry-run 或 --apply' }
  $codeGraphVersion = Get-InstalledCodeGraphVersion
  $rtkVersion = Get-InstalledRtkVersion
  if (($codeGraphVersion -and $codeGraphVersion -ne $script:Manifest.CODEGRAPH_VERSION) -or
      ($rtkVersion -and $rtkVersion -ne $script:Manifest.RTK_VERSION)) {
    Fail '已安装的受管版本与目标版本不同，请使用 upgrade'
  }
  Install-ManagedTools
}

function Install-ManagedTools {
  Network-Preflight
  Install-CodeGraphNpm
  Install-Tool 'rtk'
  if ($script:Apply -and (Test-Ready 'codegraph')) { Invoke-WithCodeGraphEnvironment { & (Get-Binary 'codegraph' (Get-VersionDirectory 'codegraph' (Get-ToolValue 'codegraph' 'version'))) telemetry off | Out-Null } }
  if ($script:Apply -and (Test-Ready 'rtk')) {
    $env:RTK_TELEMETRY_DISABLED = '1'
    $telemetryOutput = @(& (Get-Binary 'rtk' (Get-VersionDirectory 'rtk' (Get-ToolValue 'rtk' 'version'))) telemetry disable)
    $telemetryExitCode = $LASTEXITCODE
    if ($telemetryExitCode -ne 0) { Fail "RTK telemetry disable 失败：$telemetryExitCode $($telemetryOutput -join ' ')" }
  }
}

function Invoke-InitCodeGraph {
  if (-not (Test-Ready 'codegraph')) { Fail 'CodeGraph 尚未安装' }
  $indexDirectory = Join-Path $script:Project '.codegraph'
  Assert-CodeGraphIndexSafe
  if (Test-Path -LiteralPath $indexDirectory -PathType Container) {
    if (Get-ChildItem -LiteralPath $indexDirectory -Force | Where-Object { $_.Name -ne '.gitignore' } | Select-Object -First 1) {
      Note '.codegraph 已有索引；执行增量同步'
      Invoke-WithCodeGraphEnvironment { Push-Location -LiteralPath $script:Project; try { $binary = Get-CodeGraphNpmBinary; & $binary sync; if ($LASTEXITCODE -ne 0) { Fail 'CodeGraph sync 失败' }; & $binary status; if ($LASTEXITCODE -ne 0) { Fail 'CodeGraph status 失败' } } finally { Pop-Location } }
      return
    }
  }
  Invoke-WithCodeGraphEnvironment { Push-Location -LiteralPath $script:Project; try { $binary = Get-Binary 'codegraph' (Get-VersionDirectory 'codegraph' (Get-ToolValue 'codegraph' 'version')); & $binary init; if ($LASTEXITCODE -ne 0) { Fail 'CodeGraph init 失败' }; & $binary status; if ($LASTEXITCODE -ne 0) { Fail 'CodeGraph status 失败' } } finally { Pop-Location } }
}

function Invoke-RebuildCodeGraphIndex {
  if (-not (Test-Ready 'codegraph')) { Fail 'CodeGraph 尚未安装' }
  $indexDirectory = Join-Path $script:Project '.codegraph'
  Assert-CodeGraphIndexSafe
  Invoke-WithCodeGraphEnvironment {
    Push-Location -LiteralPath $script:Project
    try {
      $binary = Get-Binary 'codegraph' (Get-VersionDirectory 'codegraph' (Get-ToolValue 'codegraph' 'version'))
      if ((Test-Path -LiteralPath $indexDirectory -PathType Container) -and (Get-ChildItem -LiteralPath $indexDirectory -Force | Where-Object { $_.Name -ne '.gitignore' } | Select-Object -First 1)) {
        Note 'CodeGraph 版本已变化；执行全量索引重建'
        & $binary index
        if ($LASTEXITCODE -ne 0) { Fail 'CodeGraph index 失败' }
      } else {
        Note '.codegraph 不存在或为空；初始化当前版本索引'
        & $binary init
        if ($LASTEXITCODE -ne 0) { Fail 'CodeGraph init 失败' }
      }
      & $binary status
      if ($LASTEXITCODE -ne 0) { Fail 'CodeGraph status 失败' }
    } finally { Pop-Location }
  }
}

function Get-PendingIndexPath {
  # 工具安装是用户级的，未完成的索引重建只属于当前项目。
  $projectKey = $script:Project.TrimEnd('\', '/').ToUpperInvariant()
  $sha = [Security.Cryptography.SHA256]::Create()
  try { $id = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($projectKey))).Replace('-', '') }
  finally { $sha.Dispose() }
  return Join-Path $ToolchainHome ".index-pending-$id"
}

function Invoke-Upgrade {
  if ($script:Apply -eq $script:DryRun) { Fail 'upgrade 必须且只能指定 --dry-run 或 --apply' }
  $versionChanged = (Get-InstalledCodeGraphVersion) -ne $script:Manifest.CODEGRAPH_VERSION
  $null = Get-InstalledRtkVersion
  $marker = Get-PendingIndexPath
  $pending = Test-Path -LiteralPath $marker
  if ($pending) {
    $item = Get-Item -LiteralPath $marker -Force
    if (-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        (Get-ChildItem -LiteralPath $marker -Force | Select-Object -First 1)) {
      Fail "无效的待重建记录：$marker"
    }
  }
  $rebuild = $versionChanged -or $pending
  if ($rebuild) {
    Assert-CodeGraphIndexSafe
    if ($script:Apply -and -not $pending) {
      New-Item -ItemType Directory -Path $marker -Force | Out-Null
    }
  }
  if (-not (Test-Ready 'codegraph') -or -not (Test-Ready 'rtk')) {
    Install-ManagedTools
  } else {
    Note 'CodeGraph、RTK 已就绪，无需下载'
  }
  if ($script:DryRun) {
    if ($rebuild) { Note 'dry-run: 将执行 codegraph index 全量重建，索引缺失或为空则初始化' }
    else { Note 'dry-run: 将保留现有索引' }
    Note 'dry-run: 将运行完整 doctor'
    return
  }
  if ($rebuild) {
    Invoke-RebuildCodeGraphIndex
    [IO.Directory]::Delete($marker)
  } else { Note '保留现有索引' }
  Invoke-Doctor
}

function Invoke-Maintain {
  if (-not (Test-Ready 'codegraph')) { Fail 'CodeGraph 尚未安装' }
  Assert-CodeGraphIndexSafe
  Invoke-WithCodeGraphEnvironment { Push-Location -LiteralPath $script:Project; try { $binary = Get-Binary 'codegraph' (Get-VersionDirectory 'codegraph' (Get-ToolValue 'codegraph' 'version')); & $binary status; if ($LASTEXITCODE -ne 0) { Fail 'CodeGraph status 失败' }; if ($script:Sync) { & $binary sync; if ($LASTEXITCODE -ne 0) { Fail 'CodeGraph sync 失败' } } } finally { Pop-Location } }
}

function Invoke-Rollback {
  if (-not $script:RollbackTool -or -not $script:RollbackVersion) { Fail 'rollback 需要工具和版本' }
  if ($script:RollbackTool -eq 'codegraph') { Fail 'CodeGraph 使用 npm 固定版本安装，不支持此回滚命令' }
  if ($script:RollbackTool -ne 'rtk') { Fail "未知回滚工具：$($script:RollbackTool)" }
  Assert-SafeVersion $script:RollbackVersion
  Set-CurrentVersion $script:RollbackTool $script:RollbackVersion
  Note "$($script:RollbackTool) 已切换到 $($script:RollbackVersion)"
}

Parse-Arguments
switch ($script:Action) {
  'configure' { Check-Project; Configure-Project }
  'doctor' { $script:PlatformName = Get-PlatformName; Check-Project; Load-TrustedManifest; Invoke-Doctor }
  'bootstrap' { $script:PlatformName = Get-PlatformName; Check-Project; Load-TrustedManifest; Invoke-Bootstrap }
  'upgrade' { $script:PlatformName = Get-PlatformName; Check-Project; Load-TrustedManifest; Invoke-Upgrade }
  'init-codegraph' { $script:PlatformName = Get-PlatformName; Check-Project; Load-TrustedManifest; Invoke-InitCodeGraph }
  'maintain' { $script:PlatformName = Get-PlatformName; Check-Project; Load-TrustedManifest; Invoke-Maintain }
  'rollback' { $script:PlatformName = Get-PlatformName; Load-TrustedManifest; Invoke-Rollback }
  'help' { Show-Usage }
  '-h' { Show-Usage }
  '--help' { Show-Usage }
  '' { Show-Usage }
  default { Show-Usage; Fail "未知操作：$script:Action" }
}
