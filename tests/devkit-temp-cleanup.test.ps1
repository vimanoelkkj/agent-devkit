param([string]$DevKitRoot = (Split-Path -Parent $PSScriptRoot))
$ErrorActionPreference = 'Stop'
$module = Import-Module (Join-Path $DevKitRoot 'src/DevKit.Engine.psm1') -Force -DisableNameChecking -PassThru
$root = Join-Path ([IO.Path]::GetTempPath()) "devkit-cleanup-test-$([guid]::NewGuid().ToString('N'))"
$null = New-Item -ItemType Directory -Path $root
$failures = [Collections.Generic.List[string]]::new()
$created = [Collections.Generic.List[string]]::new()
function Assert-Cleanup($Condition, [string]$Message) {
    if (-not $Condition) { $failures.Add($Message) }
}
try {
    $project = New-Item -ItemType Directory -Path (Join-Path $root 'project')
    $registryDir = New-Item -ItemType Directory -Path (Join-Path $root 'registry')
    $mockDir = New-Item -ItemType Directory -Path (Join-Path $root 'mock')
    $package = New-Item -ItemType Directory -Path (Join-Path $mockDir.FullName 'package')
    $file = Join-Path $package.FullName 'SKILL.md'
    Set-Content -LiteralPath $file -Value 'Fixture'
    $null = New-Item -ItemType Directory -Path (Join-Path $mockDir.FullName 'empty')
    $entry = @{ type = 'github'; repo = 'fixture/repo'; ref = 'a' * 40; subpath = 'package' }
    $registry = @{ registry = @{
        'fixture-skill' = $entry
        'empty-skill' = $entry.Clone()
        'broken-skill' = $entry.Clone()
    }}
    $registry.registry.'empty-skill'.subpath = 'empty'
    $registry.registry.'broken-skill'.subpath = 'missing'
    $registry | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $registryDir.FullName 'third-party.json')

    & $module {
        param($FixturePath, $OwnedPaths)
        $script:fixturePath = $FixturePath
        $script:ownedPaths = $OwnedPaths
        $script:actualFetch = (Get-Item Function:Fetch-DevKitThirdParty).ScriptBlock
        function script:Fetch-DevKitThirdParty($ComponentName, $RegistryEntry) {
            $fetched = & $script:actualFetch -ComponentName $ComponentName -RegistryEntry $RegistryEntry -MockDir $script:fixturePath
            $script:ownedPaths.Add($fetched.tempBase)
            $fetched
        }
    } $mockDir.FullName $created

    $arguments = @{ ProjectDir = $project.FullName; DevKitRoot = $root }
    $manifest = [pscustomobject]@{ profile = 'fixture'; thirdPartySkills = @('fixture-skill') }
    $lock = @{ skills = @{ 'fixture-skill' = @{ files = @{ 'SKILL.md' = @{ sha256 = (Get-DevKitSha256 -Path $file) } } } } }
    $lock | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $project.FullName 'agent-devkit.lock')
    $verification = Invoke-DevKitVerify @arguments -Manifest $manifest -StateDir $project.FullName
    Assert-Cleanup (-not $verification.Verified -and $verification.Discrepancies.Count -gt 0) 'Missing consumer files must fail verification'
    Assert-Cleanup ($created.Count -eq 1 -and -not (Test-Path -LiteralPath $created[0])) 'Failed verification leaked a fetched package'

    $manifest.thirdPartySkills = @('empty-skill')
    $verification = Invoke-DevKitVerify @arguments -Manifest $manifest -StateDir $project.FullName
    Assert-Cleanup ($verification.Verified -and $verification.TotalFiles -eq 0) 'Empty-package verification should succeed with an existing lock'
    Assert-Cleanup ($created.Count -eq 2 -and -not (Test-Path -LiteralPath $created[1])) 'Successful verification leaked an empty package'
    $preview = Invoke-DevKitSync @arguments -Manifest $manifest -StateDir $project.FullName -DryRun
    Assert-Cleanup ($preview.TotalFiles -eq 0 -and $preview.Materialized -eq 0) 'Dry run should report no files for an empty package'
    Assert-Cleanup ($created.Count -eq 3 -and -not (Test-Path -LiteralPath $created[2])) 'Dry run leaked an empty package'

    $manifest.thirdPartySkills = @('fixture-skill', 'broken-skill')
    foreach ($command in @('Invoke-DevKitVerify', 'Test-DevKitProjectState')) {
        $before = @(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Filter 'devkit-tp-git-*' -Directory).FullName
        $rejected = $false
        try { $null = & $command @arguments -Manifest $manifest }
        catch { $rejected = $_.Exception.Message -like "*Subpath 'missing'*" }
        Assert-Cleanup $rejected "$command should propagate the second acquisition error"
        $leaked = @(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Filter 'devkit-tp-git-*' -Directory |
            Where-Object { $_.FullName -notin $before })
        Assert-Cleanup ($leaked.Count -eq 0) "$command leaked a package when a later fetch threw"
    }

    $manifest.thirdPartySkills = @('fixture-skill')
    $state = @(Test-DevKitProjectState @arguments -Manifest $manifest)
    Assert-Cleanup ($state.Count -gt 0 -and (Test-Path -LiteralPath $state[0].SourcePath -PathType Leaf)) 'Direct state callers must retain usable sources'
    Assert-Cleanup (Test-Path -LiteralPath $file -PathType Leaf) 'Cleanup removed the pre-existing mock source'

    # ReadOnly directory cleanup and allowlist safety checks (DK-R02)
    $tempRoot = [IO.Path]::GetTempPath()
    $roEmpty = (New-Item -ItemType Directory -Path (Join-Path $tempRoot ("devkit-tp-git-" + [guid]::NewGuid().ToString('N'))) -Force).FullName
    $roNested = (New-Item -ItemType Directory -Path (Join-Path $tempRoot ("devkit-tp-git-" + [guid]::NewGuid().ToString('N'))) -Force).FullName
    $roExternal = (New-Item -ItemType Directory -Path (Join-Path $tempRoot ("devkit-external-ro-" + [guid]::NewGuid().ToString('N'))) -Force).FullName
    $roBadName = (New-Item -ItemType Directory -Path (Join-Path $tempRoot 'devkit-tp-git-invalid-name') -Force).FullName
    $roSubParent = (New-Item -ItemType Directory -Path (Join-Path $tempRoot ("devkit-sub-parent-" + [guid]::NewGuid().ToString('N'))) -Force).FullName
    $roNestedOutside = (New-Item -ItemType Directory -Path (Join-Path $roSubParent ("devkit-tp-git-" + ('e' * 32))) -Force).FullName
    $created.Add($roEmpty)
    $created.Add($roNested)
    try {
        $diEmpty = [IO.DirectoryInfo]::new($roEmpty)
        $diEmpty.Attributes = $diEmpty.Attributes -bor [IO.FileAttributes]::ReadOnly

        $roSub = (New-Item -ItemType Directory -Path (Join-Path $roNested 'sub') -Force).FullName
        $roLeaf = Join-Path $roSub 'file.txt'
        Set-Content -LiteralPath $roLeaf -Value 'readonly'
        $fiLeaf = [IO.FileInfo]::new($roLeaf)
        $fiLeaf.Attributes = $fiLeaf.Attributes -bor [IO.FileAttributes]::ReadOnly -bor [IO.FileAttributes]::Hidden
        $diSub = [IO.DirectoryInfo]::new($roSub)
        $diSub.Attributes = $diSub.Attributes -bor [IO.FileAttributes]::ReadOnly -bor [IO.FileAttributes]::Hidden
        $diNested = [IO.DirectoryInfo]::new($roNested)
        $diNested.Attributes = $diNested.Attributes -bor [IO.FileAttributes]::ReadOnly

        foreach ($protected in @($roExternal, $roBadName, $roNestedOutside)) {
            $diProt = [IO.DirectoryInfo]::new($protected)
            $diProt.Attributes = $diProt.Attributes -bor [IO.FileAttributes]::ReadOnly
        }

        & $module { param($Paths) Remove-DevKitFetchDirectories -Paths $Paths -WarningAction SilentlyContinue } @(
            $roEmpty, $roNested, $roExternal, $roBadName, $roNestedOutside
        )

        Assert-Cleanup (-not (Test-Path -LiteralPath $roEmpty)) 'Cleanup failed to remove empty ReadOnly fetch directory'
        Assert-Cleanup (-not (Test-Path -LiteralPath $roNested)) 'Cleanup failed to remove nested ReadOnly fetch directory/subdir/file'
        foreach ($protected in @($roExternal, $roBadName, $roNestedOutside)) {
            Assert-Cleanup (Test-Path -LiteralPath $protected) "Cleanup removed protected directory: $protected"
            Assert-Cleanup ([bool]([IO.DirectoryInfo]::new($protected).Attributes -band [IO.FileAttributes]::ReadOnly)) "Cleanup altered ReadOnly attribute on protected directory: $protected"
        }
    }
    finally {
        foreach ($dir in @($roEmpty, $roNested, $roExternal, $roBadName, $roSubParent)) {
            if (Test-Path -LiteralPath $dir) {
                $pending = [Collections.Generic.Stack[string]]::new()
                $toClear = [Collections.Generic.List[string]]::new()
                $pending.Push($dir)
                while ($pending.Count -gt 0) {
                    $cur = $pending.Pop()
                    $toClear.Add($cur)
                    $curInfo = [IO.DirectoryInfo]::new($cur)
                    foreach ($c in $curInfo.EnumerateFileSystemInfos()) {
                        if ($c -is [IO.DirectoryInfo]) { $pending.Push($c.FullName) }
                        elseif ($c.Attributes -band [IO.FileAttributes]::ReadOnly) {
                            $c.Attributes = $c.Attributes -band (-bnot [IO.FileAttributes]::ReadOnly)
                        }
                    }
                }
                foreach ($d in $toClear) {
                    $di = [IO.DirectoryInfo]::new($d)
                    if ($di.Attributes -band [IO.FileAttributes]::ReadOnly) {
                        $di.Attributes = $di.Attributes -band (-bnot [IO.FileAttributes]::ReadOnly)
                    }
                }
                Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}
finally {
    foreach ($path in $created) {
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force }
    }
    Remove-Item -LiteralPath $root -Recurse -Force
}
if ($failures.Count) { throw ($failures -join [Environment]::NewLine) }
Write-Host 'PASS: temporary resource cleanup regression'
