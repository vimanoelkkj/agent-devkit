# DevKit.Engine.psm1
# PowerShell Engine for agent-devkit

function Get-DevKitSha256 {
    [CmdletBinding(DefaultParameterSetName = "Path")]
    param(
        [Parameter(Mandatory = $true, ParameterSetName = "Path", Position = 0)]
        [string]$Path,

        [Parameter(Mandatory = $true, ParameterSetName = "Content")]
        [string]$Content
    )

    if ($PSCmdlet.ParameterSetName -eq "Content") {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Content)
        $hashBytes = $sha.ComputeHash($bytes)
        return ($hashBytes | ForEach-Object { $_.ToString("x2") }) -join ""
    }

    if (-not (Test-Path -Path $Path -PathType Leaf)) {
        return $null
    }

    $hash = Get-FileHash -Path $Path -Algorithm SHA256
    return $hash.Hash.ToLowerInvariant()
}

if ($IsWindows -or ($env:OS -like "*Windows*")) {
    try {
        if (-not ('DevKitWin32Path' -as [type])) {
            Add-Type -TypeDefinition @"
            using System;
            using System.Text;
            using System.Runtime.InteropServices;
            public static class DevKitWin32Path {
                [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Auto)]
                public static extern uint GetLongPathName(string lpszShortPath, StringBuilder lpszLongPath, uint cchBuffer);

                public static string GetLongPath(string path) {
                    if (string.IsNullOrEmpty(path)) return path;
                    StringBuilder sb = new StringBuilder(1024);
                    uint res = GetLongPathName(path, sb, (uint)sb.Capacity);
                    if (res > sb.Capacity) {
                        sb.Capacity = (int)res;
                        res = GetLongPathName(path, sb, (uint)sb.Capacity);
                    }
                    if (res > 0) {
                        string s = sb.ToString();
                        if (s.StartsWith(@"\\?\")) return s.Substring(4);
                        if (s.StartsWith(@"\??\")) return s.Substring(4);
                        return s;
                    }
                    return path;
                }
            }
"@ -ErrorAction SilentlyContinue
        }
    } catch {}
}

function Resolve-DevKitCanonicalPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    if ([string]::IsNullOrWhiteSpace($Path)) { return $Path }

    $sep = [System.IO.Path]::DirectorySeparatorChar

    if (Test-Path -LiteralPath $Path) {
        if (-not ($IsWindows -or ($env:OS -like "*Windows*"))) {
            $real = try { (& realpath $Path 2>$null).Trim() } catch { $null }
            if ($real) { return $real }
            return (Resolve-Path -LiteralPath $Path).ProviderPath
        } else {
            try {
                if ('DevKitWin32Path' -as [type]) {
                    $long = [DevKitWin32Path]::GetLongPath($Path)
                    if ($long) {
                        return (Resolve-Path -LiteralPath $long).ProviderPath
                    }
                }
            } catch {}
            return (Resolve-Path -LiteralPath $Path).ProviderPath
        }
    }

    $full = [System.IO.Path]::GetFullPath($Path)
    $curr = $full
    $tailParts = [System.Collections.Generic.List[string]]::new()

    while (-not [string]::IsNullOrWhiteSpace($curr) -and -not (Test-Path -LiteralPath $curr)) {
        $parent = Split-Path -Parent $curr
        $leaf = Split-Path -Leaf $curr
        if ($parent -eq $curr -or [string]::IsNullOrWhiteSpace($leaf)) { break }
        $tailParts.Insert(0, $leaf)
        $curr = $parent
    }

    if (-not [string]::IsNullOrWhiteSpace($curr) -and (Test-Path -LiteralPath $curr)) {
        $canonAncestor = Resolve-DevKitCanonicalPath -Path $curr
        if ($tailParts.Count -gt 0) {
            $tail = [string]::Join($sep, $tailParts)
            return (Join-Path $canonAncestor $tail)
        }
        return $canonAncestor
    }

    return $full
}

function Test-DevKitSamePath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$PathA,

        [Parameter(Mandatory = $true)]
        [string]$PathB
    )

    if ($PathA -eq $PathB -or $PathA.TrimEnd('\', '/') -eq $PathB.TrimEnd('\', '/')) { return $true }
    $canonA = (Resolve-DevKitCanonicalPath -Path $PathA).TrimEnd('\', '/')
    $canonB = (Resolve-DevKitCanonicalPath -Path $PathB).TrimEnd('\', '/')
    if ($IsWindows -or ($env:OS -like "*Windows*")) {
        return $canonA.ToLowerInvariant() -eq $canonB.ToLowerInvariant()
    } else {
        return $canonA -eq $canonB
    }
}

function Get-DevKitOriginRepository {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProjectDir
    )

    $url = (& git -C $ProjectDir remote get-url origin 2>$null)
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($url)) {
        throw "Origin must be an exact GitHub HTTPS or SSH repository URL"
    }
    $url = ($url -join "").Trim()
    if ($url -match '^(?:https:\/\/github\.com\/|git@github\.com:)([^/\s]+\/[^/\s]+?)(?:\.git)?$') {
        return $Matches[1].ToLowerInvariant()
    }
    throw "Origin must be an exact GitHub HTTPS or SSH repository URL"
}

function Get-DevKitMachineId {
    [CmdletBinding()]
    param()

    if ($IsWindows -or ($env:OS -like "*Windows*")) {
        $guid = $null
        try {
            $regExe = if ($env:SystemRoot) { Join-Path $env:SystemRoot "System32\reg.exe" } else { "reg.exe" }
            $raw = (& $regExe query "HKLM\SOFTWARE\Microsoft\Cryptography" /v MachineGuid 2>&1) | Out-String
            if ($raw -match 'MachineGuid\s+REG_SZ\s+([a-f0-9-]+)') {
                $guid = $Matches[1]
            }
        } catch {
            throw "Failed to query Windows MachineGuid for checkout state"
        }
        if (-not $guid -or $guid -notmatch '^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$') {
            throw "A valid Windows MachineGuid is required for checkout state"
        }
        return Get-DevKitSha256 -Content $guid.ToLowerInvariant()
    } else {
        if (-not (Test-Path "/etc/machine-id" -PathType Leaf)) {
            throw "A valid Linux machine-id is required for checkout state"
        }
        $raw = [System.IO.File]::ReadAllText("/etc/machine-id", [System.Text.Encoding]::UTF8).Trim()
        if (-not $raw -or $raw -notmatch '^[a-f0-9]{32}$') {
            throw "A valid Linux machine-id is required for checkout state"
        }
        return Get-DevKitSha256 -Content $raw
    }
}

function Get-DevKitFileStamp {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    $resolvedPath = (Resolve-Path $Path).Path

    if (-not ($IsWindows -or ($env:OS -like "*Windows*"))) {
        $statOut = & stat -c "%d %i" $resolvedPath 2>$null
        if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($statOut)) {
            $parts = ($statOut -join "").Trim().Split(" ", [System.StringSplitOptions]::RemoveEmptyEntries)
            if ($parts.Length -eq 2) {
                return [ordered]@{
                    device = $parts[0]
                    inode  = $parts[1]
                }
            }
        }
    }

    try {
        $nodeCmd = Get-Command "node" -ErrorAction SilentlyContinue
        if ($nodeCmd) {
            $script = "const fs = require('fs'); const s = fs.statSync(process.argv[1], { bigint: true }); console.log(s.dev.toString() + ' ' + s.ino.toString());"
            $nodeOut = & node -e $script $resolvedPath 2>$null
            if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($nodeOut)) {
                $parts = ($nodeOut -join "").Trim().Split(" ", [System.StringSplitOptions]::RemoveEmptyEntries)
                if ($parts.Length -eq 2) {
                    return [ordered]@{
                        device = $parts[0]
                        inode  = $parts[1]
                    }
                }
            }
        }
    } catch {}

    throw "Unable to determine filesystem stamp for $Path"
}

function Get-DevKitCheckoutIdentity {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProjectDir
    )

    $dotGit = Join-Path $ProjectDir ".git"
    if (-not (Test-Path $dotGit)) {
        throw "Checkout state requires a Git checkout root"
    }

    $topRaw = $null
    $gitDirRaw = $null
    $commonDirRaw = $null

    $savedEnv = @{}
    $envVars = [System.Environment]::GetEnvironmentVariables()
    foreach ($k in $envVars.Keys) {
        if ($k -like "GIT_*") {
            $savedEnv[$k] = [System.Environment]::GetEnvironmentVariable($k)
            [System.Environment]::SetEnvironmentVariable($k, $null)
        }
    }
    $globalConfig = if ($IsWindows -or ($env:OS -like "*Windows*")) { "NUL" } else { "/dev/null" }
    [System.Environment]::SetEnvironmentVariable("GIT_CONFIG_NOSYSTEM", "1")
    [System.Environment]::SetEnvironmentVariable("GIT_CONFIG_GLOBAL", $globalConfig)

    try {
        $gitOut = (& git -C $ProjectDir -c "core.hooksPath=/dev/null" rev-parse --path-format=absolute --show-toplevel --git-dir --git-common-dir 2>&1)
        if ($LASTEXITCODE -ne 0) {
            throw "Invalid Git checkout identity"
        }
        $lines = @($gitOut | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        if ($lines.Count -ne 3) {
            throw "Invalid Git checkout identity"
        }
        $topRaw = $lines[0].Trim()
        $gitDirRaw = $lines[1].Trim()
        $commonDirRaw = $lines[2].Trim()
    }
    finally {
        [System.Environment]::SetEnvironmentVariable("GIT_CONFIG_NOSYSTEM", $null)
        [System.Environment]::SetEnvironmentVariable("GIT_CONFIG_GLOBAL", $null)
        foreach ($k in $savedEnv.Keys) {
            [System.Environment]::SetEnvironmentVariable($k, $savedEnv[$k])
        }
    }

    $top = Resolve-DevKitCanonicalPath -Path $topRaw
    $gitDir = Resolve-DevKitCanonicalPath -Path $gitDirRaw
    $commonDir = Resolve-DevKitCanonicalPath -Path $commonDirRaw

    if (-not (Test-DevKitSamePath $top $ProjectDir)) {
        throw "Project directory must be the Git checkout root"
    }

    foreach ($dir in @($gitDir, $commonDir) | Select-Object -Unique) {
        foreach ($file in @("config", "config.worktree", "commondir", "gitdir")) {
            $fPath = Join-Path $dir $file
            if (Test-Path $fPath) {
                $item = Get-Item -LiteralPath $fPath -Force
                if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq [System.IO.FileAttributes]::ReparsePoint) {
                    throw "Reparse point detected in Git control directory: $fPath"
                }
            }
        }
    }

    $machine = Get-DevKitMachineId
    $projectStamp = Get-DevKitFileStamp -Path $top
    $gitStamp = Get-DevKitFileStamp -Path $gitDir
    $origin = Get-DevKitOriginRepository -ProjectDir $ProjectDir

    $identity = [ordered]@{
        version    = 1
        machine    = $machine
        projectDir = $top
        gitDir     = $gitDir
        commonDir  = $commonDir
        project    = [ordered]@{
            device = [string]$projectStamp.device
            inode  = [string]$projectStamp.inode
        }
        git        = [ordered]@{
            device = [string]$gitStamp.device
            inode  = [string]$gitStamp.inode
        }
        origin     = $origin
    }

    $json = (($identity | ConvertTo-Json -Depth 5) -replace "\r\n", "`n") + "`n"
    $id = Get-DevKitSha256 -Content $json

    return [PSCustomObject]@{
        Identity = $identity
        Id       = $id
    }
}

function Get-DevKitRelativePath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RelativeDir,

        [Parameter(Mandatory = $true)]
        [string]$FilePath
    )
    $getMethod = [System.IO.Path].GetMethod("GetRelativePath", [type[]]@([string], [string]))
    if ($null -ne $getMethod) {
        return [System.IO.Path]::GetRelativePath($RelativeDir, $FilePath)
    }
    $canonDir = $RelativeDir.TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
    $fromUri = [System.Uri]$canonDir
    $toUri = [System.Uri]$FilePath
    return [System.Uri]::UnescapeDataString($fromUri.MakeRelativeUri($toUri).ToString()).Replace('/', [System.IO.Path]::DirectorySeparatorChar)
}

function Resolve-DevKitComponent {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$SkillName,

        [Parameter(Mandatory = $true)]
        [string]$ProfileName,

        [Parameter(Mandatory = $true)]
        [string]$DevKitRoot
    )

    $profileSkillDir = Join-Path $DevKitRoot "profiles\$ProfileName\skills\$SkillName"
    $coreSkillDir = Join-Path $DevKitRoot "core\skills\$SkillName"

    $sourceType = $null
    $resolvedDir = $null

    if (Test-Path -Path $profileSkillDir -PathType Container) {
        $sourceType = "profile:$ProfileName"
        $resolvedDir = $profileSkillDir
    }
    elseif (Test-Path -Path $coreSkillDir -PathType Container) {
        $sourceType = "core"
        $resolvedDir = $coreSkillDir
    }
    else {
        return $null
    }

    $files = @{}
    $allFiles = Get-ChildItem -Path $resolvedDir -Recurse -File
    $canonDir = (Resolve-DevKitCanonicalPath -Path $resolvedDir).TrimEnd('\', '/')
    foreach ($file in $allFiles) {
        $canonFile = (Resolve-DevKitCanonicalPath -Path $file.FullName)
        $relPath = (Get-DevKitRelativePath -RelativeDir $canonDir -FilePath $canonFile).Replace('\', '/')
        $hash = Get-DevKitSha256 -Path $file.FullName
        $files[$relPath] = @{
            sha256 = $hash
            length = $file.Length
        }
    }

    return @{
        skillName   = $SkillName
        source      = $sourceType
        sourceDir   = $resolvedDir
        files       = $files
    }
}

function Test-DevKitSafeTargetPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProjectDir,

        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$RelativeTarget
    )

    if ([string]::IsNullOrWhiteSpace($RelativeTarget)) {
        throw "Path traversal detected: target path cannot be empty."
    }

    $sep = [System.IO.Path]::DirectorySeparatorChar
    $normRel = $RelativeTarget.Replace('\', '/')

    # Disallow null-bytes, colons (drive letters or NTFS streams), UNC prefixes
    if ($RelativeTarget.Contains("`0") -or $RelativeTarget.Contains(":") -or $normRel.StartsWith("//") -or $RelativeTarget.StartsWith("\\")) {
        throw "Path traversal detected: target '$RelativeTarget' contains invalid characters or prefixes."
    }

    # Disallow rooted / absolute paths
    if ($normRel.StartsWith("/") -or [System.IO.Path]::IsPathRooted($RelativeTarget)) {
        throw "Path traversal detected: target '$RelativeTarget' is rooted or escapes project root '$ProjectDir'."
    }

    # Disallow path navigation segments
    $segments = $normRel.Split('/')
    if ($segments | Where-Object { $_ -eq '..' -or $_ -eq '.' }) {
        throw "Path traversal detected: target '$RelativeTarget' contains invalid navigation segments."
    }

    $canonProject = (Resolve-DevKitCanonicalPath -Path $ProjectDir).TrimEnd('\', '/')
    $canonProjWithSep = $canonProject + $sep

    $cleanRel = $normRel.Replace('/', $sep)
    $combinedRaw = [System.IO.Path]::GetFullPath((Join-Path $canonProject $cleanRel))
    $combined = (Resolve-DevKitCanonicalPath -Path $combinedRaw).TrimEnd('\', '/')

    $inRoot = $combined.Equals($canonProject, [System.StringComparison]::OrdinalIgnoreCase) -or $combined.StartsWith($canonProjWithSep, [System.StringComparison]::OrdinalIgnoreCase)
    if (-not $inRoot) {
        throw "Path traversal detected: target '$RelativeTarget' escapes project root '$ProjectDir'."
    }

    # Canonicalize and verify that any existing ancestor strictly below project root is not a reparse point or escaping link
    $existing = $combined
    while (-not [string]::IsNullOrWhiteSpace($existing) -and -not (Test-Path -LiteralPath $existing)) {
        $parent = Split-Path -Parent $existing
        if ($parent -eq $existing) { break }
        $existing = $parent
    }
    if (-not [string]::IsNullOrWhiteSpace($existing) -and (Test-Path -LiteralPath $existing)) {
        $ancestorCheck = $existing
        while (-not [string]::IsNullOrWhiteSpace($ancestorCheck) -and $ancestorCheck.Length -gt $canonProject.Length) {
            $ancItem = Get-Item -LiteralPath $ancestorCheck -Force -ErrorAction SilentlyContinue
            if ($null -ne $ancItem -and ($ancItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
                throw "Path traversal detected: target '$RelativeTarget' traverses reparse point '$ancestorCheck'."
            }
            $parentAnc = Split-Path -Parent $ancestorCheck
            if ($parentAnc -eq $ancestorCheck) { break }
            $ancestorCheck = $parentAnc
        }
        $canonExisting = (Resolve-DevKitCanonicalPath -Path $existing).TrimEnd('\', '/')
        $existingInRoot = $canonExisting.Equals($canonProject, [System.StringComparison]::OrdinalIgnoreCase) -or $canonExisting.StartsWith($canonProjWithSep, [System.StringComparison]::OrdinalIgnoreCase)
        if (-not $existingInRoot) {
            throw "Path traversal detected: target '$RelativeTarget' resolves outside project root '$ProjectDir' via link or junction."
        }
    }

    return $combined
}

function Resolve-DevKitFileComponent {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Category,

        [Parameter(Mandatory = $true)]
        [string]$Subdir,

        [Parameter(Mandatory = $true)]
        [string]$ItemName,

        [Parameter(Mandatory = $true)]
        [string]$ProfileName,

        [Parameter(Mandatory = $true)]
        [string]$DevKitRoot
    )

    $normItem = $ItemName.Replace('/', [System.IO.Path]::DirectorySeparatorChar).Replace('\', [System.IO.Path]::DirectorySeparatorChar)
    $profilePath = Join-Path $DevKitRoot "profiles\$ProfileName\$Subdir\$normItem"
    $corePath = Join-Path $DevKitRoot "core\$Subdir\$normItem"

    $sourceType = $null
    $resolvedPath = $null

    if (Test-Path -Path $profilePath -PathType Leaf) {
        $sourceType = "profile:$ProfileName"
        $resolvedPath = $profilePath
    }
    elseif (Test-Path -Path $corePath -PathType Leaf) {
        $sourceType = "core"
        $resolvedPath = $corePath
    }
    else {
        return $null
    }

    $hash = Get-DevKitSha256 -Path $resolvedPath
    return @{
        category     = $Category
        name         = $ItemName
        source       = $sourceType
        sourcePath   = $resolvedPath
        sha256       = $hash
    }
}

function Resolve-DevKitHook {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$HookName,

        [Parameter(Mandatory = $true)]
        [string]$ProfileName,

        [Parameter(Mandatory = $true)]
        [string]$DevKitRoot
    )

    $res = Resolve-DevKitFileComponent -Category "hook" -Subdir "hooks" -ItemName $HookName -ProfileName $ProfileName -DevKitRoot $DevKitRoot
    if ($null -eq $res) { return $null }
    return @{
        hookName     = $HookName
        source       = $res.source
        sourcePath   = $res.sourcePath
        sha256       = $res.sha256
    }
}

function Resolve-DevKitInstruction {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$InstructionName,

        [Parameter(Mandatory = $true)]
        [string]$ProfileName,

        [Parameter(Mandatory = $true)]
        [string]$DevKitRoot
    )

    return (Resolve-DevKitFileComponent -Category "instruction" -Subdir "instructions" -ItemName $InstructionName -ProfileName $ProfileName -DevKitRoot $DevKitRoot)
}

function Resolve-DevKitRule {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$RuleName,

        [Parameter(Mandatory = $true)]
        [string]$ProfileName,

        [Parameter(Mandatory = $true)]
        [string]$DevKitRoot
    )

    return (Resolve-DevKitFileComponent -Category "rule" -Subdir "rules" -ItemName $RuleName -ProfileName $ProfileName -DevKitRoot $DevKitRoot)
}

function Resolve-DevKitAgent {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$AgentName,

        [Parameter(Mandatory = $true)]
        [string]$ProfileName,

        [Parameter(Mandatory = $true)]
        [string]$DevKitRoot
    )

    return (Resolve-DevKitFileComponent -Category "agent" -Subdir "agents" -ItemName $AgentName -ProfileName $ProfileName -DevKitRoot $DevKitRoot)
}

