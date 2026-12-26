param([string]$DevKitRoot = (Split-Path -Parent $PSScriptRoot))
$ErrorActionPreference = 'Stop'

$module = Import-Module (Join-Path $DevKitRoot 'src/DevKit.Engine.psm1') -Force -DisableNameChecking -PassThru
$root = Join-Path ([IO.Path]::GetTempPath()) "devkit-immref-test-$([guid]::NewGuid().ToString('N'))"
$null = New-Item -ItemType Directory -Path $root
$failures = [Collections.Generic.List[string]]::new()

function Assert-Ref($Condition, [string]$Message) {
    if (-not $Condition) { $failures.Add($Message) }
}

try {
    # 1. Official registry must remain valid without modifications
    $officialReg = Get-DevKitThirdPartyRegistry -DevKitRoot $DevKitRoot
    Assert-Ref ($null -ne $officialReg -and $null -ne $officialReg.registry) 'Official registry must load'
    foreach ($prop in $officialReg.registry.PSObject.Properties) {
        $resolved = $null
        try { $resolved = Resolve-DevKitThirdParty -ComponentName $prop.Name -DevKitRoot $DevKitRoot }
        catch { $failures.Add("Official registry entry '$($prop.Name)' failed Resolve-DevKitThirdParty: $($_.Exception.Message)") }
        Assert-Ref ($null -ne $resolved -and $resolved.ref -cmatch '\A[0-9a-fA-F]{40}\z') "Official entry '$($prop.Name)' must have SHA-40"
    }

    # Build disposable DevKit fixture
    $devKit = Join-Path $root 'devkit'
    $project = Join-Path $root 'project'
    $stateDir = Join-Path $root 'state'
    $regDir = Join-Path $devKit 'registry'
    $null = New-Item -ItemType Directory -Path $regDir -Force
    $null = New-Item -ItemType Directory -Path $project -Force
    $null = New-Item -ItemType Directory -Path $stateDir -Force

    function Write-CustomRegistry([object]$Entries) {
        $obj = @{ version = '1.0.0'; registry = $Entries }
        [IO.File]::WriteAllText((Join-Path $regDir 'third-party.json'), ($obj | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
    }

    $lowerSha = 'abcdef0123456789abcdef0123456789abcdef01'
    $upperSha = 'ABCDEF0123456789ABCDEF0123456789ABCDEF01'

    # 2. Valid SHA-40 lowercase and uppercase must be accepted by Resolve-DevKitThirdParty
    Write-CustomRegistry @{
        'valid-lower' = @{ type = 'github'; repo = 'fixture/repo'; ref = $lowerSha; subpath = 'skills/a'; policy = 'data-only' }
        'valid-upper' = @{ type = 'github'; repo = 'fixture/repo'; ref = $upperSha; subpath = 'skills/a'; policy = 'data-only' }
    }
    $rLow = Resolve-DevKitThirdParty -ComponentName 'valid-lower' -DevKitRoot $devKit
    $rUp = Resolve-DevKitThirdParty -ComponentName 'valid-upper' -DevKitRoot $devKit
    Assert-Ref ($rLow.ref -eq $lowerSha) 'Lowercase SHA-40 must resolve'
    Assert-Ref ($rUp.ref -ceq $upperSha -or $rUp.ref -ceq $lowerSha) 'Uppercase SHA-40 must resolve'

    # 3. Exhaustive invalid ref matrix (both Resolve-DevKitThirdParty and direct Fetch-DevKitThirdParty)
    $invalidRefs = @(
        @{ Label = 'branch'; Value = 'main' },
        @{ Label = 'tag'; Value = 'v1.0.0' },
        @{ Label = 'HEAD'; Value = 'HEAD' },
        @{ Label = 'short-sha'; Value = 'abcdef1234' },
        @{ Label = 'sha-39'; Value = ('a' * 39) },
        @{ Label = 'sha-41'; Value = ('a' * 41) },
        @{ Label = 'non-hex'; Value = ('g' + ('a' * 39)) },
        @{ Label = 'empty'; Value = '' },
        @{ Label = 'whitespace'; Value = '   ' },
        @{ Label = 'null'; Value = $null },
        @{ Label = 'leading-space'; Value = " $lowerSha" },
        @{ Label = 'trailing-space'; Value = "$lowerSha " },
        @{ Label = 'trailing-newline'; Value = "$lowerSha`n" },
        @{ Label = 'rev-tilde'; Value = 'HEAD~1' },
        @{ Label = 'rev-caret'; Value = 'main^{commit}' },
        @{ Label = 'symbolic-ref'; Value = 'refs/heads/main' },
        @{ Label = 'tag-ref'; Value = 'refs/tags/v1.0.0' }
    )

    $tempBefore = @(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Filter 'devkit-tp-git-*' -Directory -ErrorAction SilentlyContinue).FullName

    foreach ($case in $invalidRefs) {
        $name = "bad-$($case.Label)"
        $entryObj = [pscustomobject]@{
            type    = 'github'
            repo    = 'fixture/repo'
            ref     = $case.Value
            subpath = 'skills/a'
            policy  = 'data-only'
        }
        Write-CustomRegistry @{ $name = @{ type = 'github'; repo = 'fixture/repo'; ref = $case.Value; subpath = 'skills/a'; policy = 'data-only' } }

        # Level 1: Resolve-DevKitThirdParty
        $resolveErr = ''
        try { $null = Resolve-DevKitThirdParty -ComponentName $name -DevKitRoot $devKit }
        catch { $resolveErr = $_.Exception.Message }
        Assert-Ref ($resolveErr -match '40' -and $resolveErr -match 'SHA') "Resolve must reject '$($case.Label)' with SHA-40 message, got '$resolveErr'"

        # Level 2: Direct Fetch-DevKitThirdParty (must reject before creating temp dir or running git)
        $fetchErr = ''
        try { $null = Fetch-DevKitThirdParty -ComponentName $name -RegistryEntry $entryObj }
        catch { $fetchErr = $_.Exception.Message }
        Assert-Ref ($fetchErr -match '40' -and $fetchErr -match 'SHA') "Direct Fetch must reject '$($case.Label)' with SHA-40 message, got '$fetchErr'"
    }

    $tempAfterInvalid = @(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Filter 'devkit-tp-git-*' -Directory -ErrorAction SilentlyContinue).FullName
    $leakedInvalid = @($tempAfterInvalid | Where-Object { $_ -notin $tempBefore })
    Assert-Ref ($leakedInvalid.Count -eq 0) "Invalid refs created temp directories: $($leakedInvalid -join ', ')"

    # 4. Offline verify & dry-run with invalid ref in custom registry must fail without calling fetch
    Write-CustomRegistry @{ 'mutable' = @{ type = 'github'; repo = 'fixture/repo'; ref = 'main'; subpath = 'skills/a'; policy = 'data-only' } }
    $manifestMut = [pscustomobject]@{ profile = 'fixture'; thirdPartySkills = @('mutable') }
    # Even with an existing lock, mutable ref must be rejected
    $lockObj = @{
        lockfileVersion = '1.0.0'
        profile         = 'fixture@1.0.0'
        skills          = @{
            'mutable' = @{
                source  = 'third-party:github:fixture/repo@main'
                repo    = 'fixture/repo'
                ref     = 'main'
                subpath = 'skills/a'
                policy  = 'data-only'
                files   = @{ 'SKILL.md' = @{ sha256 = ('0' * 64) } }
            }
        }
    }
    [IO.File]::WriteAllText((Join-Path $stateDir 'agent-devkit.lock'), ($lockObj | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))

    $offErr = ''
    try { $null = Invoke-DevKitVerify -ProjectDir $project -Manifest $manifestMut -StateDir $stateDir -DevKitRoot $devKit -Offline }
    catch { $offErr = $_.Exception.Message }
    Assert-Ref ($offErr -match '40' -and $offErr -match 'SHA') "Offline verify must reject mutable ref even with lock, got '$offErr'"

    $dryErr = ''
    try { $null = Invoke-DevKitSync -ProjectDir $project -Manifest $manifestMut -StateDir $stateDir -DevKitRoot $devKit -DryRun -Offline }
    catch { $dryErr = $_.Exception.Message }
    Assert-Ref ($dryErr -match '40' -and $dryErr -match 'SHA') "Offline dry-run must reject mutable ref even with lock, got '$dryErr'"

    # 5. Instrumented git tests for acquired commit verification (match, mismatch, non-commit, failure cleanup)
    $fakeGitDir = Join-Path $root 'fake-git'
    $null = New-Item -ItemType Directory -Path $fakeGitDir -Force
    $fakeGit = Join-Path $fakeGitDir 'git.cmd'
    $expectedSha = '1111111111111111111111111111111111111111'
    $wrongSha = '2222222222222222222222222222222222222222'
    $fakeScript = @"
@echo off
setlocal EnableDelayedExpansion
set "args=%*"
echo !args! | findstr /C:"rev-parse HEAD" >nul
if not errorlevel 1 (
  if "%FAKE_GIT_MODE%"=="mismatch" (
    echo $wrongSha
    exit /b 0
  )
  echo $expectedSha
  exit /b 0
)
echo !args! | findstr /C:"cat-file -t" >nul
if not errorlevel 1 (
  if "%FAKE_GIT_MODE%"=="noncommit" (
    echo tree
    exit /b 0
  )
  echo commit
  exit /b 0
)
echo !args! | findstr /C:"fetch " >nul
if not errorlevel 1 (
  if "%FAKE_GIT_MODE%"=="failfetch" (
    echo simulated fetch failure 1>&2
    exit /b 1
  )
  exit /b 0
)
echo !args! | findstr /C:"checkout " >nul
if not errorlevel 1 (
  for %%A in (%*) do set "lastdir=%%~A"
  mkdir "%FAKE_REPO_DEST%\skills\a" 2>nul
  echo # Fake > "%FAKE_REPO_DEST%\skills\a\SKILL.md"
  exit /b 0
)
exit /b 0
"@
    [IO.File]::WriteAllText($fakeGit, $fakeScript, [Text.UTF8Encoding]::new($false))

    # Helper to test Fetch-DevKitThirdParty with mocked git.exe via PATH
    function Test-FetchWithGitMode([string]$Mode, [string]$RefToUse) {
        $prevPath = $env:PATH
        $prevMode = $env:FAKE_GIT_MODE
        $prevDest = $env:FAKE_REPO_DEST
        $beforeDirs = @(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Filter 'devkit-tp-git-*' -Directory -ErrorAction SilentlyContinue).FullName
        $createdByTest = $null
        try {
            $env:FAKE_GIT_MODE = $Mode
            $env:FAKE_REPO_DEST = ''
            # Create a wrapper via module script scope using Get-Command mock so we don't depend on cmd quoting for tempBase
            $entry = [pscustomobject]@{
                type    = 'github'
                repo    = 'fixture/repo'
                ref     = $RefToUse
                subpath = 'skills/a'
                policy  = 'data-only'
            }
            $fakeGitPs = Join-Path $fakeGitDir 'git.ps1'
            $gitShim = @"
param([Parameter(ValueFromRemainingArguments=`$true)][string[]]`$GitArgs)
`$joined = `$GitArgs -join ' '
if (`$joined -match 'cat-file -t') {
    if (`$env:FAKE_GIT_MODE -eq 'noncommit') { Write-Output 'tree'; exit 0 }
    Write-Output 'commit'; exit 0
}
if (`$joined -match 'rev-parse HEAD') {
    if (`$env:FAKE_GIT_MODE -eq 'mismatch') { Write-Output '$wrongSha'; exit 0 }
    Write-Output '$expectedSha'; exit 0
}
if (`$joined -match 'fetch ') {
    if (`$env:FAKE_GIT_MODE -eq 'failfetch') { Write-Output 'simulated fetch failure'; exit 1 }
    exit 0
}
if (`$joined -match 'checkout ') {
    `$cIdx = [array]::IndexOf(`$GitArgs, '-C')
    if (`$cIdx -ge 0 -and (`$cIdx + 1) -lt `$GitArgs.Count) {
        `$dest = Join-Path `$GitArgs[`$cIdx + 1] 'skills\a'
        New-Item -ItemType Directory -Path `$dest -Force | Out-Null
        Set-Content -LiteralPath (Join-Path `$dest 'SKILL.md') -Value '# Fake' -NoNewline
    }
    exit 0
}
exit 0
"@
            [IO.File]::WriteAllText($fakeGitPs, $gitShim, [Text.UTF8Encoding]::new($false))
            & $module {
                param($ShimPath)
                $script:fakeShim = $ShimPath
                function script:Get-Command {
                    param($Name, $ErrorAction)
                    if ($Name -eq 'git' -or $Name -eq 'git.exe') {
                        return [pscustomobject]@{ Source = $script:fakeShim }
                    }
                    return Microsoft.PowerShell.Core\Get-Command @PSBoundParameters
                }
            } $fakeGitPs

            $result = Fetch-DevKitThirdParty -ComponentName 'fake-skill' -RegistryEntry $entry
            $createdByTest = $result.tempBase
            return @{ Ok = $true; Result = $result; Error = ''; Before = $beforeDirs }
        }
        catch {
            return @{ Ok = $false; Result = $null; Error = $_.Exception.Message; Before = $beforeDirs }
        }
        finally {
            $env:PATH = $prevPath
            $env:FAKE_GIT_MODE = $prevMode
            $env:FAKE_REPO_DEST = $prevDest
            if ($createdByTest -and (Test-Path -LiteralPath $createdByTest)) {
                Remove-Item -LiteralPath $createdByTest -Recurse -Force -ErrorAction SilentlyContinue
            }
            & $module { Remove-Item Function:script:Get-Command -ErrorAction SilentlyContinue }
        }
    }

    # Matching commit SHA (uppercase input matches lowercase HEAD)
    $mOk = Test-FetchWithGitMode -Mode 'match' -RefToUse $expectedSha.ToUpperInvariant()
    Assert-Ref ($mOk.Ok -eq $true -and $mOk.Result.ref -ceq $expectedSha) "Matching commit SHA must succeed and normalize to lowercase (err=$($mOk.Error))"

    # Mismatched acquired HEAD
    $mMis = Test-FetchWithGitMode -Mode 'mismatch' -RefToUse $expectedSha
    Assert-Ref ($mMis.Ok -eq $false -and $mMis.Error -match 'SHA|verification') "Mismatched HEAD must fail (got '$($mMis.Error)')"
    $afterMis = @(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Filter 'devkit-tp-git-*' -Directory -ErrorAction SilentlyContinue).FullName
    Assert-Ref (@($afterMis | Where-Object { $_ -notin $mMis.Before }).Count -eq 0) 'Mismatched HEAD must clean temp dir'

    # Non-commit object
    $mNon = Test-FetchWithGitMode -Mode 'noncommit' -RefToUse $expectedSha
    Assert-Ref ($mNon.Ok -eq $false -and $mNon.Error -match 'not a commit') "Non-commit object must fail (got '$($mNon.Error)')"
    $afterNon = @(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Filter 'devkit-tp-git-*' -Directory -ErrorAction SilentlyContinue).FullName
    Assert-Ref (@($afterNon | Where-Object { $_ -notin $mNon.Before }).Count -eq 0) 'Non-commit object must clean temp dir'

    # Fetch failure cleans temp dir
    $mFail = Test-FetchWithGitMode -Mode 'failfetch' -RefToUse $expectedSha
    Assert-Ref ($mFail.Ok -eq $false -and $mFail.Error -match 'Failed to fetch') "Fetch failure must propagate error (got '$($mFail.Error)')"
    $afterFail = @(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Filter 'devkit-tp-git-*' -Directory -ErrorAction SilentlyContinue).FullName
    Assert-Ref (@($afterFail | Where-Object { $_ -notin $mFail.Before }).Count -eq 0) 'Fetch failure must clean temp dir'

    # 6. Conventional mode lock reuse must NOT silently reuse a lock with a different ref
    Write-CustomRegistry @{ 'pinned' = @{ type = 'github'; repo = 'fixture/repo'; ref = $expectedSha; subpath = 'skills/a'; policy = 'data-only' } }
    foreach ($t in @('.agents/skills/pinned', '.claude/skills/pinned')) {
        $d = Join-Path $project $t
        $null = New-Item -ItemType Directory -Path $d -Force
        Set-Content -LiteralPath (Join-Path $d 'SKILL.md') -Value '# Old' -NoNewline
    }
    $oldLock = @{
        lockfileVersion = '1.0.0'
        profile         = 'fixture@1.0.0'
        skills          = @{
            'pinned' = @{
                source  = "third-party:github:fixture/repo@$wrongSha"
                repo    = 'fixture/repo'
                ref     = $wrongSha
                subpath = 'skills/a'
                policy  = 'data-only'
                files   = @{ 'SKILL.md' = @{ sha256 = ('0' * 64) } }
            }
        }
    }
    [IO.File]::WriteAllText((Join-Path $stateDir 'agent-devkit.lock'), ($oldLock | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
    $manifestPinned = [pscustomobject]@{ profile = 'fixture'; thirdPartySkills = @('pinned') }
    & $module {
        $script:convReuseFetchCalls = 0
        function script:Fetch-DevKitThirdParty {
            param($ComponentName, $RegistryEntry, $MockDir)
            $script:convReuseFetchCalls++
            throw "TRIGGERED_REFETCH:$($RegistryEntry.ref)"
        }
    }
    $reuseErr = ''
    try { $null = Invoke-DevKitVerify -ProjectDir $project -Manifest $manifestPinned -StateDir $stateDir -DevKitRoot $devKit }
    catch { $reuseErr = $_.Exception.Message }
    $reuseCalls = & $module { $script:convReuseFetchCalls }
    Assert-Ref ($reuseCalls -eq 1 -and $reuseErr -like "*TRIGGERED_REFETCH:$expectedSha*") "Conventional verify must not silently reuse lock with mismatched ref (calls=$reuseCalls, err=$reuseErr)"
}
finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failures.Count) { throw ($failures -join [Environment]::NewLine) }
Write-Host 'PASS: immutable third-party commit references'
