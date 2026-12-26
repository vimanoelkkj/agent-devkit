param([string]$DevKitRoot = (Split-Path -Parent $PSScriptRoot))
$ErrorActionPreference = 'Stop'

$module = Import-Module (Join-Path $DevKitRoot 'src/DevKit.Engine.psm1') -Force -DisableNameChecking -PassThru
$root = Join-Path ([IO.Path]::GetTempPath()) "devkit-reciso-test-$([guid]::NewGuid().ToString('N'))"
$null = New-Item -ItemType Directory -Path $root
$failures = [Collections.Generic.List[string]]::new()
$createdBackups = [Collections.Generic.List[string]]::new()

function Assert-RI($Condition, [string]$Message) {
    if (-not $Condition) { $failures.Add($Message) }
}

function Reload-Module {
    return (Import-Module (Join-Path $DevKitRoot 'src/DevKit.Engine.psm1') -Force -DisableNameChecking -PassThru)
}

function Reset-Dir([string]$DirPath) {
    if (Test-Path -LiteralPath $DirPath) { Remove-Item -LiteralPath $DirPath -Recurse -Force }
    $null = New-Item -ItemType Directory -Path $DirPath -Force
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

    # --- P1a: Lock partially written & held open exclusively during rollback ---
    Reset-Dir $project; Reset-Dir $stateDir
    $dirA = Join-Path $project '.agents/skills/skill-a'
    $null = New-Item -ItemType Directory -Path $dirA -Force
    $tA = Join-Path $dirA 'SKILL.md'
    Set-Content -LiteralPath $tA -Value '# Skill A v1' -NoNewline
    $lockPath = Join-Path $stateDir 'agent-devkit.lock'
    $origLockJson = (@{
        lockfileVersion = '1.0.0'
        profile         = 'fixture@1.0.0'
        skills          = @{
            'skill-a' = @{ source = 'core'; version = '1.0.0'; files = @{ 'SKILL.md' = @{ sha256 = $hashA1 } } }
        }
    } | ConvertTo-Json -Depth 8)
    [IO.File]::WriteAllText($lockPath, $origLockJson, [Text.UTF8Encoding]::new($false))
    $origLockHash = Get-DevKitSha256 -Path $lockPath
    Set-Content -LiteralPath $fileA -Value '# Skill A v2' -NoNewline

    $module = Reload-Module
    & $module {
        $script:heldLockStream = $null
        function script:Save-DevKitLock {
            param($ProjectDir, $LockObject, $ProfileName, $StateDir, $DevKitRoot, $StateScope)
            $lp = Join-Path $StateDir 'agent-devkit.lock'
            $script:heldLockStream = [IO.File]::Open($lp, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::None)
            $bytes = [Text.Encoding]::UTF8.GetBytes('{partial')
            $script:heldLockStream.Write($bytes, 0, $bytes.Length)
            $script:heldLockStream.Flush()
            throw 'ORIGINAL_SAVE_FAILURE'
        }
    }
    $err1 = ''
    try {
        $null = Invoke-DevKitSync -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit -NoGitExclude
    }
    catch {
        $err1 = $_.Exception.Message
    }
    finally {
        & $module { if ($null -ne $script:heldLockStream) { $script:heldLockStream.Close(); $script:heldLockStream.Dispose(); $script:heldLockStream = $null } }
    }
    Assert-RI ($err1 -like '*ORIGINAL_SAVE_FAILURE*') "P1a: must preserve ORIGINAL_SAVE_FAILURE, got '$err1'"
    Assert-RI ($err1 -like '*agent-devkit.lock*') "P1a: must report affected lock path, got '$err1'"
    Assert-RI ([IO.File]::ReadAllText($tA) -ceq '# Skill A v1') 'P1a: managed file skill-a MUST still be rolled back to v1 despite lock read failure'
    Assert-RI (-not (Test-Path -LiteralPath (Join-Path $project '.agents/skills/skill-b/SKILL.md'))) 'P1a: newly created skill-b MUST still be rolled back despite lock read failure'
    if ($err1 -match '(C:\\[^\s;''"]*devkit-recovery-[a-f0-9]{32})') {
        $recDir = $Matches[1]
        $createdBackups.Add($recDir)
        Assert-RI (Test-Path -LiteralPath $recDir -PathType Container) "P1a: recovery dir must be retained on incomplete recovery: $recDir"
        $lockBak = @(Get-ChildItem -LiteralPath $recDir -Filter '*-lock.bak' -File)
        Assert-RI ($lockBak.Count -eq 1 -and (Get-DevKitSha256 -Path $lockBak[0].FullName) -ceq $origLockHash) 'P1a: lock backup must exist and match original lock SHA-256'
    }
    else {
        $failures.Add("P1a: recovery dir must be preserved and reported, got '$err1'")
    }
    Set-Content -LiteralPath $fileA -Value '# Skill A v1' -NoNewline

    # --- P1b: Git exclude held open exclusively during rollback ---
    Reset-Dir $project; Reset-Dir $stateDir
    $infoDir = Join-Path $project '.git/info'
    $null = New-Item -ItemType Directory -Path $infoDir -Force
    $exclPath = Join-Path $infoDir 'exclude'
    [IO.File]::WriteAllText($exclPath, "# original exclude`n", [Text.UTF8Encoding]::new($false))
    $origExclHash = Get-DevKitSha256 -Path $exclPath

    $module = Reload-Module
    & $module {
        $script:heldExclStream = $null
        function script:Set-DevKitGitExclude {
            param($ProjectDir, $ExcludePaths)
            $ep = Join-Path $ProjectDir '.git/info/exclude'
            $script:heldExclStream = [IO.File]::Open($ep, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::None)
            $bytes = [Text.Encoding]::UTF8.GetBytes('# partial')
            $script:heldExclStream.Write($bytes, 0, $bytes.Length)
            $script:heldExclStream.Flush()
            throw 'ORIGINAL_EXCLUDE_FAILURE'
        }
    }
    $err2 = ''
    try {
        $null = Invoke-DevKitSync -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit
    }
    catch {
        $err2 = $_.Exception.Message
    }
    finally {
        & $module { if ($null -ne $script:heldExclStream) { $script:heldExclStream.Close(); $script:heldExclStream.Dispose(); $script:heldExclStream = $null } }
    }
    Assert-RI ($err2 -like '*ORIGINAL_EXCLUDE_FAILURE*') "P1b: must preserve ORIGINAL_EXCLUDE_FAILURE, got '$err2'"
    Assert-RI ($err2 -like '*exclude*') "P1b: must report affected exclude path, got '$err2'"
    Assert-RI (-not (Test-Path -LiteralPath (Join-Path $project '.agents/skills/skill-a/SKILL.md'))) 'P1b: managed files MUST still be rolled back despite exclude read failure'
    Assert-RI (-not (Test-Path -LiteralPath (Join-Path $stateDir 'agent-devkit.lock'))) 'P1b: newly created lock MUST still be rolled back despite exclude read failure'
    if ($err2 -match '(C:\\[^\s;''"]*devkit-recovery-[a-f0-9]{32})') {
        $recDir2 = $Matches[1]
        $createdBackups.Add($recDir2)
        Assert-RI (Test-Path -LiteralPath $recDir2 -PathType Container) "P1b: recovery dir must be retained on incomplete recovery: $recDir2"
        $exclBak = @(Get-ChildItem -LiteralPath $recDir2 -Filter '*-exclude.bak' -File)
        Assert-RI ($exclBak.Count -eq 1 -and (Get-DevKitSha256 -Path $exclBak[0].FullName) -ceq $origExclHash) 'P1b: exclude backup must exist and match original exclude SHA-256'
    }
    else {
        $failures.Add("P1b: recovery dir must be preserved and reported, got '$err2'")
    }

    # --- P2: External edit right after publication + post-publish hash failure ---
    Reset-Dir $project; Reset-Dir $stateDir
    $tA2 = Join-Path $project '.agents/skills/skill-a/SKILL.md'
    $module = Reload-Module
    & $module {
        param($TargetFile)
        $script:p2Target = $TargetFile
        $script:p2RealHash = (Get-Item Function:Get-DevKitSha256).ScriptBlock
        function script:Get-DevKitSha256 {
            param([string]$Path)
            # Only intercept the post-publish hash call on the FINAL published target (not staging)
            if ($Path -ceq $script:p2Target) {
                [IO.File]::WriteAllText($script:p2Target, 'EXTERNAL_AFTER_PUBLISH', [Text.UTF8Encoding]::new($false))
                throw 'INJECTED_POST_PUBLISH_HASH_FAIL'
            }
            return (& $script:p2RealHash -Path $Path)
        }
    } $tA2
    $err3 = ''
    try {
        $null = Invoke-DevKitSync -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit -NoGitExclude
    }
    catch {
        $err3 = $_.Exception.Message
    }
    Assert-RI ($err3 -like '*INJECTED_POST_PUBLISH_HASH_FAIL*') "P2: must preserve original hash error, got '$err3'"
    Assert-RI ($err3 -like '*external*' -or $err3 -like '*Skipping rollback*') "P2: must diagnose skipped rollback due to external edit, got '$err3'"
    Assert-RI ((Test-Path -LiteralPath $tA2) -and ([IO.File]::ReadAllText($tA2) -ceq 'EXTERNAL_AFTER_PUBLISH')) 'P2: external content written after publish MUST remain intact'
}
finally {
    foreach ($b in $createdBackups) {
        if (Test-Path -LiteralPath $b) { Remove-Item -LiteralPath $b -Recurse -Force -ErrorAction SilentlyContinue }
    }
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failures.Count) { throw ($failures -join [Environment]::NewLine) }
Write-Host 'PASS: rollback isolation and pre-publish hash guard'