function Resolve-DevKitConfig {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ConfigName,

        [Parameter(Mandatory = $true)]
        [string]$ProfileName,

        [Parameter(Mandatory = $true)]
        [string]$DevKitRoot
    )

    return (Resolve-DevKitFileComponent -Category "config" -Subdir "configs" -ItemName $ConfigName -ProfileName $ProfileName -DevKitRoot $DevKitRoot)
}

function Resolve-DevKitOverlay {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$OverlayName,

        [Parameter(Mandatory = $true)]
        [string]$ProfileName,

        [Parameter(Mandatory = $true)]
        [string]$DevKitRoot
    )

    return (Resolve-DevKitFileComponent -Category "overlay" -Subdir "overlays" -ItemName $OverlayName -ProfileName $ProfileName -DevKitRoot $DevKitRoot)
}

function Get-DevKitThirdPartyRegistry {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$DevKitRoot
    )

    $registryPath = Join-Path $DevKitRoot "registry\third-party.json"
    if (Test-Path -Path $registryPath -PathType Leaf) {
        $content = [System.IO.File]::ReadAllText($registryPath, [System.Text.Encoding]::UTF8)
        return $content | ConvertFrom-Json
    }
    return $null
}

function Get-DevKitSkillDescription {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$SkillDir
    )

    $skillMd = Join-Path $SkillDir "SKILL.md"
    if (Test-Path -Path $skillMd -PathType Leaf) {
        $lines = [System.IO.File]::ReadAllLines($skillMd, [System.Text.Encoding]::UTF8)
        $inFrontmatter = $false
        foreach ($line in $lines) {
            $trimmed = $line.Trim()
            if ($trimmed -eq "---") {
                if ($inFrontmatter) { break }
                $inFrontmatter = $true
                continue
            }
            if ($inFrontmatter -and $trimmed -match '^description:\s*(.+)$') {
                return $matches[1].Trim('"', "'")
            }
        }
        foreach ($line in $lines) {
            $trimmed = $line.Trim()
            if ($trimmed -and -not $trimmed.StartsWith("#") -and $trimmed -ne "---") {
                return $trimmed
            }
        }
    }
    return ""
}

function Get-DevKitProfile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProfileName,

        [Parameter(Mandatory = $true)]
        [string]$DevKitRoot
    )

    $profilePath = Join-Path $DevKitRoot "profiles\$ProfileName\profile.json"
    if (-not (Test-Path -Path $profilePath -PathType Leaf)) {
        throw "Profile '$ProfileName' not found at '$profilePath'."
    }

    $content = [System.IO.File]::ReadAllText($profilePath, [System.Text.Encoding]::UTF8)
    return $content | ConvertFrom-Json
}

function Find-DevKitProject {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProfileName,
        [Parameter(Mandatory = $true)]
        [string]$DevKitRoot,
        [string]$HomeDir = $HOME,
        [string[]]$SearchRoots
    )

    $profile = Get-DevKitProfile -ProfileName $ProfileName -DevKitRoot $DevKitRoot
    $discovery = $profile.discovery
    if ($null -eq $discovery -or [string]::IsNullOrWhiteSpace($discovery.githubRepository)) {
        throw "Profile '$ProfileName' has no discovery.githubRepository. Use -ProjectDir or configure discovery."
    }

    $expected = [string]$discovery.githubRepository
    if ($expected -notmatch '^[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+$') {
        throw "Invalid discovery.githubRepository for profile '$ProfileName'."
    }

    $roots = [System.Collections.Generic.List[string]]::new()
    if ($PSBoundParameters.ContainsKey("SearchRoots")) {
        foreach ($root in $SearchRoots) {
            if ([string]::IsNullOrWhiteSpace($root)) {
                throw "SearchRoots cannot contain empty paths."
            }
            $roots.Add($root)
        }
        if ($roots.Count -eq 0) { throw "SearchRoots cannot be empty." }
    }
    else {
        if ([string]::IsNullOrWhiteSpace($HomeDir)) {
            throw "HOME is unavailable; pass -SearchRoots."
        }
        foreach ($relative in @($discovery.homeDirectories)) {
            if ([string]::IsNullOrWhiteSpace($relative) -or
                [System.IO.Path]::IsPathRooted($relative) -or
                $relative -match '[\\/]' -or
                $relative -in @(".", "..")) {
                throw "Invalid homeDirectories entry in profile '$ProfileName'."
            }
            $roots.Add((Join-Path $HomeDir $relative))
        }
        if ($roots.Count -eq 0) {
            throw "Profile '$ProfileName' has no discovery.homeDirectories; pass -SearchRoots."
        }
    }

    if ($null -eq (Get-Command git -ErrorAction SilentlyContinue)) {
        throw "Git is required for -AutoDiscover. No project was modified."
    }

    $found = [System.Collections.Generic.List[string]]::new()
    $visited = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    foreach ($searchRoot in $roots) {
        if (-not (Test-Path -LiteralPath $searchRoot -PathType Container)) { continue }
        $rootDir = (Resolve-Path -LiteralPath $searchRoot).Path
        $candidates = [System.Collections.Generic.List[string]]::new()
        $candidates.Add($rootDir)

        # Bounded search: root itself and its immediate child folders only.
        foreach ($child in @(Get-ChildItem -LiteralPath $rootDir -Directory -ErrorAction Stop)) {
            if (($child.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
            $candidates.Add($child.FullName)
        }

        foreach ($candidate in $candidates) {
            $path = [System.IO.Path]::GetFullPath($candidate).TrimEnd('\', '/')
            if (-not $visited.Add($path)) { continue }
            if (-not (Test-Path -LiteralPath (Join-Path $path ".git"))) { continue }

            $markersPresent = $true
            foreach ($marker in @($discovery.markers)) {
                if ([string]::IsNullOrWhiteSpace($marker) -or
                    [System.IO.Path]::IsPathRooted($marker) -or
                    $marker -match '[\\/]' -or $marker -in @(".", "..")) {
                    throw "Invalid discovery.markers entry in profile '$ProfileName'."
                }
                if (-not (Test-Path -LiteralPath (Join-Path $path $marker) -PathType Leaf)) {
                    $markersPresent = $false
                    break
                }
            }
            if (-not $markersPresent) { continue }

            try {
                $topLevel = & git -C $path rev-parse --show-toplevel 2>$null
                if ($LASTEXITCODE -ne 0 -or -not $topLevel) { continue }
                $repoRoot = [System.IO.Path]::GetFullPath([string](@($topLevel)[0])).TrimEnd('\', '/')
                if (-not [string]::Equals($repoRoot, $path, [System.StringComparison]::OrdinalIgnoreCase)) { continue }

                # Only read local Git configuration; do not run Git hooks or call any network.
                $origin = & git -C $path config --get remote.origin.url 2>$null
                if ($LASTEXITCODE -ne 0 -or -not $origin) { continue }
                $remote = ([string](@($origin)[0])).Trim()
                if ($remote -notmatch '^(?:https://github\.com/|git@github\.com:|ssh://git@github\.com/)([a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+)/?$') {
                    continue
                }
                $repoName = $Matches[1] -replace '\.git$', ''
                if ([string]::Equals($repoName, $expected, [System.StringComparison]::OrdinalIgnoreCase)) {
                    $found.Add($path)
                }
            }
            catch {
                # Never trust an inaccessible or malformed Git directory as a target.
                continue
            }
        }
    }

    if ($found.Count -eq 0) {
        throw "No matching Git checkout of '$expected' found for profile '$ProfileName'. Check HOME search directories or use -SearchRoots / -ProjectDir. No files changed."
    }
    if ($found.Count -gt 1) {
        throw "Ambiguous project discovery for '$expected': $($found -join '; '). Choose one with -ProjectDir. No files changed."
    }

    return $found[0]
}

function Get-DevKitProfileList {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$DevKitRoot
    )

    $profilesDir = Join-Path $DevKitRoot "profiles"
    $results = [System.Collections.Generic.List[psobject]]::new()
    if (-not (Test-Path -Path $profilesDir -PathType Container)) {
        return @()
    }

    $dirs = Get-ChildItem -Path $profilesDir -Directory -ErrorAction SilentlyContinue
    foreach ($d in $dirs) {
        $profileFile = Join-Path $d.FullName "profile.json"
        if (Test-Path -Path $profileFile -PathType Leaf) {
            $content = [System.IO.File]::ReadAllText($profileFile, [System.Text.Encoding]::UTF8)
            $obj = $content | ConvertFrom-Json

            $skillsCount = if ($obj.skills) { $obj.skills.Count } else { 0 }
            $tpSkillsCount = if ($obj.thirdPartySkills) { $obj.thirdPartySkills.Count } else { 0 }
            $hooksCount = if ($obj.hooks) { $obj.hooks.Count } else { 0 }

            $declaredSkills = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            if ($obj.skills) { foreach ($s in $obj.skills) { $declaredSkills.Add($s) | Out-Null } }

            $pSkillsDir = Join-Path $d.FullName "skills"
            $undeclaredCount = 0
            if (Test-Path -Path $pSkillsDir -PathType Container) {
                $pSkillDirs = Get-ChildItem -Path $pSkillsDir -Directory -ErrorAction SilentlyContinue
                foreach ($ps in $pSkillDirs) {
                    if (-not $declaredSkills.Contains($ps.Name)) {
                        $undeclaredCount++
                    }
                }
            }

            $instructionsCount = if ($obj.instructions) { $obj.instructions.Count } else { 0 }
            $rulesCount = if ($obj.rules) { $obj.rules.Count } else { 0 }
            $agentsCount = if ($obj.agents) { $obj.agents.Count } else { 0 }
            $configsCount = if ($obj.configs) { $obj.configs.Count } else { 0 }
            $overlaysCount = if ($obj.overlays) { $obj.overlays.Count } else { 0 }

            $results.Add([PSCustomObject]@{
                Name              = $obj.name
                Version           = $obj.version
                Description       = $obj.description
                SkillsCount       = $skillsCount
                ThirdPartyCount   = $tpSkillsCount
                TotalSkillsCount  = $skillsCount + $tpSkillsCount
                HooksCount        = $hooksCount
                InstructionsCount = $instructionsCount
                RulesCount        = $rulesCount
                AgentsCount       = $agentsCount
                ConfigsCount      = $configsCount
                OverlaysCount     = $overlaysCount
                AvailableCount    = $undeclaredCount
                Path              = $profileFile
            })
        }
    }

    return ,($results.ToArray())
}

function Get-DevKitSkillCatalog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$DevKitRoot
    )

    $skills = [System.Collections.Generic.List[psobject]]::new()

    # Pre-load profiles to know which profiles declare which skills
    $profileList = Get-DevKitProfileList -DevKitRoot $DevKitRoot
    $profileMap = @{}
    foreach ($p in $profileList) {
        $profileObj = Get-DevKitProfile -ProfileName $p.Name -DevKitRoot $DevKitRoot
        $profileMap[$p.Name] = $profileObj
    }

    # 1. Core skills (under core/skills/*)
    $coreSkillsDir = Join-Path $DevKitRoot "core\skills"
    if (Test-Path -Path $coreSkillsDir -PathType Container) {
        $coreDirs = Get-ChildItem -Path $coreSkillsDir -Directory -ErrorAction SilentlyContinue
        foreach ($cd in $coreDirs) {
            $desc = Get-DevKitSkillDescription -SkillDir $cd.FullName
            $usingProfiles = [System.Collections.Generic.List[string]]::new()
            foreach ($pName in $profileMap.Keys) {
                $pObj = $profileMap[$pName]
                if ($pObj.skills -and ($pObj.skills -contains $cd.Name)) {
                    $usingProfiles.Add($pName)
                }
            }

            $skills.Add([PSCustomObject]@{
                Name        = $cd.Name
                Category    = "core"
                Ownership   = "core"
                Source      = "core"
                Policy      = "trusted-core"
                Ref         = $null
                Subpath     = $null
                License     = "internal"
                Description = $desc
                State       = "declared"
                Profile     = $null
                Profiles    = @($usingProfiles)
                Path        = "core/skills/$($cd.Name)"
            })
        }
    }

    # 2. Profile-specific skills (under profiles/*/skills/*)
    $profilesDir = Join-Path $DevKitRoot "profiles"
    if (Test-Path -Path $profilesDir -PathType Container) {
        $pDirs = Get-ChildItem -Path $profilesDir -Directory -ErrorAction SilentlyContinue
        foreach ($pd in $pDirs) {
            $pName = $pd.Name
            $pObj = $profileMap[$pName]
            $pSkillsDir = Join-Path $pd.FullName "skills"
            if (Test-Path -Path $pSkillsDir -PathType Container) {
                $pSkillDirs = Get-ChildItem -Path $pSkillsDir -Directory -ErrorAction SilentlyContinue
                foreach ($psd in $pSkillDirs) {
                    $desc = Get-DevKitSkillDescription -SkillDir $psd.FullName
                    $isDeclared = ($null -ne $pObj -and $null -ne $pObj.skills -and ($pObj.skills -contains $psd.Name))
                    $state = if ($isDeclared) { "declared" } else { "available" }
                    $usingProfiles = if ($isDeclared) { @($pName) } else { @() }

                    $skills.Add([PSCustomObject]@{
                        Name        = $psd.Name
                        Category    = "profile-specific"
                        Ownership   = "profile-specific"
                        Source      = "profile:$pName"
                        Policy      = "profile-owned"
                        Ref         = $null
                        Subpath     = $null
                        License     = "internal"
                        Description = $desc
                        State       = $state
                        Profile     = $pName
                        Profiles    = $usingProfiles
                        Path        = "profiles/$pName/skills/$($psd.Name)"
                    })
                }
            }
        }
    }

    # 3. Third-party skills (from registry/third-party.json)
    $tpReg = Get-DevKitThirdPartyRegistry -DevKitRoot $DevKitRoot
    if ($tpReg -and $tpReg.registry) {
        foreach ($prop in $tpReg.registry.PSObject.Properties) {
            $tpName = $prop.Name
            $tpItem = $prop.Value
            $usingProfiles = [System.Collections.Generic.List[string]]::new()
            foreach ($pName in $profileMap.Keys) {
                $pObj = $profileMap[$pName]
                if ($pObj.thirdPartySkills -and ($pObj.thirdPartySkills -contains $tpName)) {
                    $usingProfiles.Add($pName)
                }
                elseif ($pObj.skills -and ($pObj.skills -contains $tpName)) {
                    $usingProfiles.Add($pName)
                }
            }

            $skills.Add([PSCustomObject]@{
                Name        = $tpName
                Category    = "third-party"
                Ownership   = "third-party"
                Source      = "third-party:github:$($tpItem.repo)@$($tpItem.ref)"
                Policy      = if ($tpItem.policy) { $tpItem.policy } else { "data-only" }
                Ref         = $tpItem.ref
                Subpath     = $tpItem.subpath
                License     = $tpItem.license
                Description = $tpItem.description
                State       = "registered"
                Profile     = $null
                Profiles    = @($usingProfiles)
                Path        = "registry/third-party.json"
            })
        }
    }

    return $skills
}

