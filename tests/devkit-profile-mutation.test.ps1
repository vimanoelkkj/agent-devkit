param([string]$DevKitRoot = (Split-Path -Parent $PSScriptRoot))
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $DevKitRoot 'src/DevKit.Engine.psm1') -Force -DisableNameChecking
$root = Join-Path ([IO.Path]::GetTempPath()) "devkit-profile-test-$([guid]::NewGuid().ToString('N'))"
$null = New-Item -ItemType Directory -Path $root
$failures = [Collections.Generic.List[string]]::new()
function Assert-Profile($Condition, [string]$Message) {
    if (-not $Condition) { $failures.Add($Message) }
}
function Assert-Rejected([scriptblock]$Action, [string]$Message) {
    $before = [IO.File]::ReadAllText($path)
    $actualError = ''
    try { $null = & $Action }
    catch { $actualError = $_.Exception.Message }
    Assert-Profile ($actualError -like "*$Message*") "Expected rejection '$Message', received '$actualError'"
    Assert-Profile ([IO.File]::ReadAllText($path) -ceq $before) "Rejected mutation changed the profile: $Message"
}
function Assert-Preserved($Before, $After, [string]$Changed, [string]$Scenario) {
    $expected = @($Before.PSObject.Properties | Where-Object Name -NE $Changed)
    $actual = @($After.PSObject.Properties | Where-Object Name -NE $Changed)
    Assert-Profile ($actual.Count -eq $expected.Count) "$Scenario changed the number of unrelated properties"
    foreach ($property in $expected) {
        $actualProperty = $After.PSObject.Properties[$property.Name]
        $same = ($null -ne $actualProperty) -and
            ((ConvertTo-Json -InputObject $actualProperty.Value -Depth 40 -Compress) -ceq
             (ConvertTo-Json -InputObject $property.Value -Depth 40 -Compress))
        Assert-Profile $same "$Scenario lost or changed '$($property.Name)'"
    }
}
try {
    $folder = New-Item -ItemType Directory -Path (Join-Path $root 'profiles/fixture')
    $skill = New-Item -ItemType Directory -Path (Join-Path $root 'core/skills/fixture-core')
    Set-Content -LiteralPath (Join-Path $skill.FullName 'SKILL.md') -Value 'Fixture'
    $null = New-Item -ItemType Directory -Path (Join-Path $root 'registry')
    Copy-Item -LiteralPath (Join-Path $DevKitRoot 'registry/third-party.json') -Destination (Join-Path $root 'registry')
    $path = Join-Path $folder.FullName 'profile.json'
    $fixture = @"
{
  "name": "fixture",
  "version": "1.0.0",
  "description": "Fixture",
  "instructions": ["AGENTS.md"],
  "rules": ["core-rules"],
  "agents": ["reviewer"],
  "configs": [{"source": "example.json", "target": ".example.json"}],
  "overlays": ["fixture-overlay"],
  "discovery": {"roots": ["checkout"]},
  "targets": {"skills": [".agents/skills"], "hooks": [".claude/hooks"]},
  "hooks": ["fixture-hook"],
  "skills": ["previous"],
  "thirdPartySkills": ["graphify"],
  "metadata": {"date": "2027-01-01T00:00:00Z", "enabled": false},
  "future": {"skills": ["nested"], "text": "quoted \"skills\": [1]", "null": null,
             "depth": [[[[[[[[[[[[123]]]]]]]]]]]]}
}
"@
    $original = $fixture | ConvertFrom-Json
    $arguments = @{ ProfileName = 'fixture'; DevKitRoot = $root }
    foreach ($case in @(
        @{ Name = 'fixture-core'; List = 'skills'; Previous = 'previous' },
        @{ Name = 'caveman'; List = 'thirdPartySkills'; Previous = 'graphify' }
    )) {
        [IO.File]::WriteAllText($path, $fixture)
        $added = Add-DevKitProfileSkill @arguments -SkillName $case.Name
        $withSkill = [IO.File]::ReadAllText($path) | ConvertFrom-Json
        Assert-Profile ($added.TargetList -eq $case.List) "Wrong add list for $($case.Name)"
        Assert-Profile (($withSkill.($case.List) -join ',') -eq "$($case.Previous),$($case.Name)") "Wrong declaration after add"
        Assert-Preserved $original $withSkill $case.List "Adding $($case.Name)"
        Assert-Rejected { Add-DevKitProfileSkill @arguments -SkillName $case.Name } 'already declared'

        [IO.File]::WriteAllText($path, $fixture.Replace('"' + $case.Previous + '"', '"' + $case.Previous + '", "' + $case.Name + '"'))
        $removed = Remove-DevKitProfileSkill @arguments -SkillName $case.Name
        $withoutSkill = [IO.File]::ReadAllText($path) | ConvertFrom-Json
        Assert-Profile ($removed.RemovedFrom -eq $case.List) "Wrong remove list for $($case.Name)"
        Assert-Profile (($withoutSkill.($case.List) -join ',') -eq $case.Previous) "Wrong declaration after remove"
        Assert-Preserved $original $withoutSkill $case.List "Removing $($case.Name)"
        Assert-Rejected { Remove-DevKitProfileSkill @arguments -SkillName $case.Name } 'not declared'
    }

    [IO.File]::WriteAllText($path, '{"name":"fixture","future":{"skills":["untouched"]}}')
    $null = Add-DevKitProfileSkill @arguments -SkillName 'fixture-core'
    $sparse = [IO.File]::ReadAllText($path) | ConvertFrom-Json
    Assert-Profile ($sparse.PSObject.Properties.Name.Count -eq 3) 'Adding a missing declaration introduced unrelated properties'
    Assert-Profile (($sparse.future.skills -join ',') -eq 'untouched') 'Nested declaration was modified'
    Assert-Rejected { Add-DevKitProfileSkill @arguments -SkillName 'unknown' } 'not known'
    Assert-Rejected { Remove-DevKitProfileSkill @arguments -SkillName 'unknown' } 'not declared'
    $null = Remove-DevKitProfileSkill @arguments -SkillName 'fixture-core'
    $empty = [IO.File]::ReadAllText($path) | ConvertFrom-Json
    Assert-Profile ($empty.skills -is [array] -and $empty.skills.Count -eq 0) 'Removing the last skill must leave an empty array'
}
finally {
    Remove-Item -LiteralPath $root -Recurse -Force
}
if ($failures.Count) { throw ($failures -join [Environment]::NewLine) }
Write-Host 'PASS: profile mutation regression'
