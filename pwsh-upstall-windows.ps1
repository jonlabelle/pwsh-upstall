<#
    .SYNOPSIS
        Install, upgrade, or uninstall Microsoft PowerShell on Windows from GitHub Releases.

    .DESCRIPTION
        PowerShell Desktop script to install, upgrade, or uninstall Microsoft PowerShell (Core) on Windows
        using official packages from GitHub Releases. Supports both x86_64 and ARM64 architectures.

        Releases are installed machine-wide from the official ZIP package into
        %ProgramFiles%\PowerShell\<major> (or <major>-preview) and added to the machine PATH.
        Only the selected version is kept. Other installations managed by this script are
        removed from disk and the machine PATH once the selected version is installed.
        Unmanaged installations are left alone and must be removed manually if they occupy the target directory.

        IMPORTANT: Run this script from Windows PowerShell (powershell.exe), not PowerShell Core (pwsh.exe),
        to avoid process-in-use errors when upgrading an existing PowerShell Core installation.

    .PARAMETER Tag
        Select release by semver/tag:

        - v7      => latest 7.x.x (major track)
        - v7.5    => latest 7.5.x (minor track)
        - v7.5.4  => specific patch release
        - other tags (e.g., preview) are resolved exactly

        If omitted (or set to 'latest'), installs the latest stable release.
        Prereleases are supported only via explicit exact tag.

    .PARAMETER OutDir
        Save the downloaded ZIP package to the specified directory.
        If omitted, uses a temporary directory.

    .PARAMETER Keep
        Retain the downloaded ZIP package after installation.
        By default, the installer is deleted unless -OutDir is specified.

    .PARAMETER Force
        Reinstall even if the target version is already installed.

    .PARAMETER Check
        Only check if the installed version is up to date with the latest available release.

    .PARAMETER Uninstall
        Remove a PowerShell installation made by this script from disk and the machine PATH.
        Installations not managed by this script must be removed manually.

    .PARAMETER SkipChecksum
        Skip SHA256 checksum verification (not recommended).

    .PARAMETER WhatIf
        Preview actions without making any changes to the system.

    .EXAMPLE
        powershell -File .\pwsh-upstall-windows.ps1

        Install the latest stable PowerShell release.

    .EXAMPLE
        powershell -File .\pwsh-upstall-windows.ps1 -Tag v7

        Install the latest PowerShell release in major line 7.x.

    .EXAMPLE
        powershell -File .\pwsh-upstall-windows.ps1 -Tag v7.5

        Install the latest PowerShell release in minor line 7.5.x.

    .EXAMPLE
        powershell -File .\pwsh-upstall-windows.ps1 -Tag v7.5.4

        Install specific PowerShell patch release 7.5.4.

    .EXAMPLE
        powershell -File .\pwsh-upstall-windows.ps1 -Force

        Reinstall the latest version even if already installed.

    .EXAMPLE
        powershell -File .\pwsh-upstall-windows.ps1 -Check

        Check if PowerShell is up to date.

    .EXAMPLE
        powershell -File .\pwsh-upstall-windows.ps1 -Uninstall

        Uninstall PowerShell from the system.

    .EXAMPLE
        powershell -File .\pwsh-upstall-windows.ps1 -WhatIf

        Preview what would happen without making any changes.

    .NOTES
        Filename: pwsh-upstall-windows.ps1

        Requirements:

        - Windows PowerShell 5.1+ with Administrator privileges
        - Internet connectivity to GitHub API
        - Sufficient disk space (~500MB recommended)

        The script automatically:

        - Detects system architecture (x64 or ARM64)
        - Downloads the ZIP package from GitHub Releases
        - Verifies SHA256 checksums
        - Extracts the ZIP package and updates the machine PATH
        - Warns about other PowerShell installations and checks both the current session and saved PATH
        - Validates disk space before installation
        - Uses semantic version comparison to detect upgrades

        Default behavior downloads the latest stable release (not preview/RC).
        Prereleases are supported only via explicit exact tag
        (default/latest/major/minor selection is stable-only).

        Author: Jon LaBelle
        Source: https://github.com/jonlabelle/pwsh-upstall/blob/main/pwsh-upstall-windows.ps1
        License: MIT

    .LINK
        https://github.com/PowerShell/PowerShell/releases

    .LINK
        https://github.com/jonlabelle/pwsh-upstall/blob/main/pwsh-upstall-windows.ps1