function Get-DevKitSkillInfo {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$SkillName,

        [Parameter(Mandatory = $true)]
        [string]$DevKitRoot,

        [Parameter(Mandatory = $false)]
        [string]$ProfileName = $null
    )

    $catalog = Get-DevKitSkillCatalog -DevKitRoot $DevKitRoot
    $matches = @($catalog | Where-Object { $_.Name -eq $SkillName })

    if ($matches.Count -eq 0) {
        return $null
    }

    if ($matches.Count -gt 1 -and -not [string]::IsNullOrWhiteSpace($ProfileName)) {
        $exact = $matches | Where-Object { $_.Profile -eq $ProfileName }
        if ($exact) { return $exact }
    }

    return $matches[0]
}

function Get-DevKitProfileTopLevelTokens {
    param(
        [string]$ProfilePath,
        [string]$Content,
        [string[]]$CanonicalNames = @('skills', 'thirdPartySkills')
    )

    $tokens = @([regex]::Matches($Content, '"(?:\\.|[^"\\])*"|[{}\[\],:]|//[^\r\n]*|/\*[\s\S]*?\*/|-?[0-9]+(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?|true|false|null') |
        Where-Object { -not ($_.Value.StartsWith('//') -or $_.Value.StartsWith('/*')) })
    if ($tokens.Count -lt 2 -or $tokens[0].Value -ne '{') {
        throw "Profile '$ProfilePath' must contain a JSON object."
    }

    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $depth = 1
    for ($i = 1; $i -lt $tokens.Count; $i++) {
        $token = $tokens[$i]
        if ($depth -eq 1 -and $token.Value.StartsWith('"') -and ($i + 1) -lt $tokens.Count -and $tokens[$i + 1].Value -eq ':') {
            $key = $token.Value | ConvertFrom-Json
            foreach ($canonical in $CanonicalNames) {
                if ($key -eq $canonical) {
                    if ($key -cne $canonical) {
                        throw "Ambiguous property casing in profile '$ProfilePath': found '$key', expected canonical '$canonical'."
                    }
                    if (-not $seen.Add($canonical)) {
                        throw "Duplicate property '$canonical' in profile '$ProfilePath'."
                    }
                }
            }
        }
        if ($token.Value -eq '{' -or $token.Value -eq '[') { $depth++ }
        if ($token.Value -eq '}' -or $token.Value -eq ']') { $depth-- }
    }

    return $tokens
}

function Get-DevKitProfileSkillList {
    param(
        [string]$ProfilePath,
        [psobject]$ProfileObj,
        [string]$PropertyName
    )

    $list = [System.Collections.Generic.List[string]]::new()
    $prop = $ProfileObj.PSObject.Properties | Where-Object { $_.Name -ceq $PropertyName } | Select-Object -First 1
    if ($null -eq $prop) {
        return ,$list
    }
    if ($prop.Value -isnot [System.Array]) {
        throw "Profile '$ProfilePath' property '$PropertyName' must be a JSON array of strings."
    }
    foreach ($item in $prop.Value) {
        if ($item -isnot [string]) {
            throw "Profile '$ProfilePath' property '$PropertyName' must contain only string values."
        }
        $list.Add($item)
    }
    return ,$list
}

function Set-DevKitProfileSkillDeclaration {
    param(
        [string]$ProfilePath,
        [string]$Content,
        [string]$PropertyName,
        [string[]]$Skills
    )

    $json = ConvertTo-Json -InputObject $Skills -Compress
    # Find the top-level declaration in the validated JSON. Leave unrelated
    # values in their original form, including dates, numbers and deep objects.
    $tokens = Get-DevKitProfileTopLevelTokens -ProfilePath $ProfilePath -Content $Content -CanonicalNames @($PropertyName)

    $depth = 1
    $valueStart = -1
    $updated = $null
    for ($i = 1; $i -lt $tokens.Count; $i++) {
        $token = $tokens[$i]
        if ($depth -eq 1) {
            if ($valueStart -ge 0 -and ($token.Value -eq ',' -or $token.Value -eq '}')) {
                $previous = $tokens[$i - 1]
                $valueEnd = $previous.Index + $previous.Length
                $updated = $Content.Remove($valueStart, $valueEnd - $valueStart).Insert($valueStart, $json)
                $valueStart = -1
            }
            if ($token.Value -eq '}') {
                if ($null -eq $updated) {
                    $separator = if ($i -eq 1 -or $tokens[$i - 1].Value -eq ',') { '' } else { ', ' }
                    $updated = $Content.Insert($token.Index, "$separator""$PropertyName"": $json")
                }
                break
            }
            if ($token.Value.StartsWith('"') -and ($i + 1) -lt $tokens.Count -and $tokens[$i + 1].Value -eq ':') {
                $key = $token.Value | ConvertFrom-Json
                if ($key -ceq $PropertyName) { $valueStart = $tokens[$i + 2].Index }
            }
        }
        if ($token.Value -eq '{' -or $token.Value -eq '[') { $depth++ }
        if ($token.Value -eq '}' -or $token.Value -eq ']') { $depth-- }
    }

    [System.IO.File]::WriteAllText($ProfilePath, $updated, [System.Text.UTF8Encoding]::new($false))
}

