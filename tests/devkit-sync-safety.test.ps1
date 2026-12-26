param([string]$DevKitRoot = (Split-Path -Parent $PSScriptRoot))
$ErrorActionPreference = 'Stop'

$module = Import-Module (Join-Path $DevKitRoot 'src/DevKit.Engine.psm1') -Force -DisableNameChecking -PassThru
$root = Join-Path ([IO.Path]::GetTempPath()) "devkit-safety-test-$([guid]::NewGuid().ToString('N'))"
$null = New-Item -ItemType Directory -Path $root
$failures = [Collections.Generic.List[string]]::new()

function Assert-Safe($Condition, [string]$Message) {
    if (-not $Condition) { $failures.Add($Message) }
}

function Get-TreeSnapshot([string]$DirPath) {
    if (-not (Test-Path -LiteralPath $DirPath -PathType Container)) { return '' }
    $entries = Get-ChildItem -LiteralPath $DirPath -Recurse -Force | Sort-Object FullName
    $lines = foreach ($entry in $entries) {
        $rel = $entry.FullName.Substring($DirPath.Length).TrimStart('\', '/').Replace('\', '/')
        if ($entry.PSIsContainer) { "D:$rel" } else { "F:${rel}:$(Get-DevKitSha256 -Path $entry.FullName)" }
    }
    return ($lines -join "`n")
}

function Reset-Dir([string]$DirPath) {
    if (Test-Path -LiteralPath $DirPath) { Remove-Item -LiteralPath $DirPath -Recurse -Force }
    $null = New-Item -ItemType Directory -Path $DirPath -Force
}

try {
    $devKit = Join-Path $root 'devkit'
    $project = Join-Path $root 'project'
    $stateDir = Join-Path $root 'state'
    $outside = Join-Path $root 'outside'
    $null = New-Item -ItemType Directory -Path (Join-Path $devKit 'core/skills/skill-a'), (Join-Path $devKit 'core/skills/skill-b'), (Join-Path $devKit 'registry'), $project, $stateDir, $outside -Force

    $fileA = Join-Path $devKit 'core/skills/skill-a/SKILL.md'
    $fileB = Join-Path $devKit 'core/skills/skill-b/SKILL.md'
    Set-Content -LiteralPath $fileA -Value '# Skill A v1' -NoNewline
    Set-Content -LiteralPath $fileB -Value '# Skill B v1' -NoNewline
    $hashA1 = Get-DevKitSha256 -Path $fileA
    $hashB1 = Get-DevKitSha256 -Path $fileB

    $sentinel = Join-Path $outside 'sentinel.txt'
    Set-Content -LiteralPath $sentinel -Value 'EXTERNAL-SAFE' -NoNewline
    $snapOutside = Get-TreeSnapshot $outside

    $manifest = [pscustomobject]@{
        profile = 'fixture'
        targets = [pscustomobject]@{ skills = @('.agents/skills') }
        skills  = @('skill-a', 'skill-b')
    }

    # 1. Legitimate multi-item sync & consistency between files and lock
    Reset-Dir $project; Reset-Dir $stateDir
    $unknownFile = Join-Path $project 'unknown.txt'
    Set-Content -LiteralPath $unknownFile -Value 'KEEP-ME' -NoNewline
    $sync1 = Invoke-DevKitSync -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit -NoGitExclude
    Assert-Safe ($sync1.Materialized -eq 2 -and $sync1.Blocked -eq 0) 'S1: legitimate sync should materialize 2 files'
    Assert-Safe (Test-Path -LiteralPath (Join-Path $project '.agents/skills/skill-a/SKILL.md')) 'S1: skill-a materialized'
    Assert-Safe (Test-Path -LiteralPath (Join-Path $project '.agents/skills/skill-b/SKILL.md')) 'S1: skill-b materialized'
    Assert-Safe ([IO.File]::ReadAllText($unknownFile) -ceq 'KEEP-ME') 'S1: unknown file preserved'
    $ver1 = Invoke-DevKitVerify -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit
    Assert-Safe ($ver1.Verified -eq $true) 'S1: verify passes after sync'

    # 2. First item missing, second item locally modified (late conflict) — MUST NOT materialize first item
    Reset-Dir $project; Reset-Dir $stateDir
    $dirB = Join-Path $project '.agents/skills/skill-b'
    $null = New-Item -ItemType Directory -Path $dirB -Force
    Set-Content -LiteralPath (Join-Path $dirB 'SKILL.md') -Value '# Local Mod B' -NoNewline
    $snapProj = Get-TreeSnapshot $project
    $snapState = Get-TreeSnapshot $stateDir
    $sync2 = Invoke-DevKitSync -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit -NoGitExclude -ErrorAction Continue
    Assert-Safe ($sync2.Blocked -ge 1 -and $sync2.Materialized -eq 0) "S2: missing+conflict must not materialize any file (materialized=$($sync2.Materialized))"
    Assert-Safe ((Get-TreeSnapshot $project) -ceq $snapProj) 'S2: consumer must remain completely unchanged on late conflict'
    Assert-Safe ((Get-TreeSnapshot $stateDir) -ceq $snapState) 'S2: state/lock must remain unchanged on late conflict'

    # 3. First item update_available, second item conflict — MUST NOT update first item
    Reset-Dir $project; Reset-Dir $stateDir
    $dirA = Join-Path $project '.agents/skills/skill-a'
    $dirB = Join-Path $project '.agents/skills/skill-b'
    $null = New-Item -ItemType Directory -Path $dirA, $dirB -Force
    Set-Content -LiteralPath (Join-Path $dirA 'SKILL.md') -Value '# Skill A v1' -NoNewline
    Set-Content -LiteralPath (Join-Path $dirB 'SKILL.md') -Value '# Skill B Local' -NoNewline
    $lockObj = @{
        lockfileVersion = '1.0.0'
        profile         = 'fixture@1.0.0'
        skills          = @{
            'skill-a' = @{ source = 'core'; version = '1.0.0'; files = @{ 'SKILL.md' = @{ sha256 = $hashA1 } } }
            'skill-b' = @{ source = 'core'; version = '1.0.0'; files = @{ 'SKILL.md' = @{ sha256 = $hashB1 } } }
        }
    }
    [IO.File]::WriteAllText((Join-Path $stateDir 'agent-devkit.lock'), ($lockObj | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
    Set-Content -LiteralPath $fileA -Value '# Skill A v2' -NoNewline
    Set-Content -LiteralPath $fileB -Value '# Skill B v2' -NoNewline
    $snapProj = Get-TreeSnapshot $project
    $snapState = Get-TreeSnapshot $stateDir
    $sync3 = Invoke-DevKitSync -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit -NoGitExclude -ErrorAction Continue
    Assert-Safe ($sync3.Blocked -ge 1 -and $sync3.Materialized -eq 0) "S3: update+conflict must not materialize any file (materialized=$($sync3.Materialized))"
    Assert-Safe ((Get-TreeSnapshot $project) -ceq $snapProj) 'S3: consumer must remain completely unchanged on update+conflict'
    Assert-Safe ((Get-TreeSnapshot $stateDir) -ceq $snapState) 'S3: state/lock must remain unchanged on update+conflict'

    # Restore v1 source
    Set-Content -LiteralPath $fileA -Value '# Skill A v1' -NoNewline
    Set-Content -LiteralPath $fileB -Value '# Skill B v1' -NoNewline

    # 4. Guard failure (legacy .agent-devkit-sync guard in checkout scope) — MUST NOT write any file
    $gitProj = Join-Path $root 'git-proj'
    $gitDk = Join-Path $root 'git-dk'
    $null = New-Item -ItemType Directory -Path (Join-Path $gitDk 'profiles/fixture'), (Join-Path $gitDk 'core/skills/skill-a'), $gitProj -Force
    Set-Content -LiteralPath (Join-Path $gitDk 'core/skills/skill-a/SKILL.md') -Value '# Skill A' -NoNewline
    $profileJson = @{
        name      = 'fixture'
        version   = '1.0.0'
        skills    = @('skill-a')
        targets   = @{ skills = @('.agents/skills') }
        discovery = @{ githubRepository = 'fixture/repo' }
    }
    [IO.File]::WriteAllText((Join-Path $gitDk 'profiles/fixture/profile.json'), ($profileJson | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    $gitExe = (Get-Command git -ErrorAction Stop).Source
    & $gitExe -C $gitProj init --quiet | Out-Null
    & $gitExe -C $gitProj remote add origin https://github.com/fixture/repo.git | Out-Null
    Set-Content -LiteralPath (Join-Path $gitProj '.agent-devkit-sync') -Value 'legacy-guard' -NoNewline
    $snapGitProj = Get-TreeSnapshot $gitProj
    $guardErr = ''
    try {
        $null = Invoke-DevKitSync -ProjectDir $gitProj -Profile 'fixture' -DevKitRoot $gitDk -StateScope checkout -NoGitExclude
    }
    catch { $guardErr = $_.Exception.Message }
    Assert-Safe ($guardErr -like '*Legacy sync guard*') "S4: guard failure must propagate, got '$guardErr'"
    Assert-Safe ((Get-TreeSnapshot $gitProj) -ceq $snapGitProj) 'S4: guard failure must not write any file before guard acquisition'

    # 5. Failure after partial materialization rolls back created files and created dirs
    Reset-Dir $project; Reset-Dir $stateDir
    $preExistingDir = Join-Path $project '.agents'
    $null = New-Item -ItemType Directory -Path $preExistingDir -Force
    $preFile = Join-Path $preExistingDir 'keep.txt'
    Set-Content -LiteralPath $preFile -Value 'KEEP' -NoNewline
    $snapProj = Get-TreeSnapshot $project
    $snapState = Get-TreeSnapshot $stateDir

    & $module {
        $script:copyCount = 0
        $script:realCopy = (Get-Command Microsoft.PowerShell.Management\Copy-Item).ScriptBlock
        function script:Copy-Item {
            param($Path, $LiteralPath, $Destination, [switch]$Force, $ErrorAction)
            $script:copyCount++
            if ($script:copyCount -eq 2) { throw 'INJECTED_COPY_FAILURE' }
            Microsoft.PowerShell.Management\Copy-Item @PSBoundParameters
        }
    }
    $copyErr = ''
    try {
        $null = Invoke-DevKitSync -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit -NoGitExclude
    }
    catch { $copyErr = $_.Exception.Message }
    & $module { Remove-Item Function:script:Copy-Item -ErrorAction SilentlyContinue }
    Assert-Safe ($copyErr -like '*INJECTED_COPY_FAILURE*') "S5: injected copy failure must propagate, got '$copyErr'"
    Assert-Safe ((Get-TreeSnapshot $project) -ceq $snapProj) 'S5: partial materialization must roll back new files and created subdirs while preserving pre-existing .agents/keep.txt'
    Assert-Safe ((Get-TreeSnapshot $stateDir) -ceq $snapState) 'S5: state/lock must remain unchanged after partial materialization failure'

    # 6. Failure to persist pre-existing lock restores replaced files and original lock bytes
    Reset-Dir $project; Reset-Dir $stateDir
    $dirA = Join-Path $project '.agents/skills/skill-a'
    $dirB = Join-Path $project '.agents/skills/skill-b'
    $null = New-Item -ItemType Directory -Path $dirA, $dirB -Force
    Set-Content -LiteralPath (Join-Path $dirA 'SKILL.md') -Value '# Skill A v1' -NoNewline
    Set-Content -LiteralPath (Join-Path $dirB 'SKILL.md') -Value '# Skill B v1' -NoNewline
    $lockObj = @{
        lockfileVersion = '1.0.0'
        profile         = 'fixture@1.0.0'
        skills          = @{
            'skill-a' = @{ source = 'core'; version = '1.0.0'; files = @{ 'SKILL.md' = @{ sha256 = $hashA1 } } }
            'skill-b' = @{ source = 'core'; version = '1.0.0'; files = @{ 'SKILL.md' = @{ sha256 = $hashB1 } } }
        }
    }
    [IO.File]::WriteAllText((Join-Path $stateDir 'agent-devkit.lock'), ($lockObj | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
    Set-Content -LiteralPath $fileA -Value '# Skill A v2' -NoNewline
    $snapProj = Get-TreeSnapshot $project
    $snapState = Get-TreeSnapshot $stateDir

    & $module {
        function script:Save-DevKitLock {
            throw 'INJECTED_LOCK_FAILURE'
        }
    }
    $lockErr = ''
    try {
        $null = Invoke-DevKitSync -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit -NoGitExclude
    }
    catch { $lockErr = $_.Exception.Message }
    Assert-Safe ($lockErr -like '*INJECTED_LOCK_FAILURE*') "S6: lock failure must propagate, got '$lockErr'"
    Assert-Safe ((Get-TreeSnapshot $project) -ceq $snapProj) 'S6: lock failure must restore replaced file to v1'
    Assert-Safe ((Get-TreeSnapshot $stateDir) -ceq $snapState) 'S6: lock failure must preserve pre-existing lock'

    # 7. Failure to create lock when lock was initially absent removes created files
    Reset-Dir $project; Reset-Dir $stateDir
    Set-Content -LiteralPath $fileA -Value '# Skill A v1' -NoNewline
    $snapProj = Get-TreeSnapshot $project
    $snapState = Get-TreeSnapshot $stateDir
    $newLockErr = ''
    try {
        $null = Invoke-DevKitSync -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit -NoGitExclude
    }
    catch { $newLockErr = $_.Exception.Message }
    Assert-Safe ($newLockErr -like '*INJECTED_LOCK_FAILURE*') "S7: new lock failure must propagate, got '$newLockErr'"
    Assert-Safe ((Get-TreeSnapshot $project) -ceq $snapProj) 'S7: new lock failure must remove newly created files and dirs'
    Assert-Safe ((Get-TreeSnapshot $stateDir) -ceq $snapState) 'S7: no lock file should remain'

    # Reload clean module to restore Save-DevKitLock
    $module = Import-Module (Join-Path $DevKitRoot 'src/DevKit.Engine.psm1') -Force -DisableNameChecking -PassThru

    # 8. DryRun & DryRun Offline write nothing
    Reset-Dir $project; Reset-Dir $stateDir
    $snapProj = Get-TreeSnapshot $project
    $snapState = Get-TreeSnapshot $stateDir
    $dry1 = Invoke-DevKitSync -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit -DryRun
    Assert-Safe ($dry1.Missing -eq 2 -and $dry1.Materialized -eq 0) 'S8: DryRun must not materialize'
    $dry2 = Invoke-DevKitSync -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit -DryRun -Offline
    Assert-Safe ($dry2.Missing -eq 2 -and $dry2.Materialized -eq 0 -and $dry2.RemoteVerification -eq 'not_executed') 'S8: DryRun Offline must not materialize'
    Assert-Safe ((Get-TreeSnapshot $project) -ceq $snapProj) 'S8: consumer unchanged after DryRun/Offline'
    Assert-Safe ((Get-TreeSnapshot $stateDir) -ceq $snapState) 'S8: state unchanged after DryRun/Offline'

    # 9. External sentinel intact
    Assert-Safe ((Get-TreeSnapshot $outside) -ceq $snapOutside) 'S9: external sentinel intact'
}
finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failures.Count) { throw ($failures -join [Environment]::NewLine) }
Write-Host 'PASS: sync transaction safety'
