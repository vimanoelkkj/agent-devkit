param([string]$DevKitRoot = (Split-Path -Parent $PSScriptRoot))
$ErrorActionPreference = 'Stop'

$module = Import-Module (Join-Path $DevKitRoot 'src/DevKit.Engine.psm1') -Force -DisableNameChecking -PassThru
$root = Join-Path ([IO.Path]::GetTempPath()) "devkit-prov-test-$([guid]::NewGuid().ToString('N'))"
$null = New-Item -ItemType Directory -Path $root
$failures = [Collections.Generic.List[string]]::new()

function Assert-Prov($Condition, [string]$Message) {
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
    $stateDir = Join-Path $root 'state'
    $mockDir = Join-Path $root 'mock'
    $null = New-Item -ItemType Directory -Path (Join-Path $devKit 'registry'), $project, $stateDir, (Join-Path $mockDir 'skills/tp-skill') -Force

    $sha1 = '1' * 40
    $sha2 = '2' * 40
    $tpContent = '# TP Skill v1'
    $tpUpdated = '# TP Skill v2'
    $mockFile = Join-Path $mockDir 'skills/tp-skill/SKILL.md'
    Set-Content -LiteralPath $mockFile -Value $tpContent -NoNewline
    $hash1 = Get-DevKitSha256 -Path $mockFile

    foreach ($t in @('.agents/skills/tp-skill', '.claude/skills/tp-skill')) {
        $d = Join-Path $project $t
        $null = New-Item -ItemType Directory -Path $d -Force
        Set-Content -LiteralPath (Join-Path $d 'SKILL.md') -Value $tpContent -NoNewline
    }

    function Write-Reg([hashtable]$Entry) {
        $obj = @{ version = '1.0.0'; registry = @{ 'tp-skill' = $Entry } }
        [IO.File]::WriteAllText((Join-Path $devKit 'registry/third-party.json'), ($obj | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
    }

    function Write-Lock([object]$LockObj) {
        [IO.File]::WriteAllText((Join-Path $stateDir 'agent-devkit.lock'), ($LockObj | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
    }

    function Base-RegEntry {
        return @{
            type    = 'github'
            repo    = 'fixture/repo'
            ref     = $sha1
            subpath = 'skills/tp-skill'
            policy  = 'data-only'
            license = 'MIT'
        }
    }

    function Base-Lock([string]$KeyName = 'tp-skill') {
        $skills = @{}
        $skills[$KeyName] = @{
            source  = "third-party:github:fixture/repo@$sha1"
            version = '1.0.0'
            repo    = 'fixture/repo'
            ref     = $sha1
            subpath = 'skills/tp-skill'
            policy  = 'data-only'
            license = 'MIT'
            files   = @{ 'SKILL.md' = @{ sha256 = $hash1 } }
        }
        return @{
            lockfileVersion = '1.0.0'
            profile         = 'fixture@1.0.0'
            skills          = $skills
        }
    }

    # Instrument Fetch-DevKitThirdParty
    & $module {
        $script:provFetchCalls = 0
        $script:provLastEntry = $null
        $script:provFetchMode = 'throw'
        $script:provMockDir = $null
        $script:provRealFetch = (Get-Item Function:Fetch-DevKitThirdParty).ScriptBlock
        function script:Fetch-DevKitThirdParty {
            param($ComponentName, $RegistryEntry, $MockDir)
            $script:provFetchCalls++
            $script:provLastEntry = $RegistryEntry
            if ($script:provFetchMode -eq 'mock') {
                return (& $script:provRealFetch -ComponentName $ComponentName -RegistryEntry $RegistryEntry -MockDir $script:provMockDir)
            }
            throw "FETCH_TRIGGERED:$($RegistryEntry.repo)|$($RegistryEntry.ref)|$($RegistryEntry.subpath)|$($RegistryEntry.policy)"
        }
    }
    & $module { param($d) $script:provMockDir = $d } $mockDir

    function Reset-Fetch([string]$Mode = 'throw') {
        & $module { param($m) $script:provFetchCalls = 0; $script:provLastEntry = $null; $script:provFetchMode = $m } $Mode
    }
    function Get-FetchCalls { return (& $module { $script:provFetchCalls }) }
    function Get-LastEntry { return (& $module { $script:provLastEntry }) }

    $manifest = [pscustomobject]@{ profile = 'fixture'; thirdPartySkills = @('tp-skill') }

    # 1. Fully matching provenance reuses lock cleanly (conventional & offline)
    Write-Reg (Base-RegEntry)
    Write-Lock (Base-Lock)
    $snapLock = Get-TreeSnapshot $stateDir
    Reset-Fetch 'throw'
    $vConvOk = Invoke-DevKitVerify -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit
    Assert-Prov ($vConvOk.Verified -eq $true -and (Get-FetchCalls) -eq 0) 'S1: matching provenance must verify conventionally without fetch'
    $vOffOk = Invoke-DevKitVerify -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit -Offline
    Assert-Prov ($vOffOk.Verified -eq $true -and $vOffOk.RemoteVerified -eq $false -and (Get-FetchCalls) -eq 0) 'S1: matching provenance must verify offline without fetch'
    Assert-Prov ((Get-TreeSnapshot $stateDir) -ceq $snapLock) 'S1: lock must remain unchanged'

    # 2. Skill identity casing mismatch in lock key
    Write-Reg (Base-RegEntry)
    Write-Lock (Base-Lock -KeyName 'TP-Skill')
    Reset-Fetch 'throw'
    $errId = ''
    try { $null = Invoke-DevKitVerify -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit } catch { $errId = $_.Exception.Message }
    Assert-Prov ((Get-FetchCalls) -eq 1 -and $errId -like '*FETCH_TRIGGERED*') "S2: conventional verify must not reuse mismatched-case skill lock key (calls=$(Get-FetchCalls), err=$errId)"
    Reset-Fetch 'throw'
    $vIdOff = Invoke-DevKitVerify -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit -Offline
    Assert-Prov ($vIdOff.Verified -eq $false -and (Get-FetchCalls) -eq 0) 'S2: offline verify must reject mismatched-case skill lock key without fetch'

    # 3-7. Individual and combined provenance mismatches (repo, ref, subpath, policy, multiple)
    $mismatchCases = @(
        @{ Label = 'repo'; Patch = { param($e) $e.repo = 'other/repo' } },
        @{ Label = 'repo-case'; Patch = { param($e) $e.repo = 'Fixture/Repo' } },
        @{ Label = 'ref'; Patch = { param($e) $e.ref = $sha2 } },
        @{ Label = 'subpath'; Patch = { param($e) $e.subpath = 'skills/other' } },
        @{ Label = 'subpath-case'; Patch = { param($e) $e.subpath = 'skills/TP-Skill' } },
        @{ Label = 'policy'; Patch = { param($e) $e.policy = 'unrestricted' } },
        @{ Label = 'multiple'; Patch = { param($e) $e.repo = 'evil/repo'; $e.subpath = 'skills/evil'; $e.policy = 'unrestricted' } }
    )

    foreach ($case in $mismatchCases) {
        $reg = Base-RegEntry
        & $case.Patch $reg
        Write-Reg $reg
        Write-Lock (Base-Lock)
        $snapLock = Get-TreeSnapshot $stateDir

        # Conventional verify must trigger fetch with CURRENT registry entry and must NOT return Verified=True
        Reset-Fetch 'throw'
        $err = ''
        $res = $null
        try { $res = Invoke-DevKitVerify -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit }
        catch { $err = $_.Exception.Message }
        $calls = Get-FetchCalls
        $last = Get-LastEntry
        Assert-Prov ($null -eq $res -and $calls -eq 1 -and $err -like '*FETCH_TRIGGERED*') "S3-7 [$($case.Label)] conv verify must trigger fetch and not silently reuse lock (calls=$calls, err=$err)"
        Assert-Prov ($null -ne $last -and $last.repo -ceq $reg.repo -and $last.ref -ceq $reg.ref -and $last.subpath -ceq $reg.subpath -and $last.policy -ceq $reg.policy) "S3-7 [$($case.Label)] fetch must use CURRENT registry entry"
        Assert-Prov ((Get-TreeSnapshot $stateDir) -ceq $snapLock) "S3-7 [$($case.Label)] conv verify must not modify lock"

        # Conventional dry-run must trigger fetch and must NOT modify lock
        Reset-Fetch 'throw'
        $errDry = ''
        try { $null = Invoke-DevKitSync -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit -DryRun }
        catch { $errDry = $_.Exception.Message }
        Assert-Prov ((Get-FetchCalls) -eq 1 -and $errDry -like '*FETCH_TRIGGERED*') "S3-7 [$($case.Label)] conv dry-run must trigger fetch"
        Assert-Prov ((Get-TreeSnapshot $stateDir) -ceq $snapLock) "S3-7 [$($case.Label)] conv dry-run must not modify lock"

        # Offline verify must return provenance_mismatch without fetch
        Reset-Fetch 'throw'
        $vOff = Invoke-DevKitVerify -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit -Offline
        Assert-Prov ($vOff.Verified -eq $false -and @($vOff.Discrepancies | Where-Object { $_.Status -eq 'provenance_mismatch' }).Count -ge 1 -and (Get-FetchCalls) -eq 0) "S3-7 [$($case.Label)] offline verify must return provenance_mismatch without fetch"
        Assert-Prov ((Get-TreeSnapshot $stateDir) -ceq $snapLock) "S3-7 [$($case.Label)] offline verify must not modify lock"

        # Offline dry-run must block with provenance_mismatch without fetch
        Reset-Fetch 'throw'
        $dOff = Invoke-DevKitSync -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit -DryRun -Offline
        Assert-Prov ($dOff.Blocked -ge 1 -and $dOff.Incomplete -ge 1 -and (Get-FetchCalls) -eq 0) "S3-7 [$($case.Label)] offline dry-run must block without fetch"
        Assert-Prov ((Get-TreeSnapshot $stateDir) -ceq $snapLock) "S3-7 [$($case.Label)] offline dry-run must not modify lock"
    }

    # 8. Missing required provenance fields in lock
    Write-Reg (Base-RegEntry)
    foreach ($missField in @('repo', 'ref', 'subpath', 'policy')) {
        $lk = Base-Lock
        $lk.skills['tp-skill'].Remove($missField)
        Write-Lock $lk

        Reset-Fetch 'throw'
        $errM = ''
        try { $null = Invoke-DevKitVerify -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit } catch { $errM = $_.Exception.Message }
        Assert-Prov ((Get-FetchCalls) -eq 1 -and $errM -like '*FETCH_TRIGGERED*') "S8 [$missField] missing field must trigger fetch in conventional verify"

        Reset-Fetch 'throw'
        $offM = Invoke-DevKitVerify -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit -Offline
        Assert-Prov ($offM.Verified -eq $false -and @($offM.Discrepancies | Where-Object { $_.Status -eq 'insufficient_evidence' }).Count -ge 1 -and (Get-FetchCalls) -eq 0) "S8 [$missField] missing field must return insufficient_evidence offline"
    }

    # 9. Sync real on disposable fixture when provenance differs AND local file was modified — preserves local modification
    $regNew = Base-RegEntry
    $regNew.ref = $sha2
    Write-Reg $regNew
    Write-Lock (Base-Lock)
    Set-Content -LiteralPath $mockFile -Value $tpUpdated -NoNewline
    $localModPath = Join-Path $project '.agents/skills/tp-skill/SKILL.md'
    Set-Content -LiteralPath $localModPath -Value '# Local Edit' -NoNewline
    Reset-Fetch 'mock'
    $syncBlocked = Invoke-DevKitSync -ProjectDir $project -Manifest $manifest -StateDir $stateDir -DevKitRoot $devKit -ErrorAction Continue
    Assert-Prov ($syncBlocked.Blocked -ge 1) 'S9: sync with local modification and upstream provenance change must block'
    Assert-Prov ([IO.File]::ReadAllText($localModPath) -ceq '# Local Edit') 'S9: local modification must be preserved'

    # 10. Official registry compatibility
    $official = Get-DevKitThirdPartyRegistry -DevKitRoot $DevKitRoot
    foreach ($p in $official.registry.PSObject.Properties) {
        $resolved = Resolve-DevKitThirdParty -ComponentName $p.Name -DevKitRoot $DevKitRoot
        Assert-Prov ($null -ne $resolved) "S10: official registry entry '$($p.Name)' must resolve"
    }
}
finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failures.Count) { throw ($failures -join [Environment]::NewLine) }
Write-Host 'PASS: complete third-party lock provenance validation'