function Add-DevKitProfileSkill {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProfileName,

        [Parameter(Mandatory = $true)]
        [string]$SkillName,

        [Parameter(Mandatory = $true)]
        [string]$DevKitRoot
    )

    $profilePath = Join-Path $DevKitRoot "profiles\$ProfileName\profile.json"
    if (-not (Test-Path -Path $profilePath -PathType Leaf)) {
        throw "Profile '$ProfileName' does not exist at '$profilePath'."
    }

    $content = [System.IO.File]::ReadAllText($profilePath, [System.Text.Encoding]::UTF8)
    $null = Get-DevKitProfileTopLevelTokens -ProfilePath $profilePath -Content $content
    $profileObj = $content | ConvertFrom-Json

    $existingSkills = Get-DevKitProfileSkillList -ProfilePath $profilePath -ProfileObj $profileObj -PropertyName "skills"
    $existingTpSkills = Get-DevKitProfileSkillList -ProfilePath $profilePath -ProfileObj $profileObj -PropertyName "thirdPartySkills"

    $catalog = Get-DevKitSkillCatalog -DevKitRoot $DevKitRoot
    $skillMatches = @($catalog | Where-Object { $_.Name -eq $SkillName })

    if ($skillMatches.Count -eq 0) {
        throw "Skill '$SkillName' is not known in DevKit catalog (core, profile-specific, or third-party)."
    }

    $matchedSkill = $skillMatches[0]
    if ($skillMatches.Count -gt 1) {
        $thisProfMatch = $skillMatches | Where-Object { $_.Profile -eq $ProfileName }
        if ($thisProfMatch) {
            $matchedSkill = $thisProfMatch
        }
    }

    if ($matchedSkill.Category -eq "profile-specific" -and $matchedSkill.Profile -ne $ProfileName) {
        throw "Skill '$SkillName' is profile-specific to '$($matchedSkill.Profile)' and cannot be added to '$ProfileName'. To share it, promote it to core."
    }

    $alreadyInSkills = $null -ne ($existingSkills | Where-Object { [string]::Equals($_, $SkillName, [System.StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1)
    $alreadyInTp = $null -ne ($existingTpSkills | Where-Object { [string]::Equals($_, $SkillName, [System.StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1)
    if ($alreadyInSkills -or $alreadyInTp) {
        throw "Skill '$SkillName' is already declared in profile '$ProfileName'."
    }

    if ($matchedSkill.Category -eq "third-party") {
        $targetList = "thirdPartySkills"
        $existingTpSkills.Add($SkillName)
        $declaration = $existingTpSkills
    }
    else {
        $targetList = "skills"
        $existingSkills.Add($SkillName)
        $declaration = $existingSkills
    }

    Set-DevKitProfileSkillDeclaration -ProfilePath $profilePath -Content $content -PropertyName $targetList -Skills $declaration

    return [PSCustomObject]@{
        ProfileName = $ProfileName
        SkillName   = $SkillName
        Category    = $matchedSkill.Category
        Action      = "added"
        TargetList  = $targetList
        Message     = "Skill '$SkillName' added to profile '$ProfileName' ($($matchedSkill.Category))."
    }
}

function Remove-DevKitProfileSkill {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProfileName,

        [Parameter(Mandatory = $true)]
        [string]$SkillName,

        [Parameter(Mandatory = $true)]
        [string]$DevKitRoot
    )

    $profilePath = Join-Path $DevKitRoot "profiles\$ProfileName\profile.json"
    if (-not (Test-Path -Path $profilePath -PathType Leaf)) {
        throw "Profile '$ProfileName' does not exist at '$profilePath'."
    }

    $content = [System.IO.File]::ReadAllText($profilePath, [System.Text.Encoding]::UTF8)
    $null = Get-DevKitProfileTopLevelTokens -ProfilePath $profilePath -Content $content
    $profileObj = $content | ConvertFrom-Json

    $existingSkills = Get-DevKitProfileSkillList -ProfilePath $profilePath -ProfileObj $profileObj -PropertyName "skills"
    $existingTpSkills = Get-DevKitProfileSkillList -ProfilePath $profilePath -ProfileObj $profileObj -PropertyName "thirdPartySkills"

    $removedFrom = $null
    $skillIndex = -1
    for ($i = 0; $i -lt $existingSkills.Count; $i++) {
        if ([string]::Equals($existingSkills[$i], $SkillName, [System.StringComparison]::OrdinalIgnoreCase)) {
            $skillIndex = $i
            break
        }
    }
    if ($skillIndex -ge 0) {
        $existingSkills.RemoveAt($skillIndex)
        $removedFrom = "skills"
    }
    else {
        $tpIndex = -1
        for ($i = 0; $i -lt $existingTpSkills.Count; $i++) {
            if ([string]::Equals($existingTpSkills[$i], $SkillName, [System.StringComparison]::OrdinalIgnoreCase)) {
                $tpIndex = $i
                break
            }
        }
        if ($tpIndex -ge 0) {
            $existingTpSkills.RemoveAt($tpIndex)
            $removedFrom = "thirdPartySkills"
        }
        else {
            throw "Skill '$SkillName' is not declared in profile '$ProfileName'."
        }
    }

    $declaration = if ($removedFrom -eq "skills") { $existingSkills.ToArray() } else { $existingTpSkills.ToArray() }
    Set-DevKitProfileSkillDeclaration -ProfilePath $profilePath -Content $content -PropertyName $removedFrom -Skills @($declaration)

    return [PSCustomObject]@{
        ProfileName = $ProfileName
        SkillName   = $SkillName
        Action      = "removed"
        RemovedFrom = $removedFrom
        Message     = "Removed '$SkillName' from profile '$ProfileName'. Consumer files and lockfile are preserved; a future explicit reconciliation/prune operation may be needed for physical cleanup."
    }
}

function Assert-DevKitImmutableRef {
    param(
        [AllowNull()][string]$Ref,
        [Parameter(Mandatory = $true)][string]$ComponentName
    )

    if ([string]::IsNullOrEmpty($Ref) -or $Ref -cnotmatch '\A[0-9a-fA-F]{40}\z') {
        throw "Invalid immutable ref '$Ref' for third-party component '$ComponentName'. Third-party references must be an exact 40-character hexadecimal Git commit SHA-1."
    }
}

function Resolve-DevKitThirdParty {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ComponentName,

        [Parameter(Mandatory = $true)]
        [string]$DevKitRoot
    )

    $reg = Get-DevKitThirdPartyRegistry -DevKitRoot $DevKitRoot
    if ($null -eq $reg -or $null -eq $reg.registry) {
        return $null
    }

    $entry = $reg.registry.$ComponentName
    if ($null -eq $entry) {
        return $null
    }

    # Validate provider
    if ($entry.type -ne "github") {
        throw "Unsupported provider '$($entry.type)' for third-party component '$ComponentName'. Only 'github' is currently supported."
    }

    # Validate repo format: owner/repo
    if ($entry.repo -notmatch '^[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+$') {
        throw "Invalid repository format '$($entry.repo)' in third-party entry '$ComponentName'."
    }

    # Validate immutable SHA-40 commit reference
    Assert-DevKitImmutableRef -Ref $entry.ref -ComponentName $ComponentName

    # Validate subpath
    if ([string]::IsNullOrWhiteSpace($entry.subpath)) {
        throw "Missing subpath in third-party entry '$ComponentName'."
    }
    if ($entry.subpath -match '^[\\/]' -or $entry.subpath -match '^[a-zA-Z]:' -or $entry.subpath -like '*..*') {
        throw "Path traversal detected in declared subpath '$($entry.subpath)' for third-party entry '$ComponentName'."
    }

    return $entry
}

function Test-DevKitPackageSecurity {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [Parameter(Mandatory = $false)]
        [string]$Policy = "data-only",

        [Parameter(Mandatory = $false)]
        [string[]]$AllowedExtensions = @(".md", ".txt", ".json", ".yaml", ".yml"),

        [Parameter(Mandatory = $false)]
        [string[]]$DisallowedExtensions = @(".exe", ".bat", ".cmd", ".ps1", ".sh", ".js", ".mjs", ".cjs", ".dll", ".so", ".dylib", ".py", ".rb")
    )

    if (-not (Test-Path -Path $Path -PathType Container)) {
        throw "Package path does not exist or is not a directory: $Path"
    }

    $rootItem = Get-Item -LiteralPath $Path -Force
    $isRootReparse = ($rootItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq [System.IO.FileAttributes]::ReparsePoint
    if ($isRootReparse) {
        throw "Symlink or reparse point detected in third-party package: $($rootItem.FullName)"
    }

    $normRoot = (Resolve-Path $Path).Path.TrimEnd('\', '/')
    $allItems = Get-ChildItem -LiteralPath $Path -Recurse -Force

    foreach ($item in $allItems) {
        # Check reparse point / symlink
        $isReparsePoint = ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq [System.IO.FileAttributes]::ReparsePoint
        if ($isReparsePoint) {
            throw "Symlink or reparse point detected in third-party package: $($item.FullName)"
        }

        # Check path traversal: full name must stay strictly inside normRoot
        $itemNorm = $item.FullName
        if (-not $itemNorm.StartsWith($normRoot + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase) -and $itemNorm -ne $normRoot) {
            throw "Path traversal detected outside package root: $itemNorm"
        }

        if (-not $item.PSIsContainer) {
            $ext = [System.IO.Path]::GetExtension($item.Name).ToLowerInvariant()

            # Disallowed check
            if ($null -ne $DisallowedExtensions -and $DisallowedExtensions.Length -gt 0) {
                if ($DisallowedExtensions -contains $ext) {
                    throw "Forbidden file extension '$ext' detected in file '$($item.Name)' under policy '$Policy'."
                }
            }

            # Allowed check if data-only
            if ($Policy -eq "data-only" -and $null -ne $AllowedExtensions -and $AllowedExtensions.Length -gt 0) {
                if (-not ($AllowedExtensions -contains $ext)) {
                    throw "File extension '$ext' in '$($item.Name)' is not permitted under policy '$Policy'."
                }
            }
        }
    }
}

function Remove-DevKitFetchDirectories {
    param([string[]]$Paths)

    function Remove-FetchTree([System.IO.FileSystemInfo]$Item) {
        # Delete a reparse point itself without following it into another tree.
        if ($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            $Item.Delete()
        }
        elseif ($Item -is [System.IO.DirectoryInfo]) {
            foreach ($child in $Item.EnumerateFileSystemInfos()) {
                Remove-FetchTree $child
            }
            if ($Item.Attributes -band [System.IO.FileAttributes]::ReadOnly) {
                $Item.Attributes = $Item.Attributes -band (-bnot [System.IO.FileAttributes]::ReadOnly)
            }
            $Item.Delete()
        }
        else {
            Remove-Item -LiteralPath $Item.FullName -Force -ErrorAction Stop
        }
    }

    $tempRoot = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath()).TrimEnd('\', '/')
    foreach ($path in $Paths) {
        try {
            $fullPath = [System.IO.Path]::GetFullPath($path)
            if (-not (Test-DevKitSamePath ([System.IO.Path]::GetDirectoryName($fullPath)) $tempRoot) -or
                [System.IO.Path]::GetFileName($fullPath) -notmatch '^devkit-tp-git-[a-f0-9]{32}$') {
                throw "Refusing to remove an unrecognized fetch directory: '$path'."
            }
            $item = Get-Item -LiteralPath $fullPath -Force -ErrorAction SilentlyContinue
            if ($null -ne $item) { Remove-FetchTree $item }
        }
        catch {
            Write-Warning "Failed to clean up DevKit fetch directory '$path': $_" -WarningAction Continue
        }
    }
}

function Fetch-DevKitThirdParty {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ComponentName,

        [Parameter(Mandatory = $true)]
        [psobject]$RegistryEntry,

        [Parameter(Mandatory = $false)]
        [string]$MockDir = $null
    )

    $repo = $RegistryEntry.repo
    $ref = $RegistryEntry.ref
    $subpath = $RegistryEntry.subpath
    $policy = if ($RegistryEntry.policy) { $RegistryEntry.policy } else { "data-only" }
    $allowed = if ($RegistryEntry.allowedExtensions) { @($RegistryEntry.allowedExtensions) } else { @(".md", ".txt", ".json", ".yaml", ".yml") }
    $disallowed = if ($RegistryEntry.disallowedExtensions) { @($RegistryEntry.disallowedExtensions) } else { @(".exe", ".bat", ".cmd", ".ps1", ".sh", ".js", ".mjs", ".cjs", ".dll", ".so", ".dylib", ".py", ".rb") }

    # Defense in depth: reject mutable/invalid refs before checking git or creating temp directories.
    Assert-DevKitImmutableRef -Ref $ref -ComponentName $ComponentName
    $expectedCommitSha = $ref.ToLowerInvariant()

    $gitCmd = Get-Command "git" -ErrorAction SilentlyContinue
    if ($null -eq $gitCmd) {
        $gitCmd = Get-Command "git.exe" -ErrorAction SilentlyContinue
    }
    if ($null -eq $gitCmd) {
        throw "git is required for third-party component acquisition, but was not found in PATH."
    }

    $tempBase = Join-Path ([System.IO.Path]::GetTempPath()) "devkit-tp-git-$([Guid]::NewGuid().ToString('N'))"
    $tempBase = (New-Item -ItemType Directory -Path $tempBase -ErrorAction Stop).FullName
    $handedOff = $false

    try {
        $resolvedCommitSha = $expectedCommitSha

        if (-not [string]::IsNullOrWhiteSpace($MockDir)) {
            if (-not (Test-Path $MockDir -PathType Container)) {
                throw "Specified mock directory not found: $MockDir"
            }
            Copy-Item -Path "$MockDir\*" -Destination $tempBase -Recurse -Force -ErrorAction Stop
        }
        else {
            $remoteUrl = "https://github.com/$repo.git"
            $prevEap = $ErrorActionPreference
            $ErrorActionPreference = "Continue"

            try {
                # 1. Initialize temporary isolated repository
                $initOut = (& $gitCmd.Source -c "core.hooksPath=" init $tempBase 2>&1) | Out-String
                if ($LASTEXITCODE -ne 0) {
                    throw "Failed to initialize git sandbox for '$ComponentName': $initOut"
                }

                # 2. Add remote
                $remoteOut = (& $gitCmd.Source -c "core.hooksPath=" -C $tempBase remote add origin $remoteUrl 2>&1) | Out-String
                if ($LASTEXITCODE -ne 0) {
                    throw "Failed to configure git remote for '$ComponentName': $remoteOut"
                }

                # 3. Fetch exact shallow commit without running hooks or mutable tag fallbacks
                $fetchOut = (& $gitCmd.Source -c "core.hooksPath=" -C $tempBase fetch --depth 1 origin $expectedCommitSha 2>&1) | Out-String
                if ($LASTEXITCODE -ne 0) {
                    throw "Failed to fetch ref '$ref' from '$remoteUrl' for '$ComponentName': $fetchOut"
                }

                # 4. Ensure fetched object is a commit (reject tags/trees/blobs)
                $typeOut = (& $gitCmd.Source -c "core.hooksPath=" -C $tempBase cat-file -t $expectedCommitSha 2>&1) | Out-String
                $objectType = $typeOut.Trim()
                if ($LASTEXITCODE -ne 0 -or $objectType -cne "commit") {
                    throw "Fetched object for '$ComponentName' at ref '$ref' is not a commit (type='$objectType')."
                }

                # 5. Checkout detached HEAD without running hooks
                $checkoutOut = (& $gitCmd.Source -c "core.hooksPath=" -c "advice.detachedHead=false" -C $tempBase checkout --force $expectedCommitSha 2>&1) | Out-String
                if ($LASTEXITCODE -ne 0) {
                    throw "Failed to checkout ref '$ref' for '$ComponentName': $checkoutOut"
                }

                # 6. Mandatory validation: git rev-parse HEAD must match requested SHA-40 exactly
                $headOut = (& $gitCmd.Source -c "core.hooksPath=" -C $tempBase rev-parse HEAD 2>&1) | Out-String
                if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($headOut)) {
                    throw "Failed to resolve HEAD commit SHA for '$ComponentName': $headOut"
                }
                $resolvedCommitSha = $headOut.Trim().ToLowerInvariant()
                if ($resolvedCommitSha -cne $expectedCommitSha) {
                    throw "Commit SHA verification failed for '$ComponentName': expected '$expectedCommitSha', resolved '$resolvedCommitSha'"
                }
            }
            finally {
                $ErrorActionPreference = $prevEap
            }
        }

        # 6. Validate subpath
        $normSubpath = $subpath.Replace('/', [System.IO.Path]::DirectorySeparatorChar).Replace('\', [System.IO.Path]::DirectorySeparatorChar).TrimStart([System.IO.Path]::DirectorySeparatorChar)
        $targetSubpathDir = Join-Path $tempBase $normSubpath

        if (-not (Test-Path $targetSubpathDir -PathType Container)) {
            throw "Subpath '$subpath' does not exist in repository '$repo' at ref '$ref'."
        }

        # 7. Anti-traversal check: verify resolved path starts with tempBase root
        $resolvedRepoRoot = (Resolve-Path $tempBase).Path.TrimEnd('\', '/')
        $resolvedSubpath = (Resolve-Path $targetSubpathDir).Path
        if (-not $resolvedSubpath.StartsWith($resolvedRepoRoot + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase) -and $resolvedSubpath -ne $resolvedRepoRoot) {
            throw "Path traversal detected in subpath '$subpath' escaping repository root."
        }

        # 8. Test package security (symlinks/reparse points, allowed/disallowed extensions, policy)
        Test-DevKitPackageSecurity -Path $resolvedSubpath -Policy $policy -AllowedExtensions $allowed -DisallowedExtensions $disallowed

        # 9. Compute SHA-256 for all approved files
        $files = @{}
        $subpathFiles = Get-ChildItem -Path $resolvedSubpath -Recurse -File
        $canonSubpath = (Resolve-DevKitCanonicalPath -Path $resolvedSubpath).TrimEnd('\', '/')

        foreach ($file in $subpathFiles) {
            $canonFile = (Resolve-DevKitCanonicalPath -Path $file.FullName)
            $relPath = (Get-DevKitRelativePath -RelativeDir $canonSubpath -FilePath $canonFile).Replace('\', '/')
            $hash = Get-DevKitSha256 -Path $file.FullName
            $files[$relPath] = @{
                sha256     = $hash
                length     = $file.Length
                sourcePath = $file.FullName
            }
        }

        $handedOff = $true
        return @{
            skillName     = $ComponentName
            source        = "third-party:github:$repo@$resolvedCommitSha"
            repo          = $repo
            ref           = $resolvedCommitSha
            subpath       = $subpath
            policy        = $policy
            license       = $RegistryEntry.license
            sourceDir     = $resolvedSubpath
            tempBase      = $tempBase
            files         = $files
            isThirdParty  = $true
        }
    }
    finally {
        if (-not $handedOff) { Remove-DevKitFetchDirectories -Paths @($tempBase) }
    }
}

function Get-DevKitManifest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProjectDir
    )

    $jsonPath = Join-Path $ProjectDir "agent-devkit.json"
    if (Test-Path -Path $jsonPath -PathType Leaf) {
        $content = [System.IO.File]::ReadAllText($jsonPath, [System.Text.Encoding]::UTF8)
        return $content | ConvertFrom-Json
    }
    return $null
}

function New-DevKitManifestFromProfile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProfileName,

        [Parameter(Mandatory = $true)]
        [string]$DevKitRoot
    )

    $profileObj = Get-DevKitProfile -ProfileName $ProfileName -DevKitRoot $DevKitRoot

    return [PSCustomObject]@{
        profile          = $ProfileName
        skills           = if ($profileObj.skills) { @($profileObj.skills) } else { @() }
        thirdPartySkills = if ($profileObj.thirdPartySkills) { @($profileObj.thirdPartySkills) } else { @() }
        hooks            = if ($profileObj.hooks) { @($profileObj.hooks) } else { @() }
        instructions     = if ($profileObj.instructions) { @($profileObj.instructions) } else { @() }
        rules            = if ($profileObj.rules) { @($profileObj.rules) } else { @() }
        agents           = if ($profileObj.agents) { @($profileObj.agents) } else { @() }
        configs          = if ($profileObj.configs) { @($profileObj.configs) } else { @() }
        overlays         = if ($profileObj.overlays) { @($profileObj.overlays) } else { @() }
        targets          = $profileObj.targets
    }
}

function Get-DevKitLockPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProjectDir,

        [Parameter(Mandatory = $false)]
        [string]$ProfileName = $null,

        [Parameter(Mandatory = $false)]
        [string]$StateDir = $null,

        [Parameter(Mandatory = $false)]
        [string]$DevKitRoot = $null,

        [Parameter(Mandatory = $false)]
        [string]$StateScope = $null
    )

    if (-not [string]::IsNullOrWhiteSpace($StateScope)) {
        if ($StateScope -ne "checkout") {
            throw "Unsupported state scope"
        }
        if ([string]::IsNullOrWhiteSpace($ProfileName)) {
            throw "Checkout state requires -Profile"
        }
        if ([string]::IsNullOrWhiteSpace($DevKitRoot)) {
            throw "Checkout state requires DevKitRoot"
        }

        $localManifest = Join-Path $ProjectDir "agent-devkit.json"
        $localLock = Join-Path $ProjectDir "agent-devkit.lock"
        if ((Test-Path -Path $localManifest -PathType Leaf) -or (Test-Path -Path $localLock -PathType Leaf)) {
            throw "Checkout state forbids consumer manifest and lock; migrate them explicitly first"
        }

        $profileObj = Get-DevKitProfile -ProfileName $ProfileName -DevKitRoot $DevKitRoot
        if ($null -eq $profileObj -or $null -eq $profileObj.discovery -or [string]::IsNullOrWhiteSpace($profileObj.discovery.githubRepository)) {
            throw "Checkout state requires an exclusive profile Git origin"
        }
        $origin = Get-DevKitOriginRepository -ProjectDir $ProjectDir
        if ($origin -ne $profileObj.discovery.githubRepository.ToLowerInvariant()) {
            throw "Project origin does not match exclusive profile repository"
        }
        if ($profileObj.discovery.markers) {
            foreach ($marker in $profileObj.discovery.markers) {
                if (-not (Test-Path (Join-Path $ProjectDir $marker))) {
                    throw "Missing project marker: $marker"
                }
            }
        }

        $checkout = Get-DevKitCheckoutIdentity -ProjectDir $ProjectDir
        $stateBase = Join-Path $DevKitRoot "state\$ProfileName\checkouts\$($checkout.Id)"
        return (Join-Path $stateBase "agent-devkit.lock")
    }

    if (-not [string]::IsNullOrWhiteSpace($StateDir)) {
        return (Join-Path $StateDir "agent-devkit.lock")
    }

    $projectManifest = Join-Path $ProjectDir "agent-devkit.json"
    if (Test-Path -Path $projectManifest -PathType Leaf) {
        return (Join-Path $ProjectDir "agent-devkit.lock")
    }

    if (-not [string]::IsNullOrWhiteSpace($ProfileName) -and -not [string]::IsNullOrWhiteSpace($DevKitRoot)) {
        $stateBase = Join-Path $DevKitRoot "state\$ProfileName"
        return (Join-Path $stateBase "agent-devkit.lock")
    }

    return (Join-Path $ProjectDir "agent-devkit.lock")
}

function Get-DevKitLock {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProjectDir,

        [Parameter(Mandatory = $false)]
        [string]$ProfileName = $null,

        [Parameter(Mandatory = $false)]
        [string]$StateDir = $null,

        [Parameter(Mandatory = $false)]
        [string]$DevKitRoot = $null,

        [Parameter(Mandatory = $false)]
        [string]$StateScope = $null
    )

    $lockPath = Get-DevKitLockPath -ProjectDir $ProjectDir -ProfileName $ProfileName -StateDir $StateDir -DevKitRoot $DevKitRoot -StateScope $StateScope
    if (Test-Path -Path $lockPath -PathType Leaf) {
        $content = [System.IO.File]::ReadAllText($lockPath, [System.Text.Encoding]::UTF8)
        $lock = $content | ConvertFrom-Json

        if ($StateScope -eq "checkout") {
            $checkout = Get-DevKitCheckoutIdentity -ProjectDir $ProjectDir
            if ($null -eq $lock -or $null -eq $lock.checkoutState) {
                throw "Checkout state binding mismatch (foreign, missing or incompatible ownership)"
            }

            $cs = $lock.checkoutState
            $id = $checkout.Identity
            $mismatch = $false
            if ($cs.version -ne $id.version -or
                $cs.machine -ne $id.machine -or
                $cs.origin -ne $id.origin -or
                $cs.profile -ne $ProfileName) {
                $mismatch = $true
            }
            if (-not (Test-DevKitSamePath $cs.projectDir $id.projectDir)) { $mismatch = $true }
            if (-not (Test-DevKitSamePath $cs.gitDir $id.gitDir)) { $mismatch = $true }
            if (-not (Test-DevKitSamePath $cs.commonDir $id.commonDir)) { $mismatch = $true }
            if ([string]$cs.project.device -ne [string]$id.project.device -or [string]$cs.project.inode -ne [string]$id.project.inode) { $mismatch = $true }
            if ([string]$cs.git.device -ne [string]$id.git.device -or [string]$cs.git.inode -ne [string]$id.git.inode) { $mismatch = $true }

            if ($mismatch) {
                throw "Checkout state binding mismatch (foreign, missing or incompatible ownership)"
            }
        }
        else {
            if ($null -ne $lock -and ($lock.PSObject.Properties.Match("checkoutState").Count -gt 0 -and $null -ne $lock.checkoutState)) {
                throw "Checkout state binding mismatch (foreign, missing or incompatible ownership)"
            }
        }

        return $lock
    }
    return $null
}

function ConvertTo-DevKitCanonicalJson {
    [CmdletBinding()]
    param([AllowNull()][object]$Value)

    function ConvertTo-Sorted([object]$v) {
        if ($null -eq $v) { return $null }
        if ($v -is [System.Management.Automation.PSCustomObject]) {
            $names = [string[]]@($v.PSObject.Properties.Name)
            [array]::Sort($names, [System.StringComparer]::Ordinal)
            $sorted = [ordered]@{}
            foreach ($name in $names) { $sorted[$name] = ConvertTo-Sorted $v.$name }
            return $sorted
        }
        if ($v -is [System.Collections.IEnumerable] -and $v -isnot [string]) {
            return , @(foreach ($item in $v) { ConvertTo-Sorted $item })
        }
        return $v
    }

    return (ConvertTo-Sorted $Value) | ConvertTo-Json -Depth 100 -Compress
}

function Save-DevKitLock {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProjectDir,

        [Parameter(Mandatory = $true)]
        [psobject]$LockObject,

        [Parameter(Mandatory = $false)]
        [string]$ProfileName = $null,

        [Parameter(Mandatory = $false)]
        [string]$StateDir = $null,

        [Parameter(Mandatory = $false)]
        [string]$DevKitRoot = $null,

        [Parameter(Mandatory = $false)]
        [string]$StateScope = $null
    )

    $lockPath = Get-DevKitLockPath -ProjectDir $ProjectDir -ProfileName $ProfileName -StateDir $StateDir -DevKitRoot $DevKitRoot -StateScope $StateScope
    $lockDir = Split-Path -Parent $lockPath
    if (-not (Test-Path $lockDir)) {
        New-Item -ItemType Directory -Path $lockDir -Force | Out-Null
    }

    if ($StateScope -eq "checkout") {
        $checkout = Get-DevKitCheckoutIdentity -ProjectDir $ProjectDir
        $binding = [ordered]@{
            version    = $checkout.Identity.version
            machine    = $checkout.Identity.machine
            projectDir = $checkout.Identity.projectDir
            gitDir     = $checkout.Identity.gitDir
            commonDir  = $checkout.Identity.commonDir
            project    = [ordered]@{
                device = $checkout.Identity.project.device
                inode  = $checkout.Identity.project.inode
            }
            git        = [ordered]@{
                device = $checkout.Identity.git.device
                inode  = $checkout.Identity.git.inode
            }
            origin     = $checkout.Identity.origin
            profile    = $ProfileName
        }
        if ($LockObject.PSObject.Properties.Match("checkoutState").Count -eq 0) {
            $LockObject | Add-Member -NotePropertyName "checkoutState" -NotePropertyValue $binding
        } else {
            $LockObject.checkoutState = $binding
        }
    }

    $json = (($LockObject | ConvertTo-Json -Depth 100) -replace "\r\n", "`n") + "`n"
    # generatedAt only changes with a real change in managed state: a lock with the same
    # content (ignoring generatedAt and key order) is left untouched, byte for byte.
    if (Test-Path -Path $lockPath -PathType Leaf) {
        $previous = [System.IO.File]::ReadAllText($lockPath, [System.Text.Encoding]::UTF8)
        try {
            $oldLock = $previous | ConvertFrom-Json
            $newLock = $json | ConvertFrom-Json
            foreach ($l in @($oldLock, $newLock)) { $l.PSObject.Properties.Remove("generatedAt") }
            $oldCanonical = ConvertTo-DevKitCanonicalJson -Value $oldLock
            if ($oldCanonical -ceq (ConvertTo-DevKitCanonicalJson -Value $newLock)) { return }
        }
        catch { }  # unreadable previous lock: fall through and rewrite it
    }
    [System.IO.File]::WriteAllText($lockPath, $json, [System.Text.UTF8Encoding]::new($false))
}

