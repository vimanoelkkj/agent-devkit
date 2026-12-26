param([string]$DevKitRoot = (Split-Path -Parent $PSScriptRoot))
$ErrorActionPreference = 'Stop'

$module = Import-Module (Join-Path $DevKitRoot 'src/DevKit.Engine.psm1') -Force -DisableNameChecking -PassThru
$root = Join-Path ([IO.Path]::GetTempPath()) "devkit-partial-test-$([guid]::NewGuid().ToString('N'))"
$null = New-Item -ItemType Directory -Path $root
$failures = [Collections.Generic.List[string]]::new()

function Assert-PW($Condition, [string]$Message) {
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

function Reload-Module {
    return (Import-Module (Join-Path $DevKitRoot 'src/DevKit.Engine.psm1') -Force -DisableNameChecking -PassThru)
}

try {
    $devKit = Join-Path $root 'devkit'
    $project = Join-Path $root 'project'
    $stateDir = Join-Path $root 'state'
    $null = New-Item -ItemType Directory -Path (Join-Path $devKit 'core/skills/skill-a'), (Join-Path $devKit 'core/skills/skill-b'), $project, $stateDir -Force

    $fileA = Join-Path $devKit 'core/skills/skill-a/SKILL.md'
    $fileB = Join-Path $devKit 'core/skills/skill-b/SKILL.md'
    Set-Content -LiteralPath $fileA -Value '# Skill A v1' -NoNewline
    Set-Content -LiteralPath $fileB -Value '# Skill B v1' -NoNewline
    $hashA1 = Get-DevKitSha256 -Path $fileA
    $hashB1 = Get-DevKitSha256 -Path $fileB

    $manifest = [pscustomobject]@{
        profile = 'fixture'
        targets = [pscustomobject]@{ skills = @('.agents/skills') }
        skills  = @('skill-a', 'skill-b')
    }

    function Setup-ExistingV1 {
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
    }

    function Setup-GitExclude {
        param([AllowNull()][string]$ExistingContent = $null)
        $infoDir = Join-Path $project '.git/info'
        $null = New-Item -ItemType Directory -Path $infoDir -Force
        if (-not [string]::IsNullOrEmpty($ExistingContent)) {
            [IO.File]::WriteAllText((Join-Path $infoDir 'exclude'), $ExistingContent, [Text.UTF8Encoding]::new($false))
        }
    }

    # 1. Partial write on initially ABSENT file during Copy-Item
    Reset-Dir $project; Reset-Dir $stateDir
    $snapProj = Get-TreeSnapshot $project; $snapState = Get-TreeSnapshot $stateDir
    $module = Reload-Module
    & $module {
        function script:Copy-Item {
            param($Path, $LiteralPath, $Destination, [switch]$Force, $ErrorAction)
            [IO.File]::WriteAllText($Destination, 'PARTIAL_COPY_BYTES', [Text.UTF8Encoding]::new($false))
            throw 'INJECTED_PARTIAL_COPY_ABSENT'
        }
    }
    $err = ''
    try { $null = Invoke-DevKitSync -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit -NoGitExclude } catch { $err = $_.Exception.Message }
    Assert-PW ($err -like '*INJECTED_PARTIAL_COPY_ABSENT*') "PW1: original exception must propagate, got '$err'"
    Assert-PW ((Get-TreeSnapshot $project) -ceq $snapProj) 'PW1: partial write to absent file must be rolled back completely'
    Assert-PW ((Get-TreeSnapshot $stateDir) -ceq $snapState) 'PW1: state must remain clean'

    # 2. Partial write on PRE-EXISTING file during Copy-Item (update_available)
    Setup-ExistingV1
    Set-Content -LiteralPath $fileA -Value '# Skill A v2' -NoNewline
    $snapProj = Get-TreeSnapshot $project; $snapState = Get-TreeSnapshot $stateDir
    $module = Reload-Module
    & $module {
        function script:Copy-Item {
            param($Path, $LiteralPath, $Destination, [switch]$Force, $ErrorAction)
            [IO.File]::WriteAllText($Destination, 'PARTIAL_UPDATE_BYTES', [Text.UTF8Encoding]::new($false))
            throw 'INJECTED_PARTIAL_COPY_EXISTING'
        }
    }
    $err = ''
    try { $null = Invoke-DevKitSync -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit -NoGitExclude } catch { $err = $_.Exception.Message }
    Assert-PW ($err -like '*INJECTED_PARTIAL_COPY_EXISTING*') "PW2: original exception must propagate, got '$err'"
    Assert-PW ((Get-TreeSnapshot $project) -ceq $snapProj) 'PW2: partial write to pre-existing file must restore original v1 bytes'
    Assert-PW ((Get-TreeSnapshot $stateDir) -ceq $snapState) 'PW2: lock must remain unchanged'
    Set-Content -LiteralPath $fileA -Value '# Skill A v1' -NoNewline

    # 3. Copy succeeded, then post-write Get-DevKitSha256 throws
    Reset-Dir $project; Reset-Dir $stateDir
    $snapProj = Get-TreeSnapshot $project; $snapState = Get-TreeSnapshot $stateDir
    $module = Reload-Module
    & $module {
        $script:hashCalls = 0
        $script:realHash = (Get-Item Function:Get-DevKitSha256).ScriptBlock
        function script:Get-DevKitSha256 {
            param([string]$Path)
            $script:hashCalls++
            if ($Path -like '*\project\*') { throw 'INJECTED_POST_WRITE_HASH_FAILURE' }
            return (& $script:realHash -Path $Path)
        }
    }
    $err = ''
    try { $null = Invoke-DevKitSync -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit -NoGitExclude } catch { $err = $_.Exception.Message }
    Assert-PW ($err -like '*INJECTED_POST_WRITE_HASH_FAILURE*') "PW3: original hash error must propagate, got '$err'"
    Assert-PW ((Get-TreeSnapshot $project) -ceq $snapProj) 'PW3: written file must be rolled back when post-write hash fails'

    # 4. Partial write to initially ABSENT lockfile — unowned content preserved with explicit incomplete recovery diagnostic
    Reset-Dir $project; Reset-Dir $stateDir
    $snapProj = Get-TreeSnapshot $project; $snapState = Get-TreeSnapshot $stateDir
    $module = Reload-Module
    & $module {
        function script:Save-DevKitLock {
            param($ProjectDir, $LockObject, $ProfileName, $StateDir, $DevKitRoot, $StateScope)
            $lp = Join-Path $StateDir 'agent-devkit.lock'
            [IO.File]::WriteAllText($lp, '{partial-lock', [Text.UTF8Encoding]::new($false))
            throw 'INJECTED_PARTIAL_LOCK_ABSENT'
        }
    }
    $err = ''
    try { $null = Invoke-DevKitSync -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit -NoGitExclude } catch { $err = $_.Exception.Message }
    Assert-PW ($err -like '*INJECTED_PARTIAL_LOCK_ABSENT*' -and $err -like '*Incomplete recovery*') "PW4: must preserve original error and report incomplete recovery, got '$err'"
    Assert-PW ((Get-TreeSnapshot $project) -ceq $snapProj) 'PW4: materialized files must be rolled back'
    Assert-PW ((Test-Path -LiteralPath (Join-Path $stateDir 'agent-devkit.lock')) -and [IO.File]::ReadAllText((Join-Path $stateDir 'agent-devkit.lock')) -ceq '{partial-lock') 'PW4: unowned lock content must be preserved safely'

    # 5. Partial write to PRE-EXISTING lockfile — unowned content preserved with recoverable backup reported
    Setup-ExistingV1
    Set-Content -LiteralPath $fileA -Value '# Skill A v2' -NoNewline
    $snapProj = Get-TreeSnapshot $project; $snapState = Get-TreeSnapshot $stateDir
    $module = Reload-Module
    & $module {
        function script:Save-DevKitLock {
            param($ProjectDir, $LockObject, $ProfileName, $StateDir, $DevKitRoot, $StateScope)
            $lp = Join-Path $StateDir 'agent-devkit.lock'
            [IO.File]::WriteAllText($lp, '{corrupted-partial-lock', [Text.UTF8Encoding]::new($false))
            throw 'INJECTED_PARTIAL_LOCK_EXISTING'
        }
    }
    $err = ''
    try { $null = Invoke-DevKitSync -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit -NoGitExclude } catch { $err = $_.Exception.Message }
    Assert-PW ($err -like '*INJECTED_PARTIAL_LOCK_EXISTING*' -and $err -like '*Incomplete recovery*' -and $err -like '*devkit-recovery-*') "PW5: must preserve original error, report incomplete recovery, and preserve backup, got '$err'"
    Assert-PW ((Get-TreeSnapshot $project) -ceq $snapProj) 'PW5: replaced file must be restored to v1'
    Assert-PW ([IO.File]::ReadAllText((Join-Path $stateDir 'agent-devkit.lock')) -ceq '{corrupted-partial-lock') 'PW5: unowned lock content must not be silently overwritten'
    if ($err -match '(C:\\[^\s;''"]*devkit-recovery-[a-f0-9]{32})') { Remove-Item -LiteralPath $Matches[1] -Recurse -Force -ErrorAction SilentlyContinue }
    Set-Content -LiteralPath $fileA -Value '# Skill A v1' -NoNewline

    # 6. Partial write to initially ABSENT .git/info/exclude — unowned content preserved with explicit incomplete recovery diagnostic
    Reset-Dir $project; Reset-Dir $stateDir
    Setup-GitExclude $null
    $snapProj = Get-TreeSnapshot $project; $snapState = Get-TreeSnapshot $stateDir
    $module = Reload-Module
    & $module {
        function script:Set-DevKitGitExclude {
            param($ProjectDir, $ExcludePaths)
            $ep = Join-Path $ProjectDir '.git/info/exclude'
            [IO.File]::WriteAllText($ep, '# partial exclude', [Text.UTF8Encoding]::new($false))
            throw 'INJECTED_PARTIAL_EXCLUDE_ABSENT'
        }
    }
    $err = ''
    try { $null = Invoke-DevKitSync -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit } catch { $err = $_.Exception.Message }
    Assert-PW ($err -like '*INJECTED_PARTIAL_EXCLUDE_ABSENT*' -and $err -like '*Incomplete recovery*') "PW6: must preserve original error and report incomplete recovery, got '$err'"
    Assert-PW ([IO.File]::ReadAllText((Join-Path $project '.git/info/exclude')) -ceq '# partial exclude') 'PW6: unowned exclude content must be preserved safely'
    Assert-PW ((Get-TreeSnapshot $stateDir) -ceq $snapState) 'PW6: lock must be removed'

    # 7. Partial write to PRE-EXISTING .git/info/exclude — unowned content preserved with recoverable backup reported
    Setup-ExistingV1
    Setup-GitExclude "# original exclude`nnode_modules/`n"
    Set-Content -LiteralPath $fileA -Value '# Skill A v2' -NoNewline
    $snapProj = Get-TreeSnapshot $project; $snapState = Get-TreeSnapshot $stateDir
    $module = Reload-Module
    & $module {
        function script:Set-DevKitGitExclude {
            param($ProjectDir, $ExcludePaths)
            $ep = Join-Path $ProjectDir '.git/info/exclude'
            [IO.File]::WriteAllText($ep, '# corrupted exclude', [Text.UTF8Encoding]::new($false))
            throw 'INJECTED_PARTIAL_EXCLUDE_EXISTING'
        }
    }
    $err = ''
    try { $null = Invoke-DevKitSync -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit } catch { $err = $_.Exception.Message }
    Assert-PW ($err -like '*INJECTED_PARTIAL_EXCLUDE_EXISTING*' -and $err -like '*Incomplete recovery*' -and $err -like '*devkit-recovery-*') "PW7: must preserve original error, report incomplete recovery, and preserve backup, got '$err'"
    Assert-PW ([IO.File]::ReadAllText((Join-Path $project '.git/info/exclude')) -ceq '# corrupted exclude') 'PW7: unowned exclude content must not be silently overwritten'
    Assert-PW ((Get-TreeSnapshot $stateDir) -ceq $snapState) 'PW7: pre-existing lock must be restored byte-for-byte'
    if ($err -match '(C:\\[^\s;''"]*devkit-recovery-[a-f0-9]{32})') { Remove-Item -LiteralPath $Matches[1] -Recurse -Force -ErrorAction SilentlyContinue }
    Set-Content -LiteralPath $fileA -Value '# Skill A v1' -NoNewline

    # 8. Concurrent external modification during completed write rollback — must NOT clobber external edit and must diagnose incomplete recovery
    Reset-Dir $project; Reset-Dir $stateDir
    $module = Reload-Module
    $realSkillA = Join-Path $project '.agents/skills/skill-a/SKILL.md'
    & $module {
        param($TargetSkillA)
        $script:extCount = 0
        $script:realSkillA = $TargetSkillA
        function script:Copy-Item {
            param($Path, $LiteralPath, $Destination, [switch]$Force, $ErrorAction)
            $script:extCount++
            if ($script:extCount -eq 1) {
                Microsoft.PowerShell.Management\Copy-Item @PSBoundParameters
            }
            else {
                # Simulate external edit to already-published file 1 right before file 2 fails
                [IO.File]::WriteAllText($script:realSkillA, 'EXTERNAL_CONCURRENT_EDIT', [Text.UTF8Encoding]::new($false))
                throw 'INJECTED_SECOND_FAILURE'
            }
        }
    } $realSkillA
    $err = ''
    try { $null = Invoke-DevKitSync -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit -NoGitExclude } catch { $err = $_.Exception.Message }
    Assert-PW ($err -like '*INJECTED_SECOND_FAILURE*' -and $err -like '*rollback*') "PW8: must preserve original error and report incomplete rollback, got '$err'"
    Assert-PW ([IO.File]::ReadAllText($realSkillA) -ceq 'EXTERNAL_CONCURRENT_EDIT') 'PW8: concurrent external modification must be preserved'

    # 9. Legitimate sync still works cleanly after reloading module
    Reset-Dir $project; Reset-Dir $stateDir
    $module = Reload-Module
    $okSync = Invoke-DevKitSync -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit -NoGitExclude
    Assert-PW ($okSync.Materialized -eq 2 -and $okSync.Blocked -eq 0) 'PW9: legitimate sync must succeed'
}
finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failures.Count) { throw ($failures -join [Environment]::NewLine) }
Write-Host 'PASS: partial write recovery'
