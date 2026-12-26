param([string]$DevKitRoot = (Split-Path -Parent $PSScriptRoot))
$ErrorActionPreference = 'Stop'

$module = Import-Module (Join-Path $DevKitRoot 'src/DevKit.Engine.psm1') -Force -DisableNameChecking -PassThru
$root = Join-Path ([IO.Path]::GetTempPath()) "devkit-offline-test-$([guid]::NewGuid().ToString('N'))"
$null = New-Item -ItemType Directory -Path $root
$failures = [Collections.Generic.List[string]]::new()

function Assert-Offline($Condition, [string]$Message) {
    if (-not $Condition) { $failures.Add($Message) }
}

function Get-TreeSnapshot([string]$DirPath) {
    if (-not (Test-Path -LiteralPath $DirPath -PathType Container)) { return '' }
    $entries = Get-ChildItem -LiteralPath $DirPath -Recurse -Force | Sort-Object FullName
    $lines = foreach ($entry in $entries) {
        $rel = $entry.FullName.Substring($DirPath.Length).TrimStart('\', '/').Replace('\', '/')
        if ($entry.PSIsContainer) {
            "D:$rel"
        }
        else {
            "F:${rel}:$(Get-DevKitSha256 -Path $entry.FullName)"
        }
    }
    return ($lines -join "`n")
}

function Reset-Dir([string]$DirPath) {
    if (Test-Path -LiteralPath $DirPath) { Remove-Item -LiteralPath $DirPath -Recurse -Force }
    $null = New-Item -ItemType Directory -Path $DirPath -Force
}

try {
    # Build disposable DevKit fixture
    $devKit = Join-Path $root 'devkit'
    $project = Join-Path $root 'project'
    $stateDir = Join-Path $root 'state'
    $null = New-Item -ItemType Directory -Path (Join-Path $devKit 'core/skills/local-skill') -Force
    $null = New-Item -ItemType Directory -Path (Join-Path $devKit 'registry') -Force
    $null = New-Item -ItemType Directory -Path $project -Force
    $null = New-Item -ItemType Directory -Path $stateDir -Force

    $localSkillFile = Join-Path $devKit 'core/skills/local-skill/SKILL.md'
    Set-Content -LiteralPath $localSkillFile -Value '# Local Skill' -NoNewline
    $localSkillHash = Get-DevKitSha256 -Path $localSkillFile

    $tpRef = 'a' * 40
    $registry = @{
        version  = '1.0.0'
        registry = @{
            'tp-skill' = @{
                type                 = 'github'
                repo                 = 'fixture/tp-repo'
                ref                  = $tpRef
                subpath              = 'skills/tp-skill'
                license              = 'MIT'
                policy               = 'data-only'
                allowedExtensions    = @('.md', '.txt', '.json')
                disallowedExtensions = @('.exe', '.ps1', '.sh')
            }
        }
    }
    [IO.File]::WriteAllText((Join-Path $devKit 'registry/third-party.json'), ($registry | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))

    # Instrument Fetch-DevKitThirdParty to fail loudly if called during offline mode
    & $module {
        $script:offlineTestFetchCalls = 0
        $script:originalFetch = (Get-Item Function:Fetch-DevKitThirdParty).ScriptBlock
        function script:Fetch-DevKitThirdParty {
            param($ComponentName, $RegistryEntry, $MockDir)
            $script:offlineTestFetchCalls++
            throw "FORBIDDEN_FETCH_CALLED: Fetch-DevKitThirdParty was called for '$ComponentName' during offline operation!"
        }
    }

    function Get-FetchCallCount {
        return (& $module { $script:offlineTestFetchCalls })
    }

    function Reset-FetchCallCount {
        & $module { $script:offlineTestFetchCalls = 0 }
    }

    function Install-LocalSkill([string]$ProjectDir, [string]$Content) {
        foreach ($t in @('.agents/skills/local-skill', '.claude/skills/local-skill')) {
            $d = Join-Path $ProjectDir $t
            $null = New-Item -ItemType Directory -Path $d -Force
            Set-Content -LiteralPath (Join-Path $d 'SKILL.md') -Value $Content -NoNewline
        }
    }

    function Install-TpSkill([string]$ProjectDir, [string]$Content) {
        foreach ($t in @('.agents/skills/tp-skill', '.claude/skills/tp-skill')) {
            $d = Join-Path $ProjectDir $t
            $null = New-Item -ItemType Directory -Path $d -Force
            Set-Content -LiteralPath (Join-Path $d 'SKILL.md') -Value $Content -NoNewline
        }
    }

    $tpContent = '# Third-Party Skill'
    $tpTempFile = Join-Path $root 'tp-source.md'
    Set-Content -LiteralPath $tpTempFile -Value $tpContent -NoNewline
    $tpHash = Get-DevKitSha256 -Path $tpTempFile

    # Helper to write lock
    function Write-Lock([string]$Dir, [object]$LockObj) {
        [IO.File]::WriteAllText((Join-Path $Dir 'agent-devkit.lock'), ($LockObj | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
    }

    $tempBeforeAll = @(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Filter 'devkit-tp-git-*' -Directory -ErrorAction SilentlyContinue).FullName

    # Scenario 1: Verify offline with intact internal resources
    Reset-Dir $project; Reset-Dir $stateDir; Reset-FetchCallCount
    Install-LocalSkill $project '# Local Skill'
    Write-Lock $stateDir @{
        lockfileVersion = '1.0.0'
        profile         = 'fixture@1.0.0'
        skills          = @{
            'local-skill' = @{ source = 'core'; version = '1.0.0'; files = @{ 'SKILL.md' = @{ sha256 = $localSkillHash } } }
        }
    }
    $manifestLocal = [pscustomobject]@{ profile = 'fixture'; skills = @('local-skill') }
    $snapProj = Get-TreeSnapshot $project; $snapDk = Get-TreeSnapshot $devKit
    $res1 = Invoke-DevKitVerify -ProjectDir $project -Manifest $manifestLocal -StateDir $stateDir -DevKitRoot $devKit -Offline
    Assert-Offline ($res1.Verified -eq $true -and $res1.Discrepancies.Count -eq 0) 'S1: intact local resources should verify offline'
    Assert-Offline ($res1.Offline -eq $true -and $res1.RemoteVerified -eq $false) 'S1: result must declare Offline=true and RemoteVerified=false'
    Assert-Offline ((Get-FetchCallCount) -eq 0) 'S1: fetch must not be called'
    Assert-Offline ((Get-TreeSnapshot $project) -ceq $snapProj) 'S1: consumer must not change'
    Assert-Offline ((Get-TreeSnapshot $devKit) -ceq $snapDk) 'S1: devkit must not change'

    # Scenario 2: Verify offline with modified internal resources
    Install-LocalSkill $project '# Modified Local Skill'
    Reset-FetchCallCount
    $res2 = Invoke-DevKitVerify -ProjectDir $project -Manifest $manifestLocal -StateDir $stateDir -DevKitRoot $devKit -Offline
    Assert-Offline ($res2.Verified -eq $false -and $res2.Discrepancies.Count -gt 0) 'S2: modified local resource must fail offline verify'
    Assert-Offline (@($res2.Discrepancies | Where-Object { $_.Status -eq 'modified' }).Count -gt 0) 'S2: discrepancy status must be modified'

    # Scenario 3: Third-party with valid lock, matching provenance, and intact local files
    Reset-Dir $project; Reset-Dir $stateDir; Reset-FetchCallCount
    Install-TpSkill $project $tpContent
    Write-Lock $stateDir @{
        lockfileVersion = '1.0.0'
        profile         = 'fixture@1.0.0'
        skills          = @{
            'tp-skill' = @{
                source  = "third-party:github:fixture/tp-repo@$tpRef"
                version = '1.0.0'
                repo    = 'fixture/tp-repo'
                ref     = $tpRef
                subpath = 'skills/tp-skill'
                policy  = 'data-only'
                license = 'MIT'
                files   = @{ 'SKILL.md' = @{ sha256 = $tpHash } }
            }
        }
    }
    $manifestTp = [pscustomobject]@{ profile = 'fixture'; thirdPartySkills = @('tp-skill') }
    $snapProj = Get-TreeSnapshot $project; $snapState = Get-TreeSnapshot $stateDir
    $res3 = Invoke-DevKitVerify -ProjectDir $project -Manifest $manifestTp -StateDir $stateDir -DevKitRoot $devKit -Offline
    Assert-Offline ($res3.Verified -eq $true -and $res3.Discrepancies.Count -eq 0) 'S3: third-party with valid lock & files should satisfy local offline integrity'
    Assert-Offline ($res3.RemoteVerified -eq $false) 'S3: must never claim remote verification succeeded'
    Assert-Offline ((Get-FetchCallCount) -eq 0) 'S3: fetch must not be called'
    Assert-Offline ((Get-TreeSnapshot $project) -ceq $snapProj) 'S3: consumer must not change'
    Assert-Offline ((Get-TreeSnapshot $stateDir) -ceq $snapState) 'S3: state must not change'

    # Scenario 4: Third-party with missing local files
    Remove-Item -LiteralPath (Join-Path $project '.claude/skills/tp-skill/SKILL.md') -Force
    Reset-FetchCallCount
    $res4 = Invoke-DevKitVerify -ProjectDir $project -Manifest $manifestTp -StateDir $stateDir -DevKitRoot $devKit -Offline
    Assert-Offline ($res4.Verified -eq $false) 'S4: missing third-party file must fail offline verify'
    Assert-Offline (@($res4.Discrepancies | Where-Object { $_.Status -eq 'missing' }).Count -ge 1) 'S4: must report missing status'
    Assert-Offline ((Get-FetchCallCount) -eq 0) 'S4: fetch must not be called'

    # Scenario 5: Third-party without lock
    Reset-Dir $project; Reset-Dir $stateDir; Reset-FetchCallCount
    Install-TpSkill $project $tpContent
    $res5 = Invoke-DevKitVerify -ProjectDir $project -Manifest $manifestTp -StateDir $stateDir -DevKitRoot $devKit -Offline
    Assert-Offline ($res5.Verified -eq $false) 'S5: third-party without lock must fail offline verify'
    Assert-Offline (@($res5.Discrepancies | Where-Object { $_.Status -eq 'insufficient_evidence' }).Count -ge 1) 'S5: must report insufficient_evidence'
    Assert-Offline ((Get-FetchCallCount) -eq 0) 'S5: fetch must not be called'

    # Scenario 6: Invalid JSON lock / incomplete lock provenance
    Reset-Dir $project; Reset-Dir $stateDir; Reset-FetchCallCount
    Install-TpSkill $project $tpContent
    [IO.File]::WriteAllText((Join-Path $stateDir 'agent-devkit.lock'), '{ invalid json', [Text.UTF8Encoding]::new($false))
    $res6a = Invoke-DevKitVerify -ProjectDir $project -Manifest $manifestTp -StateDir $stateDir -DevKitRoot $devKit -Offline
    Assert-Offline ($res6a.Verified -eq $false) 'S6a: invalid lock JSON must fail offline verify'
    Assert-Offline (@($res6a.Discrepancies | Where-Object { $_.Status -eq 'insufficient_evidence' }).Count -ge 1) 'S6a: invalid lock must report insufficient_evidence'

    Write-Lock $stateDir @{
        lockfileVersion = '1.0.0'
        profile         = 'fixture@1.0.0'
        skills          = @{
            'tp-skill' = @{
                source = "third-party:github:fixture/tp-repo@$tpRef"
                files  = @{ 'SKILL.md' = @{ sha256 = $tpHash } }
            }
        }
    }
    $res6b = Invoke-DevKitVerify -ProjectDir $project -Manifest $manifestTp -StateDir $stateDir -DevKitRoot $devKit -Offline
    Assert-Offline ($res6b.Verified -eq $false) 'S6b: lock missing provenance metadata must fail offline verify'
    Assert-Offline (@($res6b.Discrepancies | Where-Object { $_.Status -eq 'insufficient_evidence' }).Count -ge 1) 'S6b: missing provenance must report insufficient_evidence'
    Assert-Offline ((Get-FetchCallCount) -eq 0) 'S6b: fetch must not be called'

    # Scenario 7: Provenance mismatch between registry and lock
    foreach ($mismatchField in @(
        @{ Field = 'repo'; Value = 'other/repo' },
        @{ Field = 'ref'; Value = ('b' * 40) },
        @{ Field = 'subpath'; Value = 'skills/other' },
        @{ Field = 'policy'; Value = 'unrestricted' }
    )) {
        $entry = @{
            source  = "third-party:github:fixture/tp-repo@$tpRef"
            version = '1.0.0'
            repo    = 'fixture/tp-repo'
            ref     = $tpRef
            subpath = 'skills/tp-skill'
            policy  = 'data-only'
            license = 'MIT'
            files   = @{ 'SKILL.md' = @{ sha256 = $tpHash } }
        }
        $entry[$mismatchField.Field] = $mismatchField.Value
        Write-Lock $stateDir @{ lockfileVersion = '1.0.0'; profile = 'fixture@1.0.0'; skills = @{ 'tp-skill' = $entry } }
        Reset-FetchCallCount
        $res7 = Invoke-DevKitVerify -ProjectDir $project -Manifest $manifestTp -StateDir $stateDir -DevKitRoot $devKit -Offline
        Assert-Offline ($res7.Verified -eq $false) "S7: provenance mismatch on '$($mismatchField.Field)' must fail offline verify"
        Assert-Offline (@($res7.Discrepancies | Where-Object { $_.Status -eq 'provenance_mismatch' }).Count -ge 1) "S7: must report provenance_mismatch for '$($mismatchField.Field)'"
        Assert-Offline ((Get-FetchCallCount) -eq 0) "S7: fetch must not be called for '$($mismatchField.Field)'"
    }

    # Scenario 8: Dry-run offline with sufficient evidence
    Reset-Dir $project; Reset-Dir $stateDir; Reset-FetchCallCount
    Install-TpSkill $project $tpContent
    Write-Lock $stateDir @{
        lockfileVersion = '1.0.0'
        profile         = 'fixture@1.0.0'
        skills          = @{
            'tp-skill' = @{
                source  = "third-party:github:fixture/tp-repo@$tpRef"
                version = '1.0.0'
                repo    = 'fixture/tp-repo'
                ref     = $tpRef
                subpath = 'skills/tp-skill'
                policy  = 'data-only'
                license = 'MIT'
                files   = @{ 'SKILL.md' = @{ sha256 = $tpHash } }
            }
        }
    }
    $snapProj = Get-TreeSnapshot $project; $snapState = Get-TreeSnapshot $stateDir
    $res8 = Invoke-DevKitSync -ProjectDir $project -Manifest $manifestTp -StateDir $stateDir -DevKitRoot $devKit -DryRun -Offline
    Assert-Offline ($res8.DryRun -eq $true -and $res8.Offline -eq $true) 'S8: sync dry-run offline flags must be set'
    Assert-Offline ($res8.RemoteVerification -eq 'not_executed') 'S8: RemoteVerification must be not_executed'
    Assert-Offline ($res8.Blocked -eq 0 -and $res8.Synced -eq 2) 'S8: intact third-party should preview as synced'
    Assert-Offline ((Get-FetchCallCount) -eq 0) 'S8: fetch must not be called'
    Assert-Offline ((Get-TreeSnapshot $project) -ceq $snapProj) 'S8: consumer must not change'
    Assert-Offline ((Get-TreeSnapshot $stateDir) -ceq $snapState) 'S8: state must not change'

    # Scenario 9: Dry-run offline with insufficient evidence
    Reset-Dir $project; Reset-Dir $stateDir; Reset-FetchCallCount
    $res9 = Invoke-DevKitSync -ProjectDir $project -Manifest $manifestTp -StateDir $stateDir -DevKitRoot $devKit -DryRun -Offline
    Assert-Offline ($res9.Blocked -ge 1 -and $res9.Incomplete -ge 1) 'S9: insufficient evidence must block offline dry-run'
    Assert-Offline ((Get-FetchCallCount) -eq 0) 'S9: fetch must not be called'

    # Scenario 10: Reject sync -Offline without -DryRun
    $rejected = $false
    $errText = ''
    Reset-FetchCallCount
    try {
        $null = Invoke-DevKitSync -ProjectDir $project -Manifest $manifestLocal -StateDir $stateDir -DevKitRoot $devKit -Offline
    }
    catch {
        $rejected = $true
        $errText = $_.Exception.Message
    }
    Assert-Offline ($rejected -and $errText -like '*DryRun*') 'S10: sync -Offline without -DryRun must be explicitly rejected'
    Assert-Offline ((Get-FetchCallCount) -eq 0) 'S10: rejected sync must not call fetch'

    # Scenario 15: Conventional non-offline command still invokes fetch when needed
    # (must run before calling CLI script which re-imports module with -Force)
    Reset-Dir $project; Reset-Dir $stateDir; Reset-FetchCallCount
    $convErr = ''
    try {
        $null = Invoke-DevKitVerify -ProjectDir $project -Manifest $manifestTp -StateDir $stateDir -DevKitRoot $devKit
    }
    catch {
        $convErr = $_.Exception.Message
    }
    Assert-Offline ((Get-FetchCallCount) -eq 1 -and $convErr -like '*FORBIDDEN_FETCH_CALLED*') "S15: non-offline verify must preserve fetch behavior (calls=$(Get-FetchCallCount), err=$convErr)"

    # Scenario 10-CLI / 13: Verify CLI rejects sync -Offline without -DryRun and no temp dirs were created
    $cliPath = Join-Path $DevKitRoot 'bin/agent-devkit.ps1'
    $manifestFile = Join-Path $root 'manifest-tp.json'
    [IO.File]::WriteAllText($manifestFile, ($manifestTp | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    $cliErr = ''
    try {
        & $cliPath sync -ProjectDir $project -ManifestFile $manifestFile -StateDir $stateDir -Offline 2>&1 | Out-Null
    }
    catch {
        $cliErr = $_.Exception.Message
    }
    Assert-Offline ($cliErr -like '*DryRun*') "S10-CLI: CLI sync -Offline without -DryRun must throw DryRun error, got '$cliErr'"

    $tempAfterAll = @(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Filter 'devkit-tp-git-*' -Directory -ErrorAction SilentlyContinue).FullName
    $leaked = @($tempAfterAll | Where-Object { $_ -notin $tempBeforeAll })
    Assert-Offline ($leaked.Count -eq 0) "S13: offline operations created temp directories: $($leaked -join ', ')"
}
finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failures.Count) { throw ($failures -join [Environment]::NewLine) }
Write-Host 'PASS: strict offline mode contract'
