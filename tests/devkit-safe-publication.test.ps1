param([string]$DevKitRoot = (Split-Path -Parent $PSScriptRoot))
$ErrorActionPreference = 'Stop'

$module = Import-Module (Join-Path $DevKitRoot 'src/DevKit.Engine.psm1') -Force -DisableNameChecking -PassThru
$root = Join-Path ([IO.Path]::GetTempPath()) "devkit-safepub-test-$([guid]::NewGuid().ToString('N'))"
$null = New-Item -ItemType Directory -Path $root
$failures = [Collections.Generic.List[string]]::new()

function Assert-SP($Condition, [string]$Message) {
    if (-not $Condition) { $failures.Add($Message) }
}

function Reload-Module {
    return (Import-Module (Join-Path $DevKitRoot 'src/DevKit.Engine.psm1') -Force -DisableNameChecking -PassThru)
}

function Reset-Dir([string]$DirPath) {
    if (Test-Path -LiteralPath $DirPath) { Remove-Item -LiteralPath $DirPath -Recurse -Force }
    $null = New-Item -ItemType Directory -Path $DirPath -Force
}

$createdBackups = [Collections.Generic.List[string]]::new()

try {
    $devKit = Join-Path $root 'devkit'
    $project = Join-Path $root 'project'
    $stateDir = Join-Path $root 'state'
    $null = New-Item -ItemType Directory -Path (Join-Path $devKit 'core/skills/skill-a'), (Join-Path $devKit 'core/skills/skill-b'), (Join-Path $devKit 'registry'), $project, $stateDir -Force

    $fileA = Join-Path $devKit 'core/skills/skill-a/SKILL.md'
    $fileB = Join-Path $devKit 'core/skills/skill-b/SKILL.md'
    Set-Content -LiteralPath $fileA -Value '# Skill A v1' -NoNewline
    Set-Content -LiteralPath $fileB -Value '# Skill B v1' -NoNewline
    $hashA1 = Get-DevKitSha256 -Path $fileA
    $hashB1 = Get-DevKitSha256 -Path $fileB

    $tpRef = 'a' * 40
    [IO.File]::WriteAllText((Join-Path $devKit 'registry/third-party.json'), (@{
        version  = '1.0.0'
        registry = @{
            'tp-skill' = @{
                type    = 'github'
                repo    = 'fixture/repo'
                ref     = $tpRef
                subpath = 'skills/tp-skill'
                policy  = 'data-only'
            }
        }
    } | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))

    $manifest = [pscustomobject]@{
        profile = 'fixture'
        targets = [pscustomobject]@{ skills = @('.agents/skills') }
        skills  = @('skill-a', 'skill-b')
    }

    # --- P2-A1: External file created at target during writing must NOT be deleted by rollback ---
    Reset-Dir $project; Reset-Dir $stateDir
    $module = Reload-Module
    $targetA = Join-Path $project '.agents/skills/skill-a/SKILL.md'
    & $module {
        param($RealTarget)
        $script:extTargetA = $RealTarget
        function script:Copy-Item {
            param($Path, $LiteralPath, $Destination, [switch]$Force, $ErrorAction)
            # Simulate an external process creating the FINAL target file while sync is staging
            [IO.File]::WriteAllText($script:extTargetA, 'EXTERNAL_OWNER_FILE', [Text.UTF8Encoding]::new($false))
            throw 'INJECTED_WRITE_FAILURE_WITH_EXTERNAL_FILE'
        }
    } $targetA
    $err = ''
    try { $null = Invoke-DevKitSync -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit -NoGitExclude } catch { $err = $_.Exception.Message }
    Assert-SP ((Test-Path -LiteralPath $targetA) -and ([IO.File]::ReadAllText($targetA) -ceq 'EXTERNAL_OWNER_FILE')) 'P2-A1: rollback must NOT delete external content created during failed write'

    # --- P2-A2: External modification to pre-existing lock during Save-DevKitLock failure must NOT be overwritten ---
    Reset-Dir $project; Reset-Dir $stateDir
    $lockPath = Join-Path $stateDir 'agent-devkit.lock'
    [IO.File]::WriteAllText($lockPath, '{"original":true}', [Text.UTF8Encoding]::new($false))
    $module = Reload-Module
    & $module {
        function script:Save-DevKitLock {
            param($ProjectDir, $LockObject, $ProfileName, $StateDir, $DevKitRoot, $StateScope)
            $lp = Join-Path $StateDir 'agent-devkit.lock'
            [IO.File]::WriteAllText($lp, '{"external_edit":true}', [Text.UTF8Encoding]::new($false))
            throw 'INJECTED_LOCK_EXTERNAL_EDIT'
        }
    }
    $err = ''
    try { $null = Invoke-DevKitSync -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit -NoGitExclude } catch { $err = $_.Exception.Message }
    Assert-SP ([IO.File]::ReadAllText($lockPath) -ceq '{"external_edit":true}') 'P2-A2: rollback must NOT overwrite external lock content during failed Save-DevKitLock'

    # --- P2-A3: External modification to pre-existing .git/info/exclude during Set-DevKitGitExclude failure must NOT be overwritten ---
    Reset-Dir $project; Reset-Dir $stateDir
    $infoDir = Join-Path $project '.git/info'
    $null = New-Item -ItemType Directory -Path $infoDir -Force
    $excludePath = Join-Path $infoDir 'exclude'
    [IO.File]::WriteAllText($excludePath, "# original`n", [Text.UTF8Encoding]::new($false))
    $module = Reload-Module
    & $module {
        function script:Set-DevKitGitExclude {
            param($ProjectDir, $ExcludePaths)
            $ep = Join-Path $ProjectDir '.git/info/exclude'
            [IO.File]::WriteAllText($ep, "# external edit`n", [Text.UTF8Encoding]::new($false))
            throw 'INJECTED_EXCLUDE_EXTERNAL_EDIT'
        }
    }
    $err = ''
    try { $null = Invoke-DevKitSync -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit } catch { $err = $_.Exception.Message }
    Assert-SP ([IO.File]::ReadAllText($excludePath) -ceq "# external edit`n") 'P2-A3: rollback must NOT overwrite external exclude content during failed Set-DevKitGitExclude'

    # --- P2-B: Restore failure must preserve recoverable backup on disk and report its path ---
    Reset-Dir $project; Reset-Dir $stateDir
    $dirA = Join-Path $project '.agents/skills/skill-a'
    $dirB = Join-Path $project '.agents/skills/skill-b'
    $null = New-Item -ItemType Directory -Path $dirA, $dirB -Force
    $tA = Join-Path $dirA 'SKILL.md'
    $tB = Join-Path $dirB 'SKILL.md'
    Set-Content -LiteralPath $tA -Value '# Skill A v1' -NoNewline
    Set-Content -LiteralPath $tB -Value '# Skill B v1' -NoNewline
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

    $module = Reload-Module
    # Hold a read-only lock or inject failure on WriteAllBytes during lock failure rollback?
    # Simpler deterministic way: make Save-DevKitLock throw AND delete parent? No: hold FileShare::Read stream on $tA inside Save-DevKitLock so rollback WriteAllBytes fails!
    $script:heldStream = $null
    $module = Reload-Module
    & $module {
        param($TargetToLock)
        $script:holdTarget = $TargetToLock
        $script:heldHandle = $null
        function script:Save-DevKitLock {
            # Lock the replaced file with FileShare::Read so rollback WriteAllBytes fails with IOException
            $script:heldHandle = [IO.File]::Open($script:holdTarget, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
            throw 'INJECTED_LOCK_FAIL_FOR_BACKUP'
        }
    } $tA
    $errBackup = ''
    try {
        $null = Invoke-DevKitSync -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit -NoGitExclude
    }
    catch {
        $errBackup = $_.Exception.Message
    }
    finally {
        & $module { if ($null -ne $script:heldHandle) { $script:heldHandle.Close(); $script:heldHandle.Dispose(); $script:heldHandle = $null } }
    }
    Assert-SP ($errBackup -match 'INJECTED_LOCK_FAIL_FOR_BACKUP') "P2-B: must preserve original exception, got '$errBackup'"
    Assert-SP ($errBackup -match 'backup|devkit-recovery-') "P2-B: must report recoverable backup path on restore failure, got '$errBackup'"
    if ($errBackup -match '(C:\\[^\s;''"]*devkit-recovery-[a-f0-9]{32}[^\s;''"]*)') {
        $foundBackup = $Matches[1]
        $createdBackups.Add($foundBackup)
        Assert-SP (Test-Path -LiteralPath $foundBackup) "P2-B: reported backup path must exist on disk: $foundBackup"
        if (Test-Path -LiteralPath $foundBackup -PathType Leaf) {
            Assert-SP ((Get-DevKitSha256 -Path $foundBackup) -ceq $hashA1) 'P2-B: backup SHA-256 must match original v1 bytes'
        }
        elseif (Test-Path -LiteralPath $foundBackup -PathType Container) {
            $bFiles = @(Get-ChildItem -LiteralPath $foundBackup -File)
            $matching = @($bFiles | Where-Object { (Get-DevKitSha256 -Path $_.FullName) -ceq $hashA1 })
            Assert-SP ($matching.Count -ge 1) 'P2-B: backup directory must contain file matching original v1 SHA-256'
        }
    }
    else {
        $failures.Add("P2-B: no recoverable backup path found in error message: '$errBackup'")
    }

    # --- P2-B cleanup: successful sync leaves zero devkit-recovery-* directories ---
    Set-Content -LiteralPath $fileA -Value '# Skill A v1' -NoNewline
    Set-Content -LiteralPath $fileB -Value '# Skill B v1' -NoNewline
    Reset-Dir $project; Reset-Dir $stateDir
    $recBefore = @(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Filter 'devkit-recovery-*' -Directory -ErrorAction SilentlyContinue).FullName
    $module = Reload-Module
    $okSync = Invoke-DevKitSync -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit -NoGitExclude
    $recAfter = @(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Filter 'devkit-recovery-*' -Directory -ErrorAction SilentlyContinue).FullName
    Assert-SP ($okSync.Materialized -eq 2) 'P2-B cleanup: legitimate sync succeeded'
    Assert-SP (@($recAfter | Where-Object { $_ -notin $recBefore }).Count -eq 0) 'P2-B cleanup: recovery dir must be removed after successful sync'

    # --- P3: SHA-256 format validation in provenance helper ---
    $manifestTp = [pscustomobject]@{ profile = 'fixture'; targets = [pscustomobject]@{ skills = @('.agents/skills') }; thirdPartySkills = @('tp-skill') }
    $validLower = 'b' * 64
    $validUpper = 'B' * 64
    foreach ($t in @('.agents/skills/tp-skill')) {
        $d = Join-Path $project $t
        $null = New-Item -ItemType Directory -Path $d -Force
        Set-Content -LiteralPath (Join-Path $d 'SKILL.md') -Value '# TP' -NoNewline
    }

    foreach ($badHash in @('not-a-hash', ('a' * 63), ('a' * 65), ('g' + ('a' * 63)), ($validLower + "`n"), '   ', '')) {
        $lk = @{
            lockfileVersion = '1.0.0'
            profile         = 'fixture@1.0.0'
            skills          = @{
                'tp-skill' = @{
                    source  = "third-party:github:fixture/repo@$tpRef"
                    repo    = 'fixture/repo'
                    ref     = $tpRef
                    subpath = 'skills/tp-skill'
                    policy  = 'data-only'
                    files   = @{ 'SKILL.md' = @{ sha256 = $badHash } }
                }
            }
        }
        [IO.File]::WriteAllText((Join-Path $stateDir 'agent-devkit.lock'), ($lk | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
        $vBad = Invoke-DevKitVerify -ProjectDir $project -Manifest $manifestTp -StateDir $stateDir -DevKitRoot $devKit -Offline
        Assert-SP ($vBad.Verified -eq $false -and @($vBad.Discrepancies | Where-Object { $_.Status -eq 'insufficient_evidence' }).Count -ge 1) "P3: invalid SHA-256 '$($badHash.Trim())' (len=$($badHash.Length)) must return insufficient_evidence"
    }

    # Valid lowercase and uppercase 64-hex hashes must be accepted by provenance helper
    foreach ($goodHash in @($validLower, $validUpper)) {
        $lkOk = [pscustomobject]@{
            repo    = 'fixture/repo'
            ref     = $tpRef
            subpath = 'skills/tp-skill'
            policy  = 'data-only'
            files   = [pscustomobject]@{ 'SKILL.md' = [pscustomobject]@{ sha256 = $goodHash } }
        }
        $regOk = [pscustomobject]@{
            repo    = 'fixture/repo'
            ref     = $tpRef
            subpath = 'skills/tp-skill'
            policy  = 'data-only'
        }
        $check = & $module { param($lk, $rg) Test-DevKitThirdPartyLockProvenance -SkillName 'tp-skill' -LockSkill $lk -RegistryEntry $rg } $lkOk $regOk
        Assert-SP ($check.Status -eq 'ok') "P3: valid SHA-256 (len=64) must be accepted, got '$($check.Status)' ($($check.Description))"
    }
}
finally {
    foreach ($b in $createdBackups) {
        if (Test-Path -LiteralPath $b) { Remove-Item -LiteralPath $b -Recurse -Force -ErrorAction SilentlyContinue }
    }
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failures.Count) { throw ($failures -join [Environment]::NewLine) }
Write-Host 'PASS: safe publication and recovery'