function Get-DevKitSingleFileState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Type,

        [Parameter(Mandatory = $true)]
        [string]$Component,

        [Parameter(Mandatory = $true)]
        [string]$File,

        [Parameter(Mandatory = $true)]
        [string]$TargetDisplay,

        [Parameter(Mandatory = $true)]
        [string]$TargetPath,

        [Parameter(Mandatory = $false)]
        [string]$Source = $null,

        [Parameter(Mandatory = $false)]
        [string]$SourcePath = $null,

        [Parameter(Mandatory = $false)]
        [string]$SourceHash = $null,

        [Parameter(Mandatory = $false)]
        [string]$LockHash = $null
    )

    $targetExists = Test-Path -Path $TargetPath -PathType Leaf
    $targetHash = if ($targetExists) { Get-DevKitSha256 -Path $TargetPath } else { $null }

    $status = "unknown"
    $description = ""

    if (-not $targetExists) {
        $status = "missing"
        $description = "$Type does not exist in target"
    }
    elseif ($null -eq $LockHash) {
        if ($targetHash -eq $SourceHash) {
            $status = "synced"
            $description = "$Type matches source exactly"
        }
        else {
            $status = "modified"
            $description = "Local target $Type differs from source (unlocked)"
        }
    }
    else {
        $targetMatchesLock = ($targetHash -eq $LockHash)
        $sourceMatchesLock = ($SourceHash -eq $LockHash)

        if ($targetMatchesLock -and $sourceMatchesLock) {
            $status = "synced"
            $description = "$Type matches lock and source exactly"
        }
        elseif ($targetMatchesLock -and (-not $sourceMatchesLock)) {
            $status = "update_available"
            $description = "Upstream $Type updated; target is cleanly at lock version"
        }
        elseif ((-not $targetMatchesLock) -and $sourceMatchesLock) {
            $status = "modified"
            $description = "Local target $Type modified; source unchanged"
        }
        else {
            $status = "conflict"
            $description = "Both local target and source differ from lock"
        }
    }

    return [PSCustomObject]@{
        Type         = $Type
        Component    = $Component
        Skill        = $Component
        File         = $File
        Target       = $TargetDisplay
        TargetPath   = $TargetPath
        Source       = $Source
        SourcePath   = $SourcePath
        Status       = $status
        SourceHash   = $SourceHash
        LockHash     = $LockHash
        TargetHash   = $targetHash
        Description  = $description
        IsThirdParty = $false
        TempBase     = $null
    }
}

function Test-DevKitProjectState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProjectDir,

        [Parameter(Mandatory = $true)]
        [psobject]$Manifest,

        [Parameter(Mandatory = $false)]
        [psobject]$Lock,

        [Parameter(Mandatory = $true)]
        [string]$DevKitRoot,

        [Parameter(Mandatory = $false)]
        [switch]$Offline
    )

    $fetchDirectories = [System.Collections.Generic.List[string]]::new()
    try {
        $state = Get-DevKitProjectState @PSBoundParameters -FetchDirectories $fetchDirectories
        # Direct callers historically own the source directories in returned rows.
        foreach ($item in $state) {
            if ($item.TempBase) { [void]$fetchDirectories.Remove($item.TempBase) }
        }
        return $state
    }
    finally {
        Remove-DevKitFetchDirectories -Paths $fetchDirectories
    }
}