#>
function Invoke-PwshUpstallWindows
{
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [string]$Tag,
        [string]$OutDir,
        [switch]$Keep,
        [switch]$Force,
        [switch]$Check,
        [switch]$Uninstall,
        [switch]$SkipChecksum
    )

    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'

    $apiBase = 'https://api.github.com/repos/PowerShell/PowerShell'
    $script:InvokeRestMethodSupportsBasicParsing = $false
    $script:InvokeWebRequestSupportsBasicParsing = $false

    try
    {
        $script:InvokeRestMethodSupportsBasicParsing = (Get-Command -Name Invoke-RestMethod -ErrorAction Stop).Parameters.ContainsKey('UseBasicParsing')
    }
    catch { }

    try
    {
        $script:InvokeWebRequestSupportsBasicParsing = (Get-Command -Name Invoke-WebRequest -ErrorAction Stop).Parameters.ContainsKey('UseBasicParsing')
    }
    catch { }

    function Write-Info
    {
        param([string]$Message)
        Write-Host $Message -ForegroundColor Cyan
    }

    function Write-Warn
    {
        param([string]$Message)
        Write-Host $Message -ForegroundColor Yellow
    }

    function Write-Success
    {
        param([string]$Message)
        Write-Host $Message -ForegroundColor Green
    }

    function Assert-RunAsAdministrator
    {
        $currentIdentity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($currentIdentity)

        if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))
        {
            throw 'This script must be run from an elevated Windows PowerShell session (Run as Administrator).'
        }
    }

    function Enable-Tls12
    {
        try
        {
            $currentProtocols = [System.Net.ServicePointManager]::SecurityProtocol

            # Zero means SystemDefault; preserve OS-managed protocol negotiation.
            if ([int]$currentProtocols -eq 0)
            {
                return
            }

            $tls12 = [System.Net.SecurityProtocolType]::Tls12
            if (($currentProtocols -band $tls12) -ne $tls12)
            {
                [System.Net.ServicePointManager]::SecurityProtocol = $currentProtocols -bor $tls12
            }
        }
        catch
        {
            Write-Verbose "Could not enable TLS 1.2 for web requests: $_"
        }
    }

    function Invoke-CompatRestMethod
    {
        param(
            [Parameter(Mandatory = $true)]
            [hashtable]$Parameters
        )

        if ($script:InvokeRestMethodSupportsBasicParsing)
        {
            $Parameters['UseBasicParsing'] = $true
        }

        Invoke-RestMethod @Parameters
    }

    function Invoke-CompatWebRequest
    {
        param(
            [Parameter(Mandatory = $true)]
            [hashtable]$Parameters
        )

        if ($script:InvokeWebRequestSupportsBasicParsing)
        {
            $Parameters['UseBasicParsing'] = $true
        }

        Invoke-WebRequest @Parameters
    }

    function Remove-VersionPrefix
    {
        param([string]$Value)

        if ($null -eq $Value)
        {
            return $null
        }

        return ($Value -replace '^[vV]', '')
    }

    Enable-Tls12
    Assert-RunAsAdministrator

    if ($Check -and ($Tag -or $OutDir -or $Keep -or $Force -or $Uninstall -or $SkipChecksum))
    {
        Write-Error 'The -Check option cannot be combined with install/uninstall options.'
        exit 1
    }

    function Test-NetworkConnectivity
    {
        # Skip network check in WhatIf mode to allow preview without connectivity
        if ($WhatIfPreference)
        {
            return $true
        }

        try
        {
            $headers = @{
                'User-Agent' = 'pwsh-upstall'
            }

            $githubToken = Get-GitHubToken
            if ($githubToken)
            {
                $headers['Authorization'] = "Bearer $githubToken"
            }

            $null = Invoke-CompatRestMethod -Parameters @{
                Uri = 'https://api.github.com'
                Headers = $headers
                TimeoutSec = 10
                ErrorAction = 'Stop'
            }
            return $true
        }
        catch
        {
            Write-Error -Message 'Cannot reach GitHub API. Check your internet connection.' -ErrorAction Continue
            return $false
        }
    }

    function Get-GitHubToken
    {
        if ($env:GITHUB_TOKEN)
        {
            return $env:GITHUB_TOKEN
        }

        if ($env:GH_TOKEN)
        {
            return $env:GH_TOKEN
        }

        return $null
    }

    function Test-DiskSpace
    {
        param(
            [string]$Path,
            [int]$RequiredMB = 500
        )

        try
        {
            $drive = [System.IO.Path]::GetPathRoot($Path)
            $driveName = $drive -replace '[:\\]+$', ''
            $driveInfo = Get-PSDrive -Name $driveName -ErrorAction Stop
            $availableMB = [math]::Round($driveInfo.Free / 1MB)

            Write-Verbose "Disk space check: ${availableMB}MB available on $drive"

            if ($availableMB -lt $RequiredMB)
            {
                Write-Error -Message "Insufficient disk space. Required: ${RequiredMB}MB, Available: ${availableMB}MB" -ErrorAction Continue
                return $false
            }
            return $true
        }
        catch
        {
            Write-Warning "Could not determine disk space: $_"
            return $true
        }
    }

    function Compare-SemanticVersion
    {
        param(
            [string]$Version1,
            [string]$Version2
        )

        try
        {
            $v1 = [version](Remove-VersionPrefix -Value $Version1)
            $v2 = [version](Remove-VersionPrefix -Value $Version2)

            if ($v1 -eq $v2) { return 0 }
            if ($v1 -lt $v2) { return -1 }
            return 1
        }
        catch
        {
            # Fallback to string comparison
            return [string]::Compare($Version1, $Version2)
        }
    }

    function Get-OsArch
    {
        $arch = $env:PROCESSOR_ARCHITEW6432
        if (-not $arch)
        {
            $arch = $env:PROCESSOR_ARCHITECTURE
        }

        switch -Regex ($arch.ToUpperInvariant())
        {
            '^(AMD64|X86_64)$' { return 'x64' }
            '^ARM64$' { return 'arm64' }
            '^X86$' { throw '32-bit x86 Windows is not supported by this script.' }
            default { throw "Unsupported architecture: $arch" }
        }
    }

    function Invoke-GitHubApi
    {
        param([Parameter(Mandatory = $true)][string]$Url)

        Write-Verbose "Fetching release metadata: $Url"
        $headers = @{
            'User-Agent' = 'pwsh-upstall'
        }

        # Use GitHub token if available (avoids rate limiting in CI environments)
        $githubToken = Get-GitHubToken
        if ($githubToken)
        {
            $headers['Authorization'] = "Bearer $githubToken"
        }

        $params = @{
            Uri = $Url
            Headers = $headers
        }

        Invoke-CompatRestMethod -Parameters $params
    }

    function Get-SemVerSelectorParts
    {
        param([string]$Selector)

        if (-not $Selector)
        {
            return $null
        }

        $normalized = Remove-VersionPrefix -Value $Selector.Trim()
        if ($normalized -notmatch '^\d+(\.\d+){0,2}$')
        {
            return $null
        }

        return @($normalized.Split('.'))
    }

    function Get-SemVerRelease
    {
        param(
            [string[]]$SelectorParts,
            [string]$Arch
        )

        $suffix = "win-$Arch.zip"
        $selectorText = $SelectorParts -join '.'
        $releases = Invoke-GitHubApi -Url "$apiBase/releases?per_page=100"
        $matching = @()

        foreach ($release in $releases)
        {
            if ($release.draft -or $release.prerelease)
            {
                continue
            }

            $tag = [string]$release.tag_name
            $tagMatch = [regex]::Match($tag, '^v?(\d+)\.(\d+)\.(\d+)$')
            if (-not $tagMatch.Success)
            {
                continue
            }

            $major = [int]$tagMatch.Groups[1].Value
            $minor = [int]$tagMatch.Groups[2].Value
            $patch = [int]$tagMatch.Groups[3].Value

            if ($SelectorParts.Count -eq 1)
            {
                if ($major -ne [int]$SelectorParts[0]) { continue }
            }
            elseif ($SelectorParts.Count -eq 2)
            {
                if ($major -ne [int]$SelectorParts[0] -or $minor -ne [int]$SelectorParts[1]) { continue }
            }
            else
            {
                continue
            }

            $hasAsset = @($release.assets | Where-Object {
                    $_.browser_download_url -like "*$suffix"
                }).Count -gt 0
            if (-not $hasAsset)
            {
                continue
            }

            $matching += [PSCustomObject]@{
                Release = $release
                Version = [Version]"$major.$minor.$patch"
            }
        }

        if (-not $matching)
        {
            throw "Could not find a stable release matching selector [$selectorText] with a $suffix asset."
        }

        return ($matching | Sort-Object -Property Version -Descending | Select-Object -First 1).Release
    }

    function Get-Release
    {
        param(
            [string]$TagName,
            [string]$Arch
        )

        if (-not $TagName -or $TagName -match '^(?i)latest$')
        {
            return Invoke-GitHubApi -Url "$apiBase/releases/latest"
        }

        $selectorParts = @(Get-SemVerSelectorParts -Selector $TagName)
        if ($selectorParts -and ($selectorParts.Count -eq 1 -or $selectorParts.Count -eq 2))
        {
            Write-Verbose "Resolving semver selector: $TagName"
            return Get-SemVerRelease -SelectorParts $selectorParts -Arch $Arch
        }

        if ($selectorParts -and $selectorParts.Count -eq 3)
        {
            $normalizedTag = 'v' + ($selectorParts -join '.')
            return Invoke-GitHubApi -Url "$apiBase/releases/tags/$normalizedTag"
        }

        return Invoke-GitHubApi -Url "$apiBase/releases/tags/$TagName"
    }

    function Select-Asset
    {
        param(
            $Release,
            [string]$Arch
        )

        $suffix = "win-$Arch.zip"
        $candidates = @($Release.assets | Where-Object { $_.browser_download_url -like "*$suffix" })

        if (-not $candidates)
        {
            throw "Could not find a $suffix asset in release [$($Release.tag_name)]."
        }

        $selected = $candidates |
        Sort-Object -Descending -Property @{
            Expression = {
                $w = 0
                if ($_.name -match 'preview') { $w -= 10 }
                if ($_.name -match 'rc') { $w -= 5 }
                if ($_.name -match "^PowerShell-.*-$suffix$") { $w += 5 }
                $w
            }
        } |
        Select-Object -First 1

        # Find corresponding SHA256 file
        $shaName = $selected.name + '.sha256'
        $shaAsset = $Release.assets | Where-Object { $_.name -eq $shaName } | Select-Object -First 1
        if (-not $shaAsset)
        {
            $shaAsset = $Release.assets | Where-Object { $_.name -eq 'hashes.sha256' } | Select-Object -First 1
        }

        return [PSCustomObject]@{
            Asset = $selected
            ShaAsset = $shaAsset
        }
    }

    function Get-ExpectedSha256
    {
        param(
            [Parameter(Mandatory = $true)]
            [string]$ChecksumPath,
            [Parameter(Mandatory = $true)]
            [string]$AssetName
        )

        $assetLeaf = Split-Path -Path $AssetName -Leaf
        $lines = @(Get-Content -Path $ChecksumPath | Where-Object { $_.Trim() })

        foreach ($line in $lines)
        {
            $parts = $line.Trim() -split '\s+'
            if ($parts.Count -lt 2)
            {
                continue
            }

            $candidate = $parts[-1].TrimStart('*')
            $candidateLeaf = Split-Path -Path $candidate -Leaf
            if ($candidate -ieq $AssetName -or $candidateLeaf -ieq $assetLeaf)
            {
                return $parts[0]
            }
        }

        if ($lines.Count -gt 0)
        {
            return (($lines[0].Trim() -split '\s+')[0])
        }

        throw "Could not determine expected SHA256 for '$AssetName' from '$ChecksumPath'."
    }

    function Save-VerifiedAsset
    {
        param(
            [Parameter(Mandatory = $true)]
            $Asset,
            $ShaAsset,
            [Parameter(Mandatory = $true)]
            [string]$DestinationDirectory,
            [switch]$SkipVerification
        )

        $installerPath = Join-Path -Path $DestinationDirectory -ChildPath $Asset.name

        if (Test-Path $installerPath)
        {
            if (-not $SkipVerification -and $ShaAsset)
            {
                $shaPath = "$installerPath.sha256"
                Write-Info 'Downloading checksum file...'
                if ($PSCmdlet.ShouldProcess($shaPath, 'Download SHA256 checksum'))
                {
                    $null = Invoke-CompatWebRequest -Parameters @{
                        Uri = $ShaAsset.browser_download_url
                        OutFile = $shaPath
                    }
                }

                Write-Info 'Verifying existing installer SHA256 checksum...'
                $expectedSha = (Get-ExpectedSha256 -ChecksumPath $shaPath -AssetName $Asset.name).ToUpperInvariant()
                $actualSha = (Get-FileHash -Path $installerPath -Algorithm SHA256).Hash.ToUpperInvariant()
                Remove-Item -Force $shaPath -ErrorAction SilentlyContinue

                if ($expectedSha -eq $actualSha)
                {
                    Write-Success 'Existing installer SHA256 checksum verified successfully'
                    return $installerPath
                }

                Write-Warning "Existing installer checksum mismatch, downloading a fresh copy: $installerPath"
            }
            elseif ($SkipVerification)
            {
                Write-Verbose "Removing existing installer before download because checksum verification is disabled: $installerPath"
            }
            else
            {
                Write-Verbose "Removing existing installer because no checksum is available: $installerPath"
            }

            Remove-Item -Force $installerPath
        }

        if ($PSCmdlet.ShouldProcess($installerPath, 'Download installer'))
        {
            $null = Invoke-CompatWebRequest -Parameters @{
                Uri = $Asset.browser_download_url
                OutFile = $installerPath
            }
        }

        if (-not $SkipVerification -and $ShaAsset)
        {
            $shaPath = "$installerPath.sha256"
            Write-Info 'Downloading checksum file...'
            if ($PSCmdlet.ShouldProcess($shaPath, 'Download SHA256 checksum'))
            {
                $null = Invoke-CompatWebRequest -Parameters @{
                    Uri = $ShaAsset.browser_download_url
                    OutFile = $shaPath
                }
            }

            Write-Info 'Verifying SHA256 checksum...'
            $expectedSha = (Get-ExpectedSha256 -ChecksumPath $shaPath -AssetName $Asset.name).ToUpperInvariant()
            $actualSha = (Get-FileHash -Path $installerPath -Algorithm SHA256).Hash.ToUpperInvariant()

            if ($expectedSha -ne $actualSha)
            {
                throw "SHA256 checksum verification failed for '$($Asset.name)'. Expected: $expectedSha; got: $actualSha"
            }

            Write-Success 'SHA256 checksum verified successfully'
            Remove-Item -Force $shaPath
        }
        elseif (-not $SkipVerification)
        {
            Write-Warning 'SHA256 file not found, skipping checksum verification'
        }

        return $installerPath
    }

    function Get-InstalledPwshVersion
    {
        try
        {
            if (Get-Command pwsh -ErrorAction SilentlyContinue)
            {
                return (& pwsh -NoLogo -NoProfile -Command '$PSVersionTable.PSVersion.ToString()' 2>$null)
            }
        }
        catch { }
        return $null
    }

    function Show-RemainingPwshUserDirs
    {
        $userDirs = @()
        $docsPath = Join-Path -Path $env:USERPROFILE -ChildPath 'Documents\PowerShell'
        $localPath = Join-Path -Path $env:LOCALAPPDATA -ChildPath 'Microsoft\PowerShell'
        $roamingPath = Join-Path -Path $env:APPDATA -ChildPath 'Microsoft\PowerShell'

        if (Test-Path $docsPath) { $userDirs += $docsPath }
        if (Test-Path $localPath) { $userDirs += $localPath }
        if (Test-Path $roamingPath) { $userDirs += $roamingPath }

        if ($userDirs.Count -gt 0)
        {
            Write-Host ''
            Write-Warn 'Note: The following user-specific directories still exist and may be removed manually:'
            foreach ($dir in $userDirs)
            {
                Write-Warn "  $dir"
            }
            Write-Info 'To remove them, run: Remove-Item -Recurse -Force ~\Documents\PowerShell, $env:LOCALAPPDATA\Microsoft\PowerShell, $env:APPDATA\Microsoft\PowerShell'
        }
    }

    function Open-LocalMachineRegistryKey
    {
        $view = if ([Environment]::Is64BitOperatingSystem)
        {
            [Microsoft.Win32.RegistryView]::Registry64
        }
        else
        {
            [Microsoft.Win32.RegistryView]::Default
        }

        return [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, $view)
    }

    function Get-ProgramFilesDirectory
    {
        # Use the native Program Files directory even when running in 32-bit Windows PowerShell.
        if ($env:ProgramW6432)
        {
            return $env:ProgramW6432
        }

        return $env:ProgramFiles
    }

    function Get-PwshInstallDirectoryName
    {
        param([Parameter(Mandatory = $true)][string]$Version)

        $versionMatch = [regex]::Match((Remove-VersionPrefix -Value $Version), '^(\d+)\.\d+\.\d+(-.+)?$')
        if (-not $versionMatch.Success)
        {
            throw "Could not determine the install directory for PowerShell version [$Version]."
        }

        $name = $versionMatch.Groups[1].Value
        if ($versionMatch.Groups[2].Success)
        {
            $name += '-preview'
        }

        return $name
    }

    function Get-PwshZipInstallDirectory
    {
        param([Parameter(Mandatory = $true)][string]$Version)

        $powerShellRoot = Join-Path -Path (Get-ProgramFilesDirectory) -ChildPath 'PowerShell'
        return Join-Path -Path $powerShellRoot -ChildPath (Get-PwshInstallDirectoryName -Version $Version)
    }

    function Get-PwshZipInstallRecord
    {
        $records = @()
        $powerShellRoot = Join-Path -Path (Get-ProgramFilesDirectory) -ChildPath 'PowerShell'
        if (Test-Path -LiteralPath $powerShellRoot -PathType Container)
        {
            foreach ($directory in Get-ChildItem -LiteralPath $powerShellRoot -Directory)
            {
                if ($directory.Name -notmatch '^\d+(-preview)?$' -or
                    ($directory.Attributes -band [System.IO.FileAttributes]::ReparsePoint))
                {
                    continue
                }

                $markerPath = Join-Path -Path $directory.FullName -ChildPath $script:PwshUpstallMarkerName
                if (-not (Test-Path -LiteralPath $markerPath -PathType Leaf)) { continue }

                $markerLines = @(Get-Content -LiteralPath $markerPath | Where-Object { $_.Trim() -and -not $_.Trim().StartsWith('#') })
                $version = if ($markerLines.Count -eq 1) { $markerLines[0].Trim() } else { '' }
                if ($version -notmatch '^\d+\.\d+\.\d+(-.+)?$' -or
                    (Get-PwshInstallDirectoryName -Version $version) -ine $directory.Name)
                {
                    throw "Invalid PowerShell install marker: $markerPath"
                }

                $records += [PSCustomObject]@{
                    Name = $directory.Name
                    InstallLocation = (Join-Path -Path $powerShellRoot -ChildPath $directory.Name)
                    Version = $version
                }
            }
        }

        return @($records | Sort-Object -Property @{ Expression = { $_.Name -match 'preview' } }, Name)
    }

    function Send-EnvironmentChangeNotification
    {
        try
        {
            if (-not ('PwshUpstall.NativeMethods' -as [type]))
            {
                Add-Type -Namespace PwshUpstall -Name NativeMethods -MemberDefinition @'
[DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, UIntPtr wParam, string lParam, uint fuFlags, uint uTimeout, out UIntPtr lpdwResult);
'@
            }

            # HWND_BROADCAST, WM_SETTINGCHANGE, SMTO_ABORTIFHUNG
            $result = [UIntPtr]::Zero
            $null = [PwshUpstall.NativeMethods]::SendMessageTimeout([IntPtr]0xffff, 0x1A, [UIntPtr]::Zero, 'Environment', 2, 5000, [ref]$result)
        }
        catch
        {
            Write-Verbose "Could not broadcast environment change notification: $_"
        }
    }

    function Update-MachinePathEntry
    {
        param(
            [Parameter(Mandatory = $true)][string]$Directory,
            [switch]$Remove
        )

        $target = $Directory.TrimEnd('\')
        $isTargetEntry = {
            param([string]$Entry)
            [Environment]::ExpandEnvironmentVariables($Entry).Trim().TrimEnd('\') -ieq $target
        }

        $environmentSubKey = 'SYSTEM\CurrentControlSet\Control\Session Manager\Environment'
        $baseKey = $null
        $environmentKey = $null
        $changed = $false

        try
        {
            $baseKey = Open-LocalMachineRegistryKey
            $environmentKey = $baseKey.OpenSubKey($environmentSubKey, $true)

            # Read the raw value so entries like %SystemRoot% are preserved, and write it back as REG_EXPAND_SZ.
            $currentPath = [string]$environmentKey.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            $entries = @($currentPath -split ';' | Where-Object { $_ })
            $hasTarget = @($entries | Where-Object { & $isTargetEntry $_ }).Count -gt 0

            if ($Remove -and $hasTarget)
            {
                $entries = @($entries | Where-Object { -not (& $isTargetEntry $_) })
                $changed = $true
            }
            elseif (-not $Remove -and -not $hasTarget)
            {
                $entries += $target
                $changed = $true
            }

            if ($changed)
            {
                $environmentKey.SetValue('Path', ($entries -join ';'), [Microsoft.Win32.RegistryValueKind]::ExpandString)
            }
        }
        finally
        {
            if ($environmentKey) { $environmentKey.Close() }
            if ($baseKey) { $baseKey.Close() }
        }

        $processEntries = @($env:Path -split ';' | Where-Object { $_ -and -not (& $isTargetEntry $_) })
        if (-not $Remove)
        {
            $processEntries += $target
        }
        $env:Path = $processEntries -join ';'

        if ($changed)
        {
            Send-EnvironmentChangeNotification
        }
    }

    function Assert-NoProcessRunningFromDirectory
    {
        param([Parameter(Mandatory = $true)][string]$Directory)

        $prefix = $Directory.TrimEnd('\') + '\'
        $running = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
                $processPath = $null
                try { $processPath = $_.Path } catch { }
                $processPath -and $processPath.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)
            })

        if ($running)
        {
            $processList = ($running | ForEach-Object { "$($_.ProcessName) (PID $($_.Id))" }) -join ', '
            throw "Close the following processes running from [$Directory] and try again: $processList. Run this script from Windows PowerShell (powershell.exe)."
        }
    }

    function Install-PwshZipPackage
    {
        param(
            [Parameter(Mandatory = $true)][string]$ZipPath,
            [Parameter(Mandatory = $true)][string]$InstallDirectory,
            [Parameter(Mandatory = $true)][string]$Version
        )

        $stagingDirectory = "$InstallDirectory.pwsh-upstall-new"
        $backupDirectory = "$InstallDirectory.pwsh-upstall-old"

        New-Item -ItemType Directory -Force -Path (Split-Path -Path $InstallDirectory -Parent) | Out-Null
        foreach ($leftover in @($stagingDirectory, $backupDirectory))
        {
            if (Test-Path -LiteralPath $leftover)
            {
                Remove-Item -LiteralPath $leftover -Recurse -Force
            }
        }

        Write-Info "Extracting $(Split-Path -Path $ZipPath -Leaf)..."
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [System.IO.Compression.ZipFile]::ExtractToDirectory($ZipPath, $stagingDirectory)

        if (-not (Test-Path -LiteralPath (Join-Path -Path $stagingDirectory -ChildPath 'pwsh.exe') -PathType Leaf))
        {
            Remove-Item -LiteralPath $stagingDirectory -Recurse -Force -ErrorAction SilentlyContinue
            throw "The package [$ZipPath] does not contain pwsh.exe."
        }

        $markerContent = @(
            '# Marks this installation as managed by PowerShell Upstall.'
            '# https://github.com/jonlabelle/pwsh-upstall'
            $Version
        )
        Set-Content -LiteralPath (Join-Path -Path $stagingDirectory -ChildPath $script:PwshUpstallMarkerName) -Value $markerContent -Encoding UTF8

        # Swap directories so a failed install leaves the previous files in place.
        $hadExisting = Test-Path -LiteralPath $InstallDirectory
        if ($hadExisting)
        {
            try
            {
                Move-Item -LiteralPath $InstallDirectory -Destination $backupDirectory -ErrorAction Stop
            }
            catch
            {
                Remove-Item -LiteralPath $stagingDirectory -Recurse -Force -ErrorAction SilentlyContinue
                throw "Could not replace [$InstallDirectory]; make sure no PowerShell processes are using it. $_"
            }
        }

        try
        {
            Move-Item -LiteralPath $stagingDirectory -Destination $InstallDirectory -ErrorAction Stop
        }
        catch
        {
            if ($hadExisting)
            {
                Move-Item -LiteralPath $backupDirectory -Destination $InstallDirectory -ErrorAction SilentlyContinue
            }
            Remove-Item -LiteralPath $stagingDirectory -Recurse -Force -ErrorAction SilentlyContinue
            throw
        }

        if ($hadExisting)
        {
            Remove-Item -LiteralPath $backupDirectory -Recurse -Force -ErrorAction Stop
        }

        Update-MachinePathEntry -Directory $InstallDirectory
    }

    function Uninstall-PwshZipInstall
    {
        param(
            [Parameter(Mandatory = $true)]
            [AllowEmptyCollection()]
            [object[]]$Records
        )

        foreach ($record in $Records)
        {
            if ($WhatIfPreference)
            {
                Write-Info "  Would remove  : PowerShell $($record.Version) at $($record.InstallLocation) and its machine PATH entry"
                continue
            }

            Assert-NoProcessRunningFromDirectory -Directory $record.InstallLocation
            Write-Info "Removing PowerShell $($record.Version) from $($record.InstallLocation)..."
            if (Test-Path -LiteralPath $record.InstallLocation)
            {
                Remove-Item -LiteralPath $record.InstallLocation -Recurse -Force
            }

            Update-MachinePathEntry -Directory $record.InstallLocation -Remove
        }
    }

    function Get-SavedPath
    {
        param([string]$Scope)

        return [Environment]::GetEnvironmentVariable('Path', $Scope)
    }

    function Get-PathPrecedence
    {
        param([string]$Path, [string]$InstallDirectory, [switch]$AppendTarget)

        $entries = [ordered]@{}
        $beforeTarget = $true
        foreach ($entry in $Path -split ';')
        {
            $directory = [Environment]::ExpandEnvironmentVariables($entry).Trim().Trim('"').TrimEnd('\', '/')
            if ($directory -eq $InstallDirectory)
            {
                if (-not $AppendTarget) { $beforeTarget = $false }
            }
            elseif ($directory -and -not $entries.Contains($directory))
            {
                $entries[$directory] = $beforeTarget
            }
        }
        return $entries
    }

    function Show-PwshPathConflictWarning
    {
        param(
            [Parameter(Mandatory = $true)][string]$InstallDirectory,
            [Parameter(Mandatory = $true)][string]$Version,
            [string[]]$ExcludeDirectory = @(),
            [switch]$PreviewInstall
        )

        $target = $InstallDirectory.TrimEnd('\', '/')
        $machinePath = Get-SavedPath -Scope Machine
        $userPath = Get-SavedPath -Scope User
        # Update-MachinePathEntry keeps an existing machine entry but moves the process entry to the end.
        if ($PreviewInstall) { $machinePath += ";$target" }
        $lookup = if ($PreviewInstall) { 'would find' } else { 'finds' }
        $paths = [ordered]@{
            'Current session PATH' = Get-PathPrecedence -Path $env:Path -InstallDirectory $target -AppendTarget:$PreviewInstall
            'Saved PATH' = Get-PathPrecedence -Path "$machinePath;$userPath" -InstallDirectory $target
        }

        $directories = @($paths.Values | ForEach-Object { $_.Keys })
        $powerShellRoot = Join-Path -Path (Get-ProgramFilesDirectory) -ChildPath 'PowerShell'
        if (Test-Path -LiteralPath $powerShellRoot -PathType Container)
        {
            # Keep the same root spelling as the install records; FullName can expand 8.3 names.
            $directories += @(Get-ChildItem -LiteralPath $powerShellRoot -Directory |
                Where-Object { $_.Name -match '^\d+(-preview)?$' } |
                ForEach-Object { Join-Path -Path $powerShellRoot -ChildPath $_.Name })
        }

        $appAliasDirectory = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps' }
        $seen = @{}
        $others = @()
        foreach ($directory in $directories)
        {
            if ($directory -eq $target -or $directory -in $ExcludeDirectory -or $seen.ContainsKey($directory)) { continue }
            $seen[$directory] = $true

            $pwshPath = $directory + [System.IO.Path]::DirectorySeparatorChar + 'pwsh.exe'
            if (-not [System.IO.File]::Exists($pwshPath)) { continue }

            $label = $pwshPath
            $isAppAlias = $false
            try
            {
                # MSIX execution aliases are zero-byte entries, not the packaged executables.
                $isAppAlias = $directory -eq $appAliasDirectory -and [System.IO.FileInfo]::new($pwshPath).Length -eq 0
                if ($isAppAlias)
                {
                    $label += ' (app execution alias)'
                }
                else
                {
                    $productVersion = [string][System.Diagnostics.FileVersionInfo]::GetVersionInfo($pwshPath).ProductVersion
                    $versionMatch = [regex]::Match($productVersion, '^\d+\.\d+\.\d+(-[0-9A-Za-z.]+)?')
                    if ($versionMatch.Success) { $label += " ($($versionMatch.Value))" }
                }
            }
            catch [System.IO.IOException], [System.UnauthorizedAccessException], [System.ComponentModel.Win32Exception], [System.Security.SecurityException]
            {
                Write-Verbose "Could not read file details for ${pwshPath}: $_"
            }

            $earlier = @($paths.Keys | Where-Object { $paths[$_][$directory] })
            if ($earlier)
            {
                Write-Warning "$($earlier -join ' / '): When you type 'pwsh', Windows $lookup $label before PowerShell $Version."
                if ($isAppAlias)
                {
                    Write-Warning "If 'pwsh' opens the Microsoft Store version, check 'pwsh.exe' under 'App execution aliases' in Windows Settings."
                }
            }
            else
            {
                $onPath = @($paths.Keys | Where-Object { $paths[$_].Contains($directory) })
                if (-not $onPath) { $onPath = @('not on PATH') }
                $others += "$label ($($onPath -join ', '))"
            }
        }

        if ($others)
        {
            Write-Warning 'Other PowerShell installations:'
            foreach ($item in $others) { Write-Warning "  $item" }
        }
    }

    $script:PwshUpstallMarkerName = '.pwsh-upstall'

    $arch = Get-OsArch
    Write-Verbose "Detected architecture: $arch"

    if ($Check)
    {
        Write-Info 'Checking network connectivity...'
        if (-not (Test-NetworkConnectivity))
        {
            exit 1
        }

        $release = Get-Release -TagName $null -Arch $arch
        $null = Select-Asset -Release $release -Arch $arch

        $releaseTag = $release.tag_name
        $latestVersion = Remove-VersionPrefix -Value $releaseTag

        if (-not $latestVersion)
        {
            Write-Error 'Could not determine latest PowerShell release tag.'
            exit 1
        }

        $installed = Get-InstalledPwshVersion
        if (-not $installed)
        {
            Write-Warn "PowerShell is not installed. Latest available: $latestVersion"
            exit 2
        }

        $cmp = Compare-SemanticVersion -Version1 $installed -Version2 $latestVersion
        if ($cmp -eq 0)
        {
            Write-Success "PowerShell $installed is up to date (latest: $latestVersion)."
            exit 0
        }
        elseif ($cmp -lt 0)
        {
            Write-Warn "Update available: installed $installed -> latest $latestVersion."
            exit 1
        }
        else
        {
            Write-Warn "Installed version $installed is newer than latest release $latestVersion."
            exit 0
        }
    }

    # Warn if running from pwsh (PowerShell Core) when trying to upgrade
    if (-not $Uninstall)
    {
        $currentShell = (Get-Process -Id $PID).ProcessName
        if ($currentShell -eq 'pwsh')
        {
            $installedVersion = Get-InstalledPwshVersion
            if ($installedVersion)
            {
                Write-Warning 'You are running this script from PowerShell Core (pwsh.exe).'
                Write-Warning "The installer may fail with 'process in use' errors when upgrading."
                Write-Warning 'For best results, run this script from Windows PowerShell (powershell.exe):'
                Write-Warning '  powershell -File .\pwsh-upstall-windows.ps1'
                Write-Host ''
                Start-Sleep -Seconds 3
            }
        }
    }

    if ($Uninstall)
    {
        $zipRecord = @(Get-PwshZipInstallRecord) | Select-Object -First 1
        if ($zipRecord)
        {
            Write-Info "Found PowerShell install: $($zipRecord.InstallLocation) ($($zipRecord.Version))"
            if ($PSCmdlet.ShouldProcess($zipRecord.InstallLocation, 'Uninstall PowerShell (remove files and machine PATH entry)'))
            {
                try
                {
                    Uninstall-PwshZipInstall -Records $zipRecord
                    Show-RemainingPwshUserDirs
                }
                catch
                {
                    Write-Error $_
                    exit 1
                }
                Write-Success "PowerShell $($zipRecord.Version) uninstalled successfully"
            }
            return
        }

        Write-Warn 'No PowerShell install managed by this script was found. Other installations must be removed manually.'
        return
    }

    Write-Info 'Checking network connectivity...'
    if (-not (Test-NetworkConnectivity))
    {
        exit 1
    }

    $release = Get-Release -TagName $Tag -Arch $arch
    $assetInfo = Select-Asset -Release $release -Arch $arch
    $asset = $assetInfo.Asset
    $shaAsset = $assetInfo.ShaAsset
    $releaseTag = $release.tag_name
    $targetVersion = Remove-VersionPrefix -Value $releaseTag

    Write-Info "Selected PowerShell release: $releaseTag"
    Write-Info "Selected installer: $($asset.name)"
    Write-Info "Download URL: $($asset.browser_download_url)"

    $zipInstallDirectory = Get-PwshZipInstallDirectory -Version $targetVersion
    $targetDirectoryName = Get-PwshInstallDirectoryName -Version $targetVersion
    $zipRecords = @(Get-PwshZipInstallRecord)
    $zipRecord = $zipRecords | Where-Object { $_.Name -ieq $targetDirectoryName } | Select-Object -First 1
    $previousRecords = @($zipRecords | Where-Object { $_.Name -ine $targetDirectoryName })
    $previousDirectories = @($previousRecords | ForEach-Object { $_.InstallLocation })
    if ((Test-Path -LiteralPath $zipInstallDirectory) -and -not $zipRecord)
    {
        throw "The install directory [$zipInstallDirectory] is not managed by this script. Remove the existing installation manually before installing."
    }

    $installed = Get-InstalledPwshVersion
    $versionComparison = $null
    $upgradeFromVersion = $null

    if ($installed -and $targetVersion)
    {
        $versionComparison = Compare-SemanticVersion -Version1 $installed -Version2 $targetVersion
        if ($versionComparison -lt 0)
        {
            $upgradeFromVersion = $installed
        }
    }

    $skipInstall = -not $Force -and $installed -and $versionComparison -eq 0
    if ($skipInstall -and $zipRecords)
    {
        # A matching version on PATH could belong to an unrelated installation.
        $skipInstall = $zipRecord -and $zipRecord.Version -eq $targetVersion -and
        (Test-Path -LiteralPath (Join-Path -Path $zipInstallDirectory -ChildPath 'pwsh.exe') -PathType Leaf)
    }

    if (-not $WhatIfPreference)
    {
        foreach ($record in $previousRecords)
        {
            if (-not $PSCmdlet.ShouldProcess($record.InstallLocation, "Remove previous PowerShell $($record.Version) installation and machine PATH entry"))
            {
                return
            }
            Assert-NoProcessRunningFromDirectory -Directory $record.InstallLocation
        }
    }

    if ($skipInstall)
    {
        Write-Warn "PowerShell $installed is already installed; use -Force to reinstall."
        Uninstall-PwshZipInstall -Records $previousRecords
        if ($zipRecord)
        {
            Show-PwshPathConflictWarning -InstallDirectory $zipInstallDirectory -Version $targetVersion -ExcludeDirectory $previousDirectories
        }
        return
    }

    $dlDir = if ($OutDir)
    {
        $OutDir
    }
    else
    {
        Join-Path -Path $env:TEMP -ChildPath ('pwsh-upstall-' + [guid]::NewGuid())
    }

    if ($WhatIfPreference)
    {
        Write-Info 'Dry-run summary:'
        Write-Host "  Would create  : $dlDir"
        Write-Host "  Would download: $($asset.browser_download_url)"
        Write-Host "  Would install : $($asset.name)"
        if ($SkipChecksum)
        {
            Write-Host '  Would verify  : skip SHA256 checksum verification'
        }
        else
        {
            Write-Host '  Would verify  : SHA256 checksum'
        }
        Write-Host "  Would extract : <downloaded-zip> to $zipInstallDirectory"
        Write-Host "  Would add     : $zipInstallDirectory to the machine PATH"
        if ($upgradeFromVersion)
        {
            Write-Host "  Would upgrade : $upgradeFromVersion to $targetVersion"
        }
        Uninstall-PwshZipInstall -Records $previousRecords
        Show-PwshPathConflictWarning -InstallDirectory $zipInstallDirectory -Version $targetVersion -PreviewInstall -ExcludeDirectory $previousDirectories
        return
    }

    if (-not (Test-DiskSpace -Path $env:ProgramFiles -RequiredMB 500))
    {
        exit 1
    }

    if (-not $PSCmdlet.ShouldProcess($dlDir, 'Create download directory'))
    {
        return
    }

    New-Item -ItemType Directory -Force -Path $dlDir | Out-Null

    try
    {
        if ($upgradeFromVersion)
        {
            Write-Info "Upgrading PowerShell $upgradeFromVersion to $targetVersion from the ZIP package..."
        }

        $installerPath = Save-VerifiedAsset -Asset $asset -ShaAsset $shaAsset -DestinationDirectory $dlDir -SkipVerification:$SkipChecksum

        if ($PSCmdlet.ShouldProcess($zipInstallDirectory, "Install/upgrade PowerShell $targetVersion from $($asset.name)"))
        {
            Assert-NoProcessRunningFromDirectory -Directory $zipInstallDirectory
            Install-PwshZipPackage -ZipPath $installerPath -InstallDirectory $zipInstallDirectory -Version $targetVersion
            Uninstall-PwshZipInstall -Records $previousRecords
            Write-Success "PowerShell $targetVersion installed successfully to $zipInstallDirectory"
            Write-Info 'Open a new terminal session to pick up the updated machine PATH.'
            Show-PwshPathConflictWarning -InstallDirectory $zipInstallDirectory -Version $targetVersion
        }
    }
    finally
    {
        if (-not $Keep -and -not $OutDir)
        {
            if ($PSCmdlet.ShouldProcess($dlDir, 'Clean up downloaded installer'))
            {
                Remove-Item -Recurse -Force $dlDir -ErrorAction SilentlyContinue
            }
        }
    }

    Write-Success 'Done. Verify with: pwsh -v'
}

# Keep the entry point outside the script body so stdin launchers still get
# an advanced function context for ShouldProcess, while dot-sourcing stays safe.
if ($MyInvocation.InvocationName -ne '.' -and $MyInvocation.Line -notmatch '^\s*\.\s+')
{
    Invoke-PwshUpstallWindows @args
}
