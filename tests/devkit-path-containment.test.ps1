param([string]$DevKitRoot = (Split-Path -Parent $PSScriptRoot))
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $DevKitRoot 'src/DevKit.Engine.psm1') -Force -DisableNameChecking
$root = Join-Path ([IO.Path]::GetTempPath()) "devkit-contain-test-$([guid]::NewGuid().ToString('N'))"
$null = New-Item -ItemType Directory -Path $root
$failures = [Collections.Generic.List[string]]::new()

function Assert-Contain($Condition, [string]$Message) {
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

try {
    $devKit = Join-Path $root 'devkit'
    $project = Join-Path $root 'project'
    $sibling = Join-Path $root 'project-sibling'
    $outside = Join-Path $root 'outside'
    $stateDir = Join-Path $root 'state'

    $null = New-Item -ItemType Directory -Path (Join-Path $devKit 'core/skills/safe-skill') -Force
    $null = New-Item -ItemType Directory -Path (Join-Path $devKit 'registry') -Force
    $null = New-Item -ItemType Directory -Path $project, $sibling, $outside, $stateDir -Force

    $safeFile = Join-Path $devKit 'core/skills/safe-skill/SKILL.md'
    Set-Content -LiteralPath $safeFile -Value '# Safe Skill' -NoNewline
    $safeHash = Get-DevKitSha256 -Path $safeFile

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

    # Sentinel files outside consumer
    $sentinelOutside = Join-Path $outside 'sentinel.txt'
    $sentinelSibling = Join-Path $sibling 'sentinel.txt'
    Set-Content -LiteralPath $sentinelOutside -Value 'OUTSIDE-SAFE' -NoNewline
    Set-Content -LiteralPath $sentinelSibling -Value 'SIBLING-SAFE' -NoNewline
    $snapOutside = Get-TreeSnapshot $outside
    $snapSibling = Get-TreeSnapshot $sibling

    # 1. Legitimate target inside consumer succeeds (DryRun + real Sync + Verify)
    $manifestOk = [pscustomobject]@{ profile = 'fixture'; targets = [pscustomobject]@{ skills = @('.agents/skills') }; skills = @('safe-skill') }
    $dryOk = Invoke-DevKitSync -ProjectDir $project -Manifest $manifestOk -StateDir $stateDir -DevKitRoot $devKit -DryRun
    Assert-Contain ($dryOk.Missing -eq 1 -and $dryOk.Blocked -eq 0) 'Legitimate target DryRun must detect 1 missing file'
    $syncOk = Invoke-DevKitSync -ProjectDir $project -Manifest $manifestOk -StateDir $stateDir -DevKitRoot $devKit
    Assert-Contain ($syncOk.Materialized -eq 1 -and (Test-Path -LiteralPath (Join-Path $project '.agents/skills/safe-skill/SKILL.md'))) 'Legitimate target Sync must materialize file'
    $verOk = Invoke-DevKitVerify -ProjectDir $project -Manifest $manifestOk -StateDir $stateDir -DevKitRoot $devKit -Offline
    Assert-Contain ($verOk.Verified -eq $true) 'Legitimate target Offline Verify must pass'

    # 2. Invalid targets matrix
    $badTargets = @(
        @{ Label = 'dotdot-slash'; Value = '../outside' },
        @{ Label = 'dotdot-backslash'; Value = '..\outside' },
        @{ Label = 'nested-traversal'; Value = '.agents/skills/../../outside' },
        @{ Label = 'absolute-external'; Value = $outside },
        @{ Label = 'unc-path'; Value = '\\server\share\skills' },
        @{ Label = 'device-path'; Value = '\\?\C:\Windows\Temp\evil' },
        @{ Label = 'sibling-prefix'; Value = '../project-sibling' },
        @{ Label = 'leading-slash'; Value = '/etc/evil' },
        @{ Label = 'empty'; Value = '' }
    )

    $snapProj = Get-TreeSnapshot $project
    $snapState = Get-TreeSnapshot $stateDir

    foreach ($case in $badTargets) {
        $manifestBad = [pscustomobject]@{ profile = 'fixture'; targets = [pscustomobject]@{ skills = @($case.Value) }; skills = @('safe-skill') }

        foreach ($op in @(
            @{ Name = 'sync-dryrun'; Action = { Invoke-DevKitSync -ProjectDir $project -Manifest $manifestBad -StateDir $stateDir -DevKitRoot $devKit -DryRun } },
            @{ Name = 'sync-dryrun-offline'; Action = { Invoke-DevKitSync -ProjectDir $project -Manifest $manifestBad -StateDir $stateDir -DevKitRoot $devKit -DryRun -Offline } },
            @{ Name = 'verify'; Action = { Invoke-DevKitVerify -ProjectDir $project -Manifest $manifestBad -StateDir $stateDir -DevKitRoot $devKit } },
            @{ Name = 'verify-offline'; Action = { Invoke-DevKitVerify -ProjectDir $project -Manifest $manifestBad -StateDir $stateDir -DevKitRoot $devKit -Offline } },
            @{ Name = 'sync-real'; Action = { Invoke-DevKitSync -ProjectDir $project -Manifest $manifestBad -StateDir $stateDir -DevKitRoot $devKit } }
        )) {
            $err = ''
            try { $null = & $op.Action }
            catch { $err = $_.Exception.Message }
            Assert-Contain ($err -match 'Path traversal|invalid|escapes|empty|rooted') "$($op.Name) must reject '$($case.Label)' ('$($case.Value)'), got '$err'"
        }
    }

    # 3. Direct Test-DevKitSafeTargetPath checks for escaping relative file and skill identifier
    foreach ($badRel in @('.agents/skills/../escape-skill/SKILL.md', '.agents/skills/safe-skill/../../evil.md', '..\..\evil.md')) {
        $err = ''
        try { $null = Test-DevKitSafeTargetPath -ProjectDir $project -RelativeTarget $badRel }
        catch { $err = $_.Exception.Message }
        Assert-Contain ($err -match 'Path traversal') "Test-DevKitSafeTargetPath must reject '$badRel', got '$err'"
    }

    # 4. Escaping relFile inside lockfile for third-party skill (Offline verify)
    $tpLock = @{
        lockfileVersion = '1.0.0'
        profile         = 'fixture@1.0.0'
        skills          = @{
            'tp-skill' = @{
                source  = "third-party:github:fixture/repo@$tpRef"
                repo    = 'fixture/repo'
                ref     = $tpRef
                subpath = 'skills/tp-skill'
                policy  = 'data-only'
                files   = @{ '../../outside/evil.md' = @{ sha256 = $safeHash } }
            }
        }
    }
    $tpState = Join-Path $root 'tp-state'
    $null = New-Item -ItemType Directory -Path $tpState -Force
    [IO.File]::WriteAllText((Join-Path $tpState 'agent-devkit.lock'), ($tpLock | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
    $manifestTp = [pscustomobject]@{ profile = 'fixture'; targets = [pscustomobject]@{ skills = @('.agents/skills') }; thirdPartySkills = @('tp-skill') }
    $tpErr = ''
    try { $null = Invoke-DevKitVerify -ProjectDir $project -Manifest $manifestTp -StateDir $tpState -DevKitRoot $devKit -Offline }
    catch { $tpErr = $_.Exception.Message }
    Assert-Contain ($tpErr -match 'Path traversal') "Offline verify must reject escaping lockfile relFile, got '$tpErr'"

    # 5. Verify external sentinels, consumer, and lock state remained completely intact
    Assert-Contain ((Get-TreeSnapshot $outside) -ceq $snapOutside) 'External outside directory or sentinel was modified'
    Assert-Contain ((Get-TreeSnapshot $sibling) -ceq $snapSibling) 'Sibling directory or sentinel was modified'
    Assert-Contain ((Get-TreeSnapshot $project) -ceq $snapProj) 'Consumer project was modified by rejected operations'
    Assert-Contain ((Get-TreeSnapshot $stateDir) -ceq $snapState) 'State/lock directory was modified by rejected operations'
}
finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failures.Count) { throw ($failures -join [Environment]::NewLine) }
Write-Host 'PASS: skill destination path containment'