function Test-DevKitThirdPartyLockProvenance {
    param(
        [Parameter(Mandatory = $true)]
        [string]$SkillName,

        [AllowNull()]
        [psobject]$LockSkill,

        [Parameter(Mandatory = $true)]
        [psobject]$RegistryEntry,

        [bool]$LockInvalid = $false
    )

    if ($LockInvalid) {
        return [PSCustomObject]@{
            Status      = "insufficient_evidence"
            Description = "Lockfile is invalid JSON; cannot verify third-party skill '$SkillName'"
        }
    }
    if ($null -eq $LockSkill) {
        return [PSCustomObject]@{
            Status      = "insufficient_evidence"
            Description = "No lock entry for third-party skill '$SkillName'; cannot determine expected state"
        }
    }

    $expectedRepo = [string]$RegistryEntry.repo
    $expectedRef = [string]$RegistryEntry.ref
    $expectedSubpath = ([string]$RegistryEntry.subpath).Replace('\', '/')
    $expectedPolicy = if ($RegistryEntry.policy) { [string]$RegistryEntry.policy } else { "data-only" }

    $missingProv = [System.Collections.Generic.List[string]]::new()
    if ([string]::IsNullOrWhiteSpace([string]$LockSkill.repo)) { $missingProv.Add("repo") }
    if ([string]::IsNullOrWhiteSpace([string]$LockSkill.ref)) { $missingProv.Add("ref") }
    if ([string]::IsNullOrWhiteSpace([string]$LockSkill.subpath)) { $missingProv.Add("subpath") }
    if ([string]::IsNullOrWhiteSpace([string]$LockSkill.policy)) { $missingProv.Add("policy") }

    if ($missingProv.Count -gt 0) {
        return [PSCustomObject]@{
            Status      = "insufficient_evidence"
            Description = "Lock entry for '$SkillName' is missing provenance metadata ($($missingProv -join ', '))"
        }
    }

    $lockRepo = [string]$LockSkill.repo
    $lockRef = [string]$LockSkill.ref
    $lockSubpath = ([string]$LockSkill.subpath).Replace('\', '/')
    $lockPolicy = [string]$LockSkill.policy

    $mismatches = [System.Collections.Generic.List[string]]::new()
    if (-not [string]::Equals($lockRepo, $expectedRepo, [System.StringComparison]::Ordinal)) {
        $mismatches.Add("repo (lock='$lockRepo', registry='$expectedRepo')")
    }
    if (-not ($lockRef -cmatch '\A[0-9a-fA-F]{40}\z') -or -not [string]::Equals($lockRef, $expectedRef, [System.StringComparison]::OrdinalIgnoreCase)) {
        $mismatches.Add("ref (lock='$lockRef', registry='$expectedRef')")
    }
    if (-not [string]::Equals($lockSubpath, $expectedSubpath, [System.StringComparison]::Ordinal)) {
        $mismatches.Add("subpath (lock='$lockSubpath', registry='$expectedSubpath')")
    }
    if (-not [string]::Equals($lockPolicy, $expectedPolicy, [System.StringComparison]::Ordinal)) {
        $mismatches.Add("policy (lock='$lockPolicy', registry='$expectedPolicy')")
    }

    if ($mismatches.Count -gt 0) {
        return [PSCustomObject]@{
            Status      = "provenance_mismatch"
            Description = "Provenance mismatch for '$SkillName' between lock and registry: $($mismatches -join '; ')"
        }
    }

    if ($null -eq $LockSkill.files -or $LockSkill.files -isnot [psobject] -or @($LockSkill.files.PSObject.Properties).Count -eq 0) {
        return [PSCustomObject]@{
            Status      = "insufficient_evidence"
            Description = "Lock entry for '$SkillName' has no file hashes"
        }
    }

    foreach ($prop in $LockSkill.files.PSObject.Properties) {
        $entryHash = if ($null -ne $prop.Value) { [string]$prop.Value.sha256 } else { "" }
        if ([string]::IsNullOrEmpty($entryHash) -or $entryHash -cnotmatch '\A[0-9a-fA-F]{64}\z') {
            return [PSCustomObject]@{
                Status      = "insufficient_evidence"
                Description = "Lock entry for '$SkillName' has a missing or invalid SHA-256 hash for one or more files"
            }
        }
    }

    return [PSCustomObject]@{
        Status      = "ok"
        Description = ""
    }
}

function Get-DevKitProjectState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProjectDir,

        [Parameter(Mandatory = $true)]
        [psobject]$Manifest,

        [Parameter(Mandatory = $false)]
        [psobject]$Lock,

        [Parameter(Mandatory = $true)]
        [string]$DevKitRoot,

        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[string]]$FetchDirectories,

        [Parameter(Mandatory = $false)]
        [switch]$Offline,

        [Parameter(Mandatory = $false)]
        [bool]$LockInvalid = $false
    )

    $results = [System.Collections.Generic.List[psobject]]::new()
    $profile = $Manifest.profile

    $skillTargets = [System.Collections.Generic.List[string]]::new()
    $hookTargets = [System.Collections.Generic.List[string]]::new()

    if ($null -ne $Manifest.targets) {
        if ($null -ne $Manifest.targets.skills) {
            foreach ($t in $Manifest.targets.skills) { $skillTargets.Add($t) }
        }
        if ($Manifest.targets.hooks) {
            foreach ($t in $Manifest.targets.hooks) { $hookTargets.Add($t) }
        }
        if ($Manifest.targets -is [System.Array]) {
            foreach ($t in $Manifest.targets) {
                if ($t -like "*hook*") {
                    $hookTargets.Add($t)
                } else {
                    $skillTargets.Add($t)
                }
            }
        }
    }

    if ($skillTargets.Count -eq 0) {
        $skillTargets.Add(".agents/skills")
        $skillTargets.Add(".claude/skills")
    }
    if ($hookTargets.Count -eq 0) {
        $hookTargets.Add(".claude/hooks")
    }

    # Extract requested skills
    $requestedSkills = [System.Collections.Generic.List[string]]::new()
    if ($Manifest.skills) {
        foreach ($s in $Manifest.skills) {
            if (-not $requestedSkills.Contains($s)) { $requestedSkills.Add($s) }
        }
    }
    if ($Manifest.components) {
        if ($Manifest.components.core) {
            foreach ($s in $Manifest.components.core) {
                if (-not $requestedSkills.Contains($s)) { $requestedSkills.Add($s) }
            }
        }
        if ($Manifest.components.profile) {
            foreach ($s in $Manifest.components.profile) {
                if (-not $requestedSkills.Contains($s)) { $requestedSkills.Add($s) }
            }
        }
        if ($Manifest.components.skills) {
            foreach ($s in $Manifest.components.skills) {
                if (-not $requestedSkills.Contains($s)) { $requestedSkills.Add($s) }
            }
        }
    }
    if ($Manifest.thirdPartySkills) {
        foreach ($s in $Manifest.thirdPartySkills) {
            if (-not $requestedSkills.Contains($s)) { $requestedSkills.Add($s) }
        }
    }
    if ($Manifest.thirdParty) {
        foreach ($s in $Manifest.thirdParty) {
            if (-not $requestedSkills.Contains($s)) { $requestedSkills.Add($s) }
        }
    }

    # Extract requested hooks
    $requestedHooks = [System.Collections.Generic.List[string]]::new()
    if ($Manifest.hooks) {
        foreach ($h in $Manifest.hooks) {
            if (-not $requestedHooks.Contains($h)) { $requestedHooks.Add($h) }
        }
    }
    if ($Manifest.components) {
        if ($Manifest.components.hooks) {
            foreach ($h in $Manifest.components.hooks) {
                if (-not $requestedHooks.Contains($h)) { $requestedHooks.Add($h) }
            }
        }
    }

    # Extract requested instructions
    $requestedInstructions = [System.Collections.Generic.List[string]]::new()
    if ($Manifest.instructions) {
        foreach ($i in $Manifest.instructions) {
            if (-not $requestedInstructions.Contains($i)) { $requestedInstructions.Add($i) }
        }
    }

    # Extract requested rules
    $requestedRules = [System.Collections.Generic.List[string]]::new()
    if ($Manifest.rules) {
        foreach ($r in $Manifest.rules) {
            if (-not $requestedRules.Contains($r)) { $requestedRules.Add($r) }
        }
    }

    # Extract requested agents
    $requestedAgents = [System.Collections.Generic.List[string]]::new()
    if ($Manifest.agents) {
        foreach ($a in $Manifest.agents) {
            if (-not $requestedAgents.Contains($a)) { $requestedAgents.Add($a) }
        }
    }

    # Extract requested configs
    $requestedConfigs = [System.Collections.Generic.List[object]]::new()
    if ($Manifest.configs) {
        foreach ($c in $Manifest.configs) {
            $requestedConfigs.Add($c)
        }
    }

    # Extract requested overlays
    $requestedOverlays = [System.Collections.Generic.List[object]]::new()
    if ($Manifest.overlays) {
        foreach ($o in $Manifest.overlays) {
            $requestedOverlays.Add($o)
        }
    }

    # Extract requested hooks
    $requestedHooks = [System.Collections.Generic.List[string]]::new()
    if ($Manifest.hooks) {
        foreach ($h in $Manifest.hooks) {
            if (-not $requestedHooks.Contains($h)) { $requestedHooks.Add($h) }
        }
    }
    if ($Manifest.components) {
        if ($Manifest.components.hooks) {
            foreach ($h in $Manifest.components.hooks) {
                if (-not $requestedHooks.Contains($h)) { $requestedHooks.Add($h) }
            }
        }
    }

    # 1. Process Skills (Core, Profile, and Third-Party)
    foreach ($skillName in $requestedSkills) {
        $resolved = Resolve-DevKitComponent -SkillName $skillName -ProfileName $profile -DevKitRoot $DevKitRoot
        $isThirdParty = $false

        if ($null -eq $resolved) {
            # Check third-party registry
            $tpEntry = Resolve-DevKitThirdParty -ComponentName $skillName -DevKitRoot $DevKitRoot
            if ($null -ne $tpEntry) {
                $isThirdParty = $true
                $lockSkill = $null
                if ($null -ne $Lock -and $null -ne $Lock.skills) {
                    $exactLockProp = $Lock.skills.PSObject.Properties | Where-Object { $_.Name -ceq $skillName } | Select-Object -First 1
                    if ($null -ne $exactLockProp) {
                        $lockSkill = $exactLockProp.Value
                    }
                }

                $provCheck = Test-DevKitThirdPartyLockProvenance -SkillName $skillName -LockSkill $lockSkill -RegistryEntry $tpEntry -LockInvalid $LockInvalid

                if ($Offline) {
                    if ($provCheck.Status -ne "ok") {
                        $results.Add([PSCustomObject]@{
                            Type         = "skill"
                            Component    = $skillName
                            Skill        = $skillName
                            File         = "*"
                            Target       = "*"
                            TargetPath   = $null
                            Source       = "third-party:github:$($tpEntry.repo)@$($tpEntry.ref)"
                            SourcePath   = $null
                            Status       = $provCheck.Status
                            SourceHash   = $null
                            LockHash     = $null
                            TargetHash   = $null
                            Description  = "$($provCheck.Description) (remote verification not executed)"
                            IsThirdParty = $true
                            Repo         = $tpEntry.repo
                            Ref          = $tpEntry.ref
                            Subpath      = $tpEntry.subpath
                            Policy       = if ($tpEntry.policy) { $tpEntry.policy } else { "data-only" }
                            License      = $tpEntry.license
                            TempBase     = $null
                        })
                        continue
                    }

                    $files = @{}
                    foreach ($prop in $lockSkill.files.PSObject.Properties) {
                        $files[$prop.Name] = @{
                            sha256 = [string]$prop.Value.sha256
                        }
                    }

                    $resolved = @{
                        skillName    = $skillName
                        source       = $lockSkill.source
                        repo         = $lockSkill.repo
                        ref          = $lockSkill.ref
                        subpath      = $lockSkill.subpath
                        policy       = $lockSkill.policy
                        license      = $lockSkill.license
                        files        = $files
                        sourceDir    = $null
                        tempBase     = $null
                        isThirdParty = $true
                    }
                }
                else {
                    # Only reuse lock when complete provenance matches current registry and all target files exist safely
                    $needFetch = ($provCheck.Status -ne "ok")
                    if (-not $needFetch) {
                        foreach ($targetBase in $skillTargets) {
                            $null = Test-DevKitSafeTargetPath -ProjectDir $ProjectDir -RelativeTarget $targetBase
                            $null = Test-DevKitSafeTargetPath -ProjectDir $ProjectDir -RelativeTarget "$targetBase/$skillName"
                            foreach ($prop in $lockSkill.files.PSObject.Properties) {
                                $targetFile = Test-DevKitSafeTargetPath -ProjectDir $ProjectDir -RelativeTarget "$targetBase/$skillName/$($prop.Name)"
                                if (-not (Test-Path -LiteralPath $targetFile -PathType Leaf)) {
                                    $needFetch = $true
                                    break
                                }
                            }
                            if ($needFetch) { break }
                        }
                    }

                    if ($needFetch) {
                        $resolved = Fetch-DevKitThirdParty -ComponentName $skillName -RegistryEntry $tpEntry
                        $FetchDirectories.Add($resolved.tempBase)
                    }
                    else {
                        $files = @{}
                        foreach ($prop in $lockSkill.files.PSObject.Properties) {
                            $files[$prop.Name] = @{
                                sha256 = $prop.Value.sha256
                            }
                        }
                        $resolved = @{
                            skillName    = $skillName
                            source       = $lockSkill.source
                            repo         = $lockSkill.repo
                            ref          = $lockSkill.ref
                            subpath      = $lockSkill.subpath
                            policy       = $lockSkill.policy
                            license      = $lockSkill.license
                            files        = $files
                            sourceDir    = $null
                            tempBase     = $null
                            isThirdParty = $true
                        }
                    }
                }
            }
        }

        if ($null -eq $resolved) {
            $results.Add([PSCustomObject]@{
                Type         = "skill"
                Component    = $skillName
                Skill        = $skillName
                File         = "*"
                Target       = "*"
                TargetPath   = $null
                Source       = $null
                SourcePath   = $null
                Status       = "unresolved"
                SourceHash   = $null
                LockHash     = $null
                TargetHash   = $null
                Description  = "Skill not found in DevKit core, profile $profile, or third-party registry"
                IsThirdParty = $false
                TempBase     = $null
            })
            continue
        }

        # Check in lock
        $lockSkill = $null
        if ($null -ne $Lock -and $null -ne $Lock.skills) {
            $lockSkill = $Lock.skills.$skillName
        }

        foreach ($targetBase in $skillTargets) {
            $null = Test-DevKitSafeTargetPath -ProjectDir $ProjectDir -RelativeTarget $targetBase
            $null = Test-DevKitSafeTargetPath -ProjectDir $ProjectDir -RelativeTarget "$targetBase/$skillName"

            foreach ($relFile in $resolved.files.Keys) {
                $sourceHash = $resolved.files[$relFile].sha256
                $relTarget = "$targetBase/$skillName/$relFile"
                $targetFile = Test-DevKitSafeTargetPath -ProjectDir $ProjectDir -RelativeTarget $relTarget
                $lockHash = $null

                if ($null -ne $lockSkill -and $null -ne $lockSkill.files) {
                    $lockFileEntry = $lockSkill.files.$relFile
                    if ($null -ne $lockFileEntry) {
                        $lockHash = $lockFileEntry.sha256
                    }
                }

                $targetExists = Test-Path -Path $targetFile -PathType Leaf
                $targetHash = if ($targetExists) { Get-DevKitSha256 -Path $targetFile } else { $null }

                $status = "unknown"
                $description = ""

                if (-not $targetExists) {
                    $status = "missing"
                    $description = if ($Offline -and $resolved.isThirdParty) { "File does not exist in target (offline; remote verification not executed)" } else { "File does not exist in target" }
                }
                elseif ($null -eq $lockHash) {
                    if ($targetHash -eq $sourceHash) {
                        $status = "synced"
                        $description = "File matches source exactly"
                    }
                    else {
                        $status = "modified"
                        $description = "Local target file differs from source (unlocked)"
                    }
                }
                else {
                    $targetMatchesLock = ($targetHash -eq $lockHash)
                    $sourceMatchesLock = ($sourceHash -eq $lockHash)

                    if ($targetMatchesLock -and $sourceMatchesLock) {
                        $status = "synced"
                        $description = if ($Offline -and $resolved.isThirdParty) {
                            "Local integrity verified against lock (remote verification not executed)"
                        } else {
                            "File matches lock and source exactly"
                        }
                    }
                    elseif ($targetMatchesLock -and (-not $sourceMatchesLock)) {
                        $status = "update_available"
                        $description = "Upstream source updated; target is cleanly at lock version"
                    }
                    elseif ((-not $targetMatchesLock) -and $sourceMatchesLock) {
                        $status = "modified"
                        $description = if ($Offline -and $resolved.isThirdParty) {
                            "Local target file modified relative to lock (offline; remote verification not executed)"
                        } else {
                            "Local target file modified; source unchanged"
                        }
                    }
                    else {
                        $status = "conflict"
                        $description = "Both local target and source differ from lock"
                    }
                }

                $targetDisplay = Join-Path $targetBase (Join-Path $skillName $relFile).Replace('\', '/')
                $sourcePath = if ($resolved.sourceDir) { Join-Path $resolved.sourceDir $relFile.Replace('/', '\') } else { $null }

                $results.Add([PSCustomObject]@{
                    Type         = "skill"
                    Component    = $skillName
                    Skill        = $skillName
                    File         = $relFile
                    Target       = $targetDisplay
                    TargetPath   = $targetFile
                    Source       = $resolved.source
                    SourcePath   = $sourcePath
                    Status       = $status
                    SourceHash   = $sourceHash
                    LockHash     = $lockHash
                    TargetHash   = $targetHash
                    Description  = $description
                    IsThirdParty = [bool]$resolved.isThirdParty
                    Repo         = $resolved.repo
                    Ref          = $resolved.ref
                    Subpath      = $resolved.subpath
                    Policy       = $resolved.policy
                    License      = $resolved.license
                    TempBase     = $resolved.tempBase
                })
            }
        }
    }

    # 2. Process Hooks
    foreach ($hookName in $requestedHooks) {
        $resolved = Resolve-DevKitHook -HookName $hookName -ProfileName $profile -DevKitRoot $DevKitRoot
        if ($null -eq $resolved) {
            $results.Add([PSCustomObject]@{
                Type         = "hook"
                Component    = $hookName
                Skill        = $hookName
                File         = $hookName
                Target       = "*"
                TargetPath   = $null
                Source       = $null
                SourcePath   = $null
                Status       = "unresolved"
                SourceHash   = $null
                LockHash     = $null
                TargetHash   = $null
                Description  = "Hook not found in DevKit core or profile $profile"
                IsThirdParty = $false
                TempBase     = $null
            })
            continue
        }

        $lockHash = if ($null -ne $Lock -and $null -ne $Lock.hooks -and $null -ne $Lock.hooks.$hookName) { $Lock.hooks.$hookName.sha256 } else { $null }

        foreach ($targetBase in $hookTargets) {
            $relTarget = Join-Path $targetBase $hookName
            $targetFile = Test-DevKitSafeTargetPath -ProjectDir $ProjectDir -RelativeTarget $relTarget
            $targetDisplay = $relTarget.Replace('\', '/')

            $results.Add((Get-DevKitSingleFileState -Type "hook" `
                -Component $hookName `
                -File $hookName `
                -TargetDisplay $targetDisplay `
                -TargetPath $targetFile `
                -Source $resolved.source `
                -SourcePath $resolved.sourcePath `
                -SourceHash $resolved.sha256 `
                -LockHash $lockHash))
        }
    }

    # 3. Process Instructions
    foreach ($instName in $requestedInstructions) {
        $resolved = Resolve-DevKitInstruction -InstructionName $instName -ProfileName $profile -DevKitRoot $DevKitRoot
        if ($null -eq $resolved) {
            $results.Add([PSCustomObject]@{
                Type         = "instruction"
                Component    = $instName
                Skill        = $instName
                File         = $instName
                Target       = "*"
                TargetPath   = $null
                Source       = $null
                SourcePath   = $null
                Status       = "unresolved"
                SourceHash   = $null
                LockHash     = $null
                TargetHash   = $null
                Description  = "Instruction not found in DevKit profile $profile or core"
                IsThirdParty = $false
                TempBase     = $null
            })
            continue
        }

        $targetFile = Test-DevKitSafeTargetPath -ProjectDir $ProjectDir -RelativeTarget $instName
        $targetDisplay = $instName.Replace('\', '/')
        $lockHash = if ($null -ne $Lock -and $null -ne $Lock.instructions -and $null -ne $Lock.instructions.$instName) { $Lock.instructions.$instName.sha256 } else { $null }

        $results.Add((Get-DevKitSingleFileState -Type "instruction" `
            -Component $instName `
            -File $instName `
            -TargetDisplay $targetDisplay `
            -TargetPath $targetFile `
            -Source $resolved.source `
            -SourcePath $resolved.sourcePath `
            -SourceHash $resolved.sha256 `
            -LockHash $lockHash))
    }

    # 4. Process Rules
    foreach ($ruleName in $requestedRules) {
        $resolved = Resolve-DevKitRule -RuleName $ruleName -ProfileName $profile -DevKitRoot $DevKitRoot
        if ($null -eq $resolved) {
            $results.Add([PSCustomObject]@{
                Type         = "rule"
                Component    = $ruleName
                Skill        = $ruleName
                File         = $ruleName
                Target       = "*"
                TargetPath   = $null
                Source       = $null
                SourcePath   = $null
                Status       = "unresolved"
                SourceHash   = $null
                LockHash     = $null
                TargetHash   = $null
                Description  = "Rule not found in DevKit profile $profile or core"
                IsThirdParty = $false
                TempBase     = $null
            })
            continue
        }

        $normRule = $ruleName.Replace('/', [System.IO.Path]::DirectorySeparatorChar).Replace('\', [System.IO.Path]::DirectorySeparatorChar)
        $relTarget = Join-Path ".claude\rules" $normRule
        $targetFile = Test-DevKitSafeTargetPath -ProjectDir $ProjectDir -RelativeTarget $relTarget
        $targetDisplay = $relTarget.Replace('\', '/')
        $lockHash = if ($null -ne $Lock -and $null -ne $Lock.rules -and $null -ne $Lock.rules.$ruleName) { $Lock.rules.$ruleName.sha256 } else { $null }

        $results.Add((Get-DevKitSingleFileState -Type "rule" `
            -Component $ruleName `
            -File $ruleName `
            -TargetDisplay $targetDisplay `
            -TargetPath $targetFile `
            -Source $resolved.source `
            -SourcePath $resolved.sourcePath `
            -SourceHash $resolved.sha256 `
            -LockHash $lockHash))
    }

    # 5. Process Agents
    foreach ($agentName in $requestedAgents) {
        $resolved = Resolve-DevKitAgent -AgentName $agentName -ProfileName $profile -DevKitRoot $DevKitRoot
        if ($null -eq $resolved) {
            $results.Add([PSCustomObject]@{
                Type         = "agent"
                Component    = $agentName
                Skill        = $agentName
                File         = $agentName
                Target       = "*"
                TargetPath   = $null
                Source       = $null
                SourcePath   = $null
                Status       = "unresolved"
                SourceHash   = $null
                LockHash     = $null
                TargetHash   = $null
                Description  = "Agent not found in DevKit profile $profile or core"
                IsThirdParty = $false
                TempBase     = $null
            })
            continue
        }

        $normAgent = $agentName.Replace('/', [System.IO.Path]::DirectorySeparatorChar).Replace('\', [System.IO.Path]::DirectorySeparatorChar)
        $relTarget = Join-Path ".claude\agents" $normAgent
        $targetFile = Test-DevKitSafeTargetPath -ProjectDir $ProjectDir -RelativeTarget $relTarget
        $targetDisplay = $relTarget.Replace('\', '/')
        $lockHash = if ($null -ne $Lock -and $null -ne $Lock.agents -and $null -ne $Lock.agents.$agentName) { $Lock.agents.$agentName.sha256 } else { $null }

        $results.Add((Get-DevKitSingleFileState -Type "agent" `
            -Component $agentName `
            -File $agentName `
            -TargetDisplay $targetDisplay `
            -TargetPath $targetFile `
            -Source $resolved.source `
            -SourcePath $resolved.sourcePath `
            -SourceHash $resolved.sha256 `
            -LockHash $lockHash))
    }

    # 6. Process Configs
    foreach ($cfg in $requestedConfigs) {
        $cfgName = if ($cfg -is [string]) { $cfg } else { $cfg.source }
        $cfgTarget = if ($cfg -is [string]) {
            if ($cfg -eq "settings.json") { ".claude\settings.json" } else { Join-Path ".claude" $cfg }
        } else {
            $cfg.target
        }

        $resolved = Resolve-DevKitConfig -ConfigName $cfgName -ProfileName $profile -DevKitRoot $DevKitRoot
        if ($null -eq $resolved) {
            $results.Add([PSCustomObject]@{
                Type         = "config"
                Component    = $cfgName
                Skill        = $cfgName
                File         = $cfgName
                Target       = "*"
                TargetPath   = $null
                Source       = $null
                SourcePath   = $null
                Status       = "unresolved"
                SourceHash   = $null
                LockHash     = $null
                TargetHash   = $null
                Description  = "Config not found in DevKit profile $profile or core"
                IsThirdParty = $false
                TempBase     = $null
            })
            continue
        }

        $targetFile = Test-DevKitSafeTargetPath -ProjectDir $ProjectDir -RelativeTarget $cfgTarget
        $targetDisplay = $cfgTarget.Replace('\', '/')
        $lockHash = if ($null -ne $Lock -and $null -ne $Lock.configs -and $null -ne $Lock.configs.$cfgName) { $Lock.configs.$cfgName.sha256 } else { $null }

        $results.Add((Get-DevKitSingleFileState -Type "config" `
            -Component $cfgName `
            -File $cfgName `
            -TargetDisplay $targetDisplay `
            -TargetPath $targetFile `
            -Source $resolved.source `
            -SourcePath $resolved.sourcePath `
            -SourceHash $resolved.sha256 `
            -LockHash $lockHash))
    }

    # 7. Process Overlays
    foreach ($ov in $requestedOverlays) {
        $ovName = if ($ov -is [string]) { $ov } else { $ov.source }
        $ovTarget = if ($ov -is [string]) { $ov } else { $ov.target }

        $resolved = Resolve-DevKitOverlay -OverlayName $ovName -ProfileName $profile -DevKitRoot $DevKitRoot
        if ($null -eq $resolved) {
            $results.Add([PSCustomObject]@{
                Type         = "overlay"
                Component    = $ovName
                Skill        = $ovName
                File         = $ovName
                Target       = "*"
                TargetPath   = $null
                Source       = $null
                SourcePath   = $null
                Status       = "unresolved"
                SourceHash   = $null
                LockHash     = $null
                TargetHash   = $null
                Description  = "Overlay not found in DevKit profile $profile or core"
                IsThirdParty = $false
                TempBase     = $null
            })
            continue
        }

        $targetFile = Test-DevKitSafeTargetPath -ProjectDir $ProjectDir -RelativeTarget $ovTarget
        $targetDisplay = $ovTarget.Replace('\', '/')
        $lockHash = if ($null -ne $Lock -and $null -ne $Lock.overlays -and $null -ne $Lock.overlays.$ovName) { $Lock.overlays.$ovName.sha256 } else { $null }

        $results.Add((Get-DevKitSingleFileState -Type "overlay" `
            -Component $ovName `
            -File $ovName `
            -TargetDisplay $targetDisplay `
            -TargetPath $targetFile `
            -Source $resolved.source `
            -SourcePath $resolved.sourcePath `
            -SourceHash $resolved.sha256 `
            -LockHash $lockHash))
    }

    return $results
}

function Set-DevKitGitExclude {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProjectDir,

        [Parameter(Mandatory = $false)]
        [string[]]$ExcludePaths = @(),

        [Parameter(Mandatory = $false)]
        [switch]$Remove
    )

    $gitDir = $null
    $dotGit = Join-Path $ProjectDir ".git"
    if (Test-Path $dotGit -PathType Container) {
        $gitDir = $dotGit
    } elseif (Test-Path $dotGit -PathType Leaf) {
        $gitContent = Get-Content $dotGit -Raw -ErrorAction SilentlyContinue
        if ($gitContent -match 'gitdir:\s*(.+)') {
            $rawPath = $matches[1].Trim()
            if ([System.IO.Path]::IsPathRooted($rawPath)) {
                $gitDir = $rawPath
            } else {
                $gitDir = [System.IO.Path]::GetFullPath((Join-Path $ProjectDir $rawPath))
            }
        }
    }

    if (-not $gitDir -or -not (Test-Path $gitDir)) {
        return [PSCustomObject]@{
            Updated = $false
            Reason  = "NoGitRepository"
            File    = $null
            Entries = @()
        }
    }

    $infoDir = Join-Path $gitDir "info"
    if (-not (Test-Path $infoDir -PathType Container)) {
        New-Item -ItemType Directory -Path $infoDir -Force | Out-Null
    }
    $excludeFile = Join-Path $infoDir "exclude"

    $startMarker = "# BEGIN AGENT-DEVKIT MANAGED EXCLUDES"
    $endMarker = "# END AGENT-DEVKIT MANAGED EXCLUDES"

    $existingContent = ""
    if (Test-Path $excludeFile -PathType Leaf) {
        $existingContent = [System.IO.File]::ReadAllText($excludeFile, [System.Text.Encoding]::UTF8)
    }

    $pattern = [regex]::Escape($startMarker) + '[\s\S]*?' + [regex]::Escape($endMarker)
    $hasBlock = [regex]::IsMatch($existingContent, $pattern)
    $cleanContent = ""
    if ($hasBlock) {
        $cleanContent = [regex]::Replace($existingContent, $pattern, "").TrimEnd()
    } else {
        $cleanContent = $existingContent.TrimEnd()
    }

    if ($Remove) {
        $finalText = if ([string]::IsNullOrWhiteSpace($cleanContent)) { "" } else { $cleanContent + "`n" }
        if ($existingContent -ne $finalText) {
            [System.IO.File]::WriteAllText($excludeFile, $finalText, [System.Text.Encoding]::UTF8)
        }
        return [PSCustomObject]@{
            Updated = $true
            Removed = $true
            File    = $excludeFile
            Entries = @()
        }
    }

    $normalized = @()
    foreach ($p in $ExcludePaths) {
        if ([string]::IsNullOrWhiteSpace($p)) { continue }
        $entry = $p.Trim().Replace('\', '/')
        if (-not $normalized.Contains($entry)) {
            $normalized += $entry
        }
    }
    $sortedEntries = $normalized | Sort-Object

    $managedBlockLines = @(
        $startMarker
        "# Generated by agent-devkit. Do not edit this block manually."
    )
    $managedBlockLines += $sortedEntries
    $managedBlockLines += $endMarker
    $managedBlock = ($managedBlockLines -join "`n")

    $newContent = if ([string]::IsNullOrWhiteSpace($cleanContent)) {
        $managedBlock + "`n"
    } else {
        $cleanContent + "`n`n" + $managedBlock + "`n"
    }

    if ($existingContent -ne $newContent) {
        [System.IO.File]::WriteAllText($excludeFile, $newContent, [System.Text.Encoding]::UTF8)
    }

    return [PSCustomObject]@{
        Updated = $true
        Removed = $false
        File    = $excludeFile
        Entries = $sortedEntries
    }
}

function Get-DevKitProfileExcludePaths {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)]
        [psobject]$Manifest = $null,

        [Parameter(Mandatory = $false)]
        [string]$ProfileName = $null,

        [Parameter(Mandatory = $true)]
        [string]$DevKitRoot,

        [Parameter(Mandatory = $false)]
        [string[]]$AdditionalPaths = @()
    )

    if ($null -eq $Manifest -and -not [string]::IsNullOrWhiteSpace($ProfileName)) {
        $Manifest = New-DevKitManifestFromProfile -ProfileName $ProfileName -DevKitRoot $DevKitRoot
    }

    $paths = [System.Collections.Generic.List[string]]::new()

    if ($Manifest.instructions) {
        foreach ($inst in $Manifest.instructions) {
            $name = if ($inst -is [string]) { $inst } else { $inst.target }
            if ($name -and -not $paths.Contains($name)) { $paths.Add($name.Replace('\', '/')) }
        }
    }

    $hasSkills = ($Manifest.skills -and $Manifest.skills.Count -gt 0) -or ($Manifest.thirdPartySkills -and $Manifest.thirdPartySkills.Count -gt 0)
    if ($hasSkills) {
        if (-not $paths.Contains(".agents/")) { $paths.Add(".agents/") }
        if (-not $paths.Contains(".claude/")) { $paths.Add(".claude/") }
    }

    $hasClaude = ($Manifest.hooks -and $Manifest.hooks.Count -gt 0) -or
                 ($Manifest.rules -and $Manifest.rules.Count -gt 0) -or
                 ($Manifest.agents -and $Manifest.agents.Count -gt 0) -or
                 ($Manifest.configs -and $Manifest.configs.Count -gt 0)
    if ($hasClaude -and -not $paths.Contains(".claude/")) {
        $paths.Add(".claude/")
    }

    if ($Manifest.overlays) {
        foreach ($ov in $Manifest.overlays) {
            $target = if ($ov -is [string]) { $ov } else { $ov.target }
            if ($target -and -not $paths.Contains($target)) {
                $paths.Add($target.Replace('\', '/'))
            }
        }
    }

    $profName = if ($Manifest.profile) { $Manifest.profile.Split('@')[0] } else { $ProfileName }
    if ($profName -eq "rp-doces") {
        $knownLocal = @(
            ".mcp.json",
            ".graphifyignore",
            "graphify-out/",
            ".codex/",
            ".qoder/"
        )
        foreach ($kl in $knownLocal) {
            if (-not $paths.Contains($kl)) {
                $paths.Add($kl)
            }
        }
    }

    foreach ($ap in $AdditionalPaths) {
        if ($ap -and -not $paths.Contains($ap)) {
            $paths.Add($ap.Replace('\', '/'))
        }
    }

    return $paths.ToArray()
}

function Invoke-DevKitSync {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProjectDir,

        [Parameter(Mandatory = $false)]
        [string]$Profile = $null,

        [Parameter(Mandatory = $false)]
        [string]$StateDir = $null,

        [Parameter(Mandatory = $false)]
        [switch]$DryRun,

        [Parameter(Mandatory = $false)]
        [switch]$Offline,

        [Parameter(Mandatory = $false)]
        [switch]$NoGitExclude,

        [Parameter(Mandatory = $false)]
        [psobject]$Manifest = $null,

        [Parameter(Mandatory = $true)]
        [string]$DevKitRoot,

        [Parameter(Mandatory = $false)]
        [string]$StateScope = $null
    )

    if ($Offline -and -not $DryRun) {
        throw "-Offline requires -DryRun for sync."
    }

    if ($StateScope) {
        if ($StateScope -ne "checkout") {
            throw "Unsupported state scope"
        }
        if (-not $Profile) {
            throw "Checkout state requires -Profile"
        }
    }

    if ($null -eq $Manifest) {
        if (-not [string]::IsNullOrWhiteSpace($Profile)) {
            $Manifest = New-DevKitManifestFromProfile -ProfileName $Profile -DevKitRoot $DevKitRoot
        } else {
            $Manifest = Get-DevKitManifest -ProjectDir $ProjectDir
        }
    }
    if ($null -eq $Manifest) {
        throw "Manifest agent-devkit.json not found in $ProjectDir and no -Profile specified."
    }

    $activeProfile = if (-not [string]::IsNullOrWhiteSpace($Profile)) { $Profile } else { $Manifest.profile }
    $lockInvalid = $false
    try {
        $lock = Get-DevKitLock -ProjectDir $ProjectDir -ProfileName $activeProfile -StateDir $StateDir -DevKitRoot $DevKitRoot -StateScope $StateScope
    }
    catch {
        if ($Offline -and $_.Exception.Message -notlike "*Checkout state binding mismatch*") {
            $lock = $null
            $lockInvalid = $true
        }
        else {
            throw
        }
    }
    $fetchDirectories = [System.Collections.Generic.List[string]]::new()

    $syncedCount = 0
    $materializedCount = 0
    $blockedCount = 0
    $missingCount = 0
    $incompleteCount = 0

    $newLockSkills = @{}
    $newLockHooks = @{}
    $newLockInstructions = @{}
    $newLockRules = @{}
    $newLockAgents = @{}
    $newLockConfigs = @{}
    $newLockOverlays = @{}
    $guardFile = $null
    $guardStream = $null
    $guardAcquired = $false

    $writePlan = [System.Collections.Generic.List[psobject]]::new()
    $plannedTargets = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    try {
        $state = Get-DevKitProjectState -ProjectDir $ProjectDir -Manifest $Manifest -Lock $lock -DevKitRoot $DevKitRoot -FetchDirectories $fetchDirectories -Offline:$Offline -LockInvalid:$lockInvalid
        foreach ($item in $state) {
            switch ($item.Type) {
                "hook" {
                    if (-not $newLockHooks.ContainsKey($item.Component)) {
                        $newLockHooks[$item.Component] = @{
                            source = $item.Source
                            sha256 = $item.SourceHash
                        }
                    }
                }
                "instruction" {
                    if (-not $newLockInstructions.ContainsKey($item.Component)) {
                        $newLockInstructions[$item.Component] = @{
                            source = $item.Source
                            sha256 = $item.SourceHash
                        }
                    }
                }
                "rule" {
                    if (-not $newLockRules.ContainsKey($item.Component)) {
                        $newLockRules[$item.Component] = @{
                            source = $item.Source
                            sha256 = $item.SourceHash
                        }
                    }
                }
                "agent" {
                    if (-not $newLockAgents.ContainsKey($item.Component)) {
                        $newLockAgents[$item.Component] = @{
                            source = $item.Source
                            sha256 = $item.SourceHash
                        }
                    }
                }
                "config" {
                    if (-not $newLockConfigs.ContainsKey($item.Component)) {
                        $newLockConfigs[$item.Component] = @{
                            source = $item.Source
                            sha256 = $item.SourceHash
                        }
                    }
                }
                "overlay" {
                    if (-not $newLockOverlays.ContainsKey($item.Component)) {
                        $newLockOverlays[$item.Component] = @{
                            source = $item.Source
                            sha256 = $item.SourceHash
                        }
                    }
                }
                "skill" {
                    $skillName = $item.Skill
                    if (-not $newLockSkills.ContainsKey($skillName)) {
                        $skillEntry = @{
                            source  = $item.Source
                            version = "1.0.0"
                            files   = @{}
                        }
                        if ($item.IsThirdParty) {
                            $skillEntry["repo"] = $item.Repo
                            $skillEntry["ref"] = $item.Ref
                            $skillEntry["subpath"] = $item.Subpath
                            $skillEntry["policy"] = $item.Policy
                            $skillEntry["license"] = $item.License
                        }
                        $newLockSkills[$skillName] = $skillEntry
                    }

                    if ($null -ne $item.File -and $item.File -ne "*") {
                        $newLockSkills[$skillName].files[$item.File] = @{
                            sha256 = $item.SourceHash
                        }
                    }
                }
            }

            switch ($item.Status) {
                "synced" {
                    $syncedCount++
                }
                "missing" {
                    $missingCount++
                    if (-not $DryRun) {
                        if ([string]::IsNullOrWhiteSpace($item.TargetPath) -or [string]::IsNullOrWhiteSpace($item.SourcePath)) {
                            $blockedCount++
                            $incompleteCount++
                            Write-Error "Planned write for '$($item.Target)' is missing source or target path."
                        }
                        elseif (-not $plannedTargets.Add([System.IO.Path]::GetFullPath($item.TargetPath))) {
                            $blockedCount++
                            Write-Error "Duplicate destination detected in sync plan: $($item.Target)"
                        }
                        else {
                            $writePlan.Add($item)
                        }
                    }
                }
                "update_available" {
                    if (-not $DryRun) {
                        if ([string]::IsNullOrWhiteSpace($item.TargetPath) -or [string]::IsNullOrWhiteSpace($item.SourcePath)) {
                            $blockedCount++
                            $incompleteCount++
                            Write-Error "Planned update for '$($item.Target)' is missing source or target path."
                        }
                        elseif (-not $plannedTargets.Add([System.IO.Path]::GetFullPath($item.TargetPath))) {
                            $blockedCount++
                            Write-Error "Duplicate destination detected in sync plan: $($item.Target)"
                        }
                        else {
                            $writePlan.Add($item)
                        }
                    }
                }
                "modified" {
                    $blockedCount++
                    Write-Warning "Refusing to overwrite locally modified file: $($item.Target)"
                }
                "conflict" {
                    $blockedCount++
                    Write-Error "Conflict detected in $($item.Target). Both source and target differ from lock."
                }
                "unresolved" {
                    $blockedCount++
                    $incompleteCount++
                    Write-Error "Cannot resolve component: $($item.Component)"
                }
                "insufficient_evidence" {
                    $blockedCount++
                    $incompleteCount++
                    Write-Warning "Insufficient offline evidence: $($item.Description)"
                }
                "provenance_mismatch" {
                    $blockedCount++
                    $incompleteCount++
                    Write-Warning "Offline provenance mismatch: $($item.Description)"
                }
            }
        }

        if (-not $DryRun -and $blockedCount -eq 0) {
            # Phase 2: Acquire checkout guard before ANY persistent write
            if ($StateScope -eq "checkout") {
                $checkout = Get-DevKitCheckoutIdentity -ProjectDir $ProjectDir
                $guardFile = Join-Path $DevKitRoot ".agent-devkit-checkout-$($checkout.Id).sync"
                $legacyGuard = Join-Path $ProjectDir ".agent-devkit-sync"
                if (Test-Path $legacyGuard) {
                    throw "Legacy sync guard exists for this checkout"
                }
                $guardStream = [System.IO.File]::Open($guardFile, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
                $guardAcquired = $true
            }

            # Phase 3: Prepare rollback tracking and controlled persistent recovery directory
            $canonProject = (Resolve-DevKitCanonicalPath -Path $ProjectDir).TrimEnd('\', '/')
            $canonProjWithSep = $canonProject + [System.IO.Path]::DirectorySeparatorChar
            $createdDirs = [System.Collections.Generic.List[string]]::new()
            $fileOps = [System.Collections.Generic.List[psobject]]::new()
            $stagedTempFiles = [System.Collections.Generic.List[string]]::new()
            $recoveryDir = $null
            $backupIndex = 0
            $keepRecoveryDir = $true

            $lockPath = Get-DevKitLockPath -ProjectDir $ProjectDir -ProfileName $activeProfile -StateDir $StateDir -DevKitRoot $DevKitRoot -StateScope $StateScope
            $lockExisted = Test-Path -LiteralPath $lockPath -PathType Leaf
            $lockParentDir = Split-Path -Parent $lockPath
            $lockParentExisted = if (-not [string]::IsNullOrWhiteSpace($lockParentDir)) { Test-Path -LiteralPath $lockParentDir -PathType Container } else { $true }
            $lockPreHash = if ($lockExisted) { Get-DevKitSha256 -Path $lockPath } else { $null }
            $lockBackupPath = $null
            $lockPostHash = $null
            $lockWritten = $false
            $lockAttempted = $false

            $excludePath = Join-Path $ProjectDir ".git\info\exclude"
            $excludeExisted = (-not $NoGitExclude) -and (Test-Path -LiteralPath $excludePath -PathType Leaf)
            $excludePreHash = if ($excludeExisted) { Get-DevKitSha256 -Path $excludePath } else { $null }
            $excludeBackupPath = $null
            $excludePostHash = $null
            $excludeWritten = $false
            $excludeAttempted = $false

            try {
                # Phase 4: Stage content into isolated sibling temp files, verify integrity, then publish safely
                foreach ($planItem in $writePlan) {
                    $targetFull = [System.IO.Path]::GetFullPath($planItem.TargetPath)
                    if (-not $targetFull.StartsWith($canonProjWithSep, [System.StringComparison]::OrdinalIgnoreCase)) {
                        throw "Path traversal detected: target '$($planItem.Target)' escapes project root '$ProjectDir'."
                    }
                    $relFromProj = $targetFull.Substring($canonProjWithSep.Length).Replace('\', '/')
                    $safeTarget = Test-DevKitSafeTargetPath -ProjectDir $ProjectDir -RelativeTarget $relFromProj

                    if (-not (Test-Path -LiteralPath $planItem.SourcePath -PathType Leaf)) {
                        throw "Source file no longer available before write: '$($planItem.SourcePath)'."
                    }
                    $expectedSourceHash = Get-DevKitSha256 -Path $planItem.SourcePath

                    $existed = Test-Path -LiteralPath $safeTarget -PathType Leaf
                    $preHash = $null
                    $backupPath = $null
                    if ($planItem.Status -eq "missing") {
                        if (Test-Path -LiteralPath $safeTarget) {
                            throw "Target changed after planning: '$($planItem.Target)' now exists."
                        }
                    }
                    elseif ($planItem.Status -eq "update_available") {
                        if (-not $existed) {
                            throw "Target changed after planning: '$($planItem.Target)' no longer exists."
                        }
                        $currentHash = Get-DevKitSha256 -Path $safeTarget
                        if ($currentHash -cne $planItem.TargetHash) {
                            throw "Target changed after planning: '$($planItem.Target)' was modified concurrently."
                        }
                        $preHash = $currentHash
                        $backupIndex++
                        if ($null -eq $recoveryDir) {
                            $candidate = Join-Path ([System.IO.Path]::GetTempPath()) "devkit-recovery-$([Guid]::NewGuid().ToString('N'))"
                            $recoveryDir = (New-Item -ItemType Directory -Path $candidate -ErrorAction Stop).FullName
                        }
                        $backupPath = Join-Path $recoveryDir ("{0:D3}-file.bak" -f $backupIndex)
                        [System.IO.File]::Copy($safeTarget, $backupPath, $false)
                    }

                    # Create missing parent directories segment-by-segment so rollback only removes dirs we created
                    $targetDir = [System.IO.Path]::GetDirectoryName($safeTarget)
                    if (-not (Test-Path -LiteralPath $targetDir -PathType Container)) {
                        $dirsToCreate = [System.Collections.Generic.List[string]]::new()
                        $cursor = $targetDir
                        while (-not [string]::IsNullOrWhiteSpace($cursor) -and -not (Test-Path -LiteralPath $cursor)) {
                            $dirsToCreate.Add($cursor)
                            $parent = Split-Path -Parent $cursor
                            if ($parent -eq $cursor) { break }
                            $cursor = $parent
                        }
                        for ($d = $dirsToCreate.Count - 1; $d -ge 0; $d--) {
                            New-Item -ItemType Directory -Path $dirsToCreate[$d] -ErrorAction Stop | Out-Null
                            $createdDirs.Add($dirsToCreate[$d])
                        }
                    }

                    # Stage into an isolated sibling temp file in the same directory/volume
                    $stagePath = Join-Path $targetDir (".devkit-stage-$([Guid]::NewGuid().ToString('N')).tmp")
                    $stagedTempFiles.Add($stagePath)
                    $fileOp = [PSCustomObject]@{
                        TargetPath = $safeTarget
                        StagePath  = $stagePath
                        Existed    = $existed
                        PreHash    = $preHash
                        BackupPath = $backupPath
                        PostHash   = $null
                        State      = "staging"
                    }
                    $fileOps.Add($fileOp)

                    Copy-Item -LiteralPath $planItem.SourcePath -Destination $stagePath -Force -ErrorAction Stop
                    $stagedHash = Get-DevKitSha256 -Path $stagePath
                    if ($stagedHash -cne $expectedSourceHash) {
                        throw "Staged content integrity check failed for '$($planItem.Target)'."
                    }

                    # Record expected PostHash BEFORE publication so rollback protects against external edits even if post-publish hash fails
                    $fileOp.PostHash = $stagedHash

                    # Revalidate destination right before publishing
                    if (-not $existed) {
                        if (Test-Path -LiteralPath $safeTarget) {
                            throw "Target changed after planning: '$($planItem.Target)' appeared before publication."
                        }
                        $fileOp.State = "published"
                        [System.IO.File]::Move($stagePath, $safeTarget)
                    }
                    else {
                        $recheckHash = Get-DevKitSha256 -Path $safeTarget
                        if ($recheckHash -cne $preHash) {
                            throw "Target changed after planning: '$($planItem.Target)' was modified before publication."
                        }
                        $fileOp.State = "published"
                        [System.IO.File]::Replace($stagePath, $safeTarget, [NullString]::Value, $true)
                    }
                    [void]$stagedTempFiles.Remove($stagePath)

                    $postHash = Get-DevKitSha256 -Path $safeTarget
                    $fileOp.PostHash = $postHash
                    $fileOp.State = "written"
                    $materializedCount++
                }

                # Phase 5: Persist lock last, then managed Git excludes (backing up originals first)
                if ($lockExisted) {
                    $backupIndex++
                    if ($null -eq $recoveryDir) {
                        $candidate = Join-Path ([System.IO.Path]::GetTempPath()) "devkit-recovery-$([Guid]::NewGuid().ToString('N'))"
                        $recoveryDir = (New-Item -ItemType Directory -Path $candidate -ErrorAction Stop).FullName
                    }
                    $lockBackupPath = Join-Path $recoveryDir ("{0:D3}-lock.bak" -f $backupIndex)
                    [System.IO.File]::Copy($lockPath, $lockBackupPath, $false)
                }

                $newLock = [PSCustomObject]@{
                    lockfileVersion = "1.0.0"
                    generatedAt     = (Get-Date -Format "yyyy-MM-ddTHH:mm:ssZ")
                    profile         = "$activeProfile@1.0.0"
                    skills          = $newLockSkills
                    hooks           = $newLockHooks
                    instructions    = $newLockInstructions
                    rules           = $newLockRules
                    agents          = $newLockAgents
                    configs         = $newLockConfigs
                    overlays        = $newLockOverlays
                }
                $lockAttempted = $true
                Save-DevKitLock -ProjectDir $ProjectDir -LockObject $newLock -ProfileName $activeProfile -StateDir $StateDir -DevKitRoot $DevKitRoot -StateScope $StateScope
                $lockPostHash = if (Test-Path -LiteralPath $lockPath -PathType Leaf) { Get-DevKitSha256 -Path $lockPath } else { $null }
                $lockWritten = $true

                if (-not $NoGitExclude) {
                    if ($excludeExisted) {
                        $backupIndex++
                        if ($null -eq $recoveryDir) {
                            $candidate = Join-Path ([System.IO.Path]::GetTempPath()) "devkit-recovery-$([Guid]::NewGuid().ToString('N'))"
                            $recoveryDir = (New-Item -ItemType Directory -Path $candidate -ErrorAction Stop).FullName
                        }
                        $excludeBackupPath = Join-Path $recoveryDir ("{0:D3}-exclude.bak" -f $backupIndex)
                        [System.IO.File]::Copy($excludePath, $excludeBackupPath, $false)
                    }
                    $excludePaths = Get-DevKitProfileExcludePaths -Manifest $Manifest -ProfileName $activeProfile -DevKitRoot $DevKitRoot
                    $excludeAttempted = $true
                    Set-DevKitGitExclude -ProjectDir $ProjectDir -ExcludePaths $excludePaths | Out-Null
                    $excludePostHash = if (Test-Path -LiteralPath $excludePath -PathType Leaf) { Get-DevKitSha256 -Path $excludePath } else { $null }
                    $excludeWritten = $true
                }
                $keepRecoveryDir = $false
            }
            catch {
                $originalError = $_
                $rollbackErrors = [System.Collections.Generic.List[string]]::new()

                # Clean up any unpublished staging temp files
                foreach ($tmp in $stagedTempFiles) {
                    try {
                        if (Test-Path -LiteralPath $tmp -PathType Leaf) {
                            Remove-Item -LiteralPath $tmp -Force -ErrorAction Stop
                        }
                    }
                    catch {
                        $rollbackErrors.Add("Failed to remove staging temp file '$tmp': $($_.Exception.Message)")
                    }
                }

                # Restore git exclude only when ownership of current bytes is proven
                if ($excludeWritten) {
                    try {
                        $curExclHash = if (Test-Path -LiteralPath $excludePath -PathType Leaf) { Get-DevKitSha256 -Path $excludePath } else { $null }
                        if ($null -ne $excludePostHash -and $curExclHash -cne $excludePostHash) {
                            $rollbackErrors.Add("Skipping rollback of git exclude '$excludePath' due to external modification. Backup: '$excludeBackupPath'.")
                        }
                        elseif ($excludeExisted -and $excludeBackupPath -and (Test-Path -LiteralPath $excludeBackupPath -PathType Leaf)) {
                            [System.IO.File]::Copy($excludeBackupPath, $excludePath, $true)
                        }
                        elseif (-not $excludeExisted -and (Test-Path -LiteralPath $excludePath -PathType Leaf)) {
                            Remove-Item -LiteralPath $excludePath -Force -ErrorAction Stop
                        }
                    }
                    catch {
                        $rollbackErrors.Add("Failed to restore git exclude '$excludePath' (backup: '$excludeBackupPath'): $($_.Exception.Message)")
                    }
                }
                elseif ($excludeAttempted) {
                    try {
                        $curExclHash = if (Test-Path -LiteralPath $excludePath -PathType Leaf) { Get-DevKitSha256 -Path $excludePath } else { $null }
                        if (($excludeExisted -and $curExclHash -cne $excludePreHash) -or (-not $excludeExisted -and $null -ne $curExclHash)) {
                            $rollbackErrors.Add("Incomplete recovery for git exclude '$excludePath': content changed during interrupted write and ownership cannot be proven; external content preserved. Backup: '$excludeBackupPath'.")
                        }
                    }
                    catch {
                        $rollbackErrors.Add("Incomplete recovery for git exclude '$excludePath': failed to inspect current state (backup: '$excludeBackupPath'): $($_.Exception.Message)")
                    }
                }

                # Restore lockfile only when ownership of current bytes is proven
                if ($lockWritten) {
                    try {
                        $curLockHash = if (Test-Path -LiteralPath $lockPath -PathType Leaf) { Get-DevKitSha256 -Path $lockPath } else { $null }
                        if ($null -ne $lockPostHash -and $curLockHash -cne $lockPostHash) {
                            $rollbackErrors.Add("Skipping rollback of lockfile '$lockPath' due to external modification. Backup: '$lockBackupPath'.")
                        }
                        elseif ($lockExisted -and $lockBackupPath -and (Test-Path -LiteralPath $lockBackupPath -PathType Leaf)) {
                            [System.IO.File]::Copy($lockBackupPath, $lockPath, $true)
                        }
                        elseif (-not $lockExisted -and (Test-Path -LiteralPath $lockPath -PathType Leaf)) {
                            Remove-Item -LiteralPath $lockPath -Force -ErrorAction Stop
                            if (-not $lockParentExisted -and (Test-Path -LiteralPath $lockParentDir -PathType Container)) {
                                if (@([System.IO.Directory]::EnumerateFileSystemEntries($lockParentDir)).Count -eq 0) {
                                    [System.IO.Directory]::Delete($lockParentDir)
                                }
                            }
                        }
                    }
                    catch {
                        $rollbackErrors.Add("Failed to restore lockfile '$lockPath' (backup: '$lockBackupPath'): $($_.Exception.Message)")
                    }
                }
                elseif ($lockAttempted) {
                    try {
                        $curLockHash = if (Test-Path -LiteralPath $lockPath -PathType Leaf) { Get-DevKitSha256 -Path $lockPath } else { $null }
                        if (($lockExisted -and $curLockHash -cne $lockPreHash) -or (-not $lockExisted -and $null -ne $curLockHash)) {
                            $rollbackErrors.Add("Incomplete recovery for lockfile '$lockPath': content changed during interrupted write and ownership cannot be proven; external content preserved. Backup: '$lockBackupPath'.")
                        }
                    }
                    catch {
                        $rollbackErrors.Add("Incomplete recovery for lockfile '$lockPath': failed to inspect current state (backup: '$lockBackupPath'): $($_.Exception.Message)")
                    }
                }

                # Restore published files in reverse order only when ownership of current bytes is proven
                for ($i = $fileOps.Count - 1; $i -ge 0; $i--) {
                    $op = $fileOps[$i]
                    if ($op.State -eq "staging") {
                        # Staging never touched the final destination; do not touch any external file that appeared there
                        continue
                    }
                    try {
                        if ($op.State -in @("published", "written") -and (Test-Path -LiteralPath $op.TargetPath -PathType Leaf)) {
                            $currentHash = Get-DevKitSha256 -Path $op.TargetPath
                            if ($currentHash -cne $op.PostHash) {
                                $rollbackErrors.Add("Skipping rollback of '$($op.TargetPath)' due to concurrent external modification. Backup: '$($op.BackupPath)'.")
                                continue
                            }
                        }
                        if ($op.Existed -and $op.BackupPath -and (Test-Path -LiteralPath $op.BackupPath -PathType Leaf)) {
                            [System.IO.File]::Copy($op.BackupPath, $op.TargetPath, $true)
                        }
                        elseif (-not $op.Existed -and (Test-Path -LiteralPath $op.TargetPath -PathType Leaf)) {
                            Remove-Item -LiteralPath $op.TargetPath -Force -ErrorAction Stop
                        }
                    }
                    catch {
                        $rollbackErrors.Add("Failed to roll back '$($op.TargetPath)' (backup: '$($op.BackupPath)'): $($_.Exception.Message)")
                    }
                }

                # Remove directories created by this operation in reverse order, only if empty
                for ($d = $createdDirs.Count - 1; $d -ge 0; $d--) {
                    $dir = $createdDirs[$d]
                    try {
                        if ((Test-Path -LiteralPath $dir -PathType Container) -and @([System.IO.Directory]::EnumerateFileSystemEntries($dir)).Count -eq 0) {
                            [System.IO.Directory]::Delete($dir)
                        }
                    }
                    catch {
                        $rollbackErrors.Add("Failed to remove created directory '$dir': $($_.Exception.Message)")
                    }
                }

                if ($rollbackErrors.Count -gt 0) {
                    $keepRecoveryDir = $true
                    $backupNote = if ($recoveryDir) { " Recoverable backups preserved at '$recoveryDir'." } else { "" }
                    throw "Sync failed ($($originalError.Exception.Message)) and rollback reported errors (state may be inconsistent): $($rollbackErrors -join '; ').$backupNote Restore any listed .bak files manually after inspecting external modifications."
                }
                $keepRecoveryDir = $false
                throw $originalError
            }
            finally {
                if (-not $keepRecoveryDir -and $null -ne $recoveryDir -and (Test-Path -LiteralPath $recoveryDir -PathType Container)) {
                    Remove-Item -LiteralPath $recoveryDir -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }
    }
    finally {
        try {
            if ($null -ne $guardStream) {
                $guardStream.Close()
                $guardStream.Dispose()
                $guardStream = $null
            }
            if ($guardAcquired -and $null -ne $guardFile -and (Test-Path $guardFile)) {
                Remove-Item -LiteralPath $guardFile -Force -ErrorAction SilentlyContinue
            }
        }
        finally {
            Remove-DevKitFetchDirectories -Paths $fetchDirectories
        }
    }

    return [PSCustomObject]@{
        DryRun             = [bool]$DryRun
        Offline            = [bool]$Offline
        RemoteVerification = if ($Offline) { "not_executed" } else { "standard" }
        TotalFiles         = $state.Count
        Synced             = $syncedCount
        Materialized       = $materializedCount
        Missing            = $missingCount
        Blocked            = $blockedCount
        Incomplete         = $incompleteCount
        State              = $state
    }
}

function Invoke-DevKitVerify {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProjectDir,

        [Parameter(Mandatory = $false)]
        [string]$Profile = $null,

        [Parameter(Mandatory = $false)]
        [string]$StateDir = $null,

        [Parameter(Mandatory = $false)]
        [psobject]$Manifest = $null,

        [Parameter(Mandatory = $true)]
        [string]$DevKitRoot,

        [Parameter(Mandatory = $false)]
        [string]$StateScope = $null,

        [Parameter(Mandatory = $false)]
        [switch]$Offline
    )

    if ($StateScope) {
        if ($StateScope -ne "checkout") {
            throw "Unsupported state scope"
        }
        if (-not $Profile) {
            throw "Checkout state requires -Profile"
        }
    }

    if ($null -eq $Manifest) {
        if (-not [string]::IsNullOrWhiteSpace($Profile)) {
            $Manifest = New-DevKitManifestFromProfile -ProfileName $Profile -DevKitRoot $DevKitRoot
        } else {
            $Manifest = Get-DevKitManifest -ProjectDir $ProjectDir
        }
    }
    if ($null -eq $Manifest) {
        throw "Manifest agent-devkit.json not found in $ProjectDir and no -Profile specified."
    }

    $activeProfile = if (-not [string]::IsNullOrWhiteSpace($Profile)) { $Profile } else { $Manifest.profile }
    $lockInvalid = $false
    try {
        $lock = Get-DevKitLock -ProjectDir $ProjectDir -ProfileName $activeProfile -StateDir $StateDir -DevKitRoot $DevKitRoot -StateScope $StateScope
    }
    catch {
        if ($Offline -and $_.Exception.Message -notlike "*Checkout state binding mismatch*") {
            $lock = $null
            $lockInvalid = $true
        }
        else {
            throw
        }
    }
    $fetchDirectories = [System.Collections.Generic.List[string]]::new()
    try {
        $state = Get-DevKitProjectState -ProjectDir $ProjectDir -Manifest $Manifest -Lock $lock -DevKitRoot $DevKitRoot -FetchDirectories $fetchDirectories -Offline:$Offline -LockInvalid:$lockInvalid

        $discrepancies = @($state | Where-Object { $_.Status -ne "synced" })
        $incomplete = @($state | Where-Object { $_.Status -in @("insufficient_evidence", "provenance_mismatch", "unresolved") })
        $verified = ($discrepancies.Count -eq 0 -and $null -ne $lock -and -not $lockInvalid)

        return [PSCustomObject]@{
            Verified               = $verified
            Offline                = [bool]$Offline
            RemoteVerified         = $false
            LocalIntegrityVerified = $verified
            IncompleteCount        = $incomplete.Count
            TotalFiles             = $state.Count
            Discrepancies          = $discrepancies
            State                  = $state
        }
    }
    finally {
        Remove-DevKitFetchDirectories -Paths $fetchDirectories
    }
}

Export-ModuleMember -Function `
    Get-DevKitSha256, `
    Test-DevKitSamePath, `
    Get-DevKitOriginRepository, `
    Get-DevKitMachineId, `
    Get-DevKitFileStamp, `
    Get-DevKitCheckoutIdentity, `
    Resolve-DevKitCanonicalPath, `
    Test-DevKitSafeTargetPath, `
    Resolve-DevKitComponent, `
    Resolve-DevKitFileComponent, `
    Resolve-DevKitHook, `
    Resolve-DevKitInstruction, `
    Resolve-DevKitRule, `
    Resolve-DevKitAgent, `
    Resolve-DevKitConfig, `
    Resolve-DevKitOverlay, `
    Get-DevKitThirdPartyRegistry, `
    Resolve-DevKitThirdParty, `
    Test-DevKitPackageSecurity, `
    Fetch-DevKitThirdParty, `
    Get-DevKitManifest, `
    New-DevKitManifestFromProfile, `
    Get-DevKitLockPath, `
    Get-DevKitLock, `
    Save-DevKitLock, `
    Get-DevKitSingleFileState, `
    Test-DevKitProjectState, `
    Invoke-DevKitSync, `
    Invoke-DevKitVerify, `
    Get-DevKitSkillCatalog, `
    Get-DevKitSkillInfo, `
    Find-DevKitProject, `
    Get-DevKitProfileList, `
    Get-DevKitProfile, `
    Add-DevKitProfileSkill, `
    Remove-DevKitProfileSkill, `
    Set-DevKitGitExclude, `
    Get-DevKitProfileExcludePaths
