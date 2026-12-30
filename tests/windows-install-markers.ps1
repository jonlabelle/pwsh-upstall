$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Join-TestOutput
{
    # Windows PowerShell can wrap warning text when formatting it with Out-String.
    ($input | ForEach-Object {
            if ($_ -is [System.Management.Automation.WarningRecord]) { $_.Message }
            else { [string]$_ }
        }) -join "`n"
}

$scriptPath = Join-Path -Path $PSScriptRoot -ChildPath '..\pwsh-upstall-windows.ps1'
$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count -gt 0) { throw "Failed to parse $scriptPath : $($parseErrors -join '; ')" }

$entry = $ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Invoke-PwshUpstallWindows'
    }, $true)
$source = $entry.Extent.Text
$mocks = @{
    'Assert-RunAsAdministrator' = 'function Assert-RunAsAdministrator {}'
    'Enable-Tls12' = 'function Enable-Tls12 {}'
    'Test-NetworkConnectivity' = 'function Test-NetworkConnectivity { return $true }'
    'Get-OsArch' = "function Get-OsArch { return 'x64' }"
    'Get-Release' = 'function Get-Release { param($TagName, $Arch) return $script:testRelease }'
    'Get-InstalledPwshVersion' = 'function Get-InstalledPwshVersion { return $script:testInstalledVersion }'
    'Get-ProgramFilesDirectory' = 'function Get-ProgramFilesDirectory { return $script:testRoot }'
    'Assert-NoProcessRunningFromDirectory' = 'function Assert-NoProcessRunningFromDirectory {
        param($Directory)
        if ($Directory -eq $script:busyDirectory) { throw "In use: $Directory" }
    }'
    'Update-MachinePathEntry' = 'function Update-MachinePathEntry {
        param($Directory, [switch]$Remove)
        if ($Remove) { $script:removedPaths += $Directory }
        else { $script:addedPaths += $Directory }
    }'
    'Show-RemainingPwshUserDirs' = 'function Show-RemainingPwshUserDirs {}'
    'Test-DiskSpace' = 'function Test-DiskSpace { param($Path, $RequiredMB) return $true }'
    'Save-VerifiedAsset' = 'function Save-VerifiedAsset { param($Asset, $ShaAsset, $DestinationDirectory, [switch]$SkipVerification) return $script:testZip }'
    'Get-SavedPath' = 'function Get-SavedPath { param($Scope) return $script:testSavedPath[$Scope] }'
}

foreach ($name in $mocks.Keys)
{
    $definition = $entry.Find({
            param($node)
            $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name
        }.GetNewClosure(), $true)
    if (-not $definition) { throw "Function not found: $name" }
    $source = $source.Replace($definition.Extent.Text, $mocks[$name])
}

$id = [guid]::NewGuid().ToString()
$script:testRoot = Join-Path -Path $env:TEMP -ChildPath "pwsh-upstall-marker-test-$id"
. ([scriptblock]::Create($source))

$installDir = Join-Path -Path $script:testRoot -ChildPath 'PowerShell\7'
$marker = Join-Path -Path $installDir -ChildPath '.pwsh-upstall'
$downloadDir = Join-Path -Path $script:testRoot -ChildPath 'downloads'
$script:testZip = Join-Path -Path $script:testRoot -ChildPath 'package.zip'
$script:testInstalledVersion = '7.7.0'
$script:addedPaths = @()
$script:removedPaths = @()
$script:busyDirectory = $null
$script:testSavedPath = @{ Machine = $installDir; User = '' }
$originalPath = $env:Path
$originalLocalAppData = $env:LOCALAPPDATA
$script:testRelease = [PSCustomObject]@{
    tag_name = 'v7.7.0'
    assets = @([PSCustomObject]@{
            name = 'PowerShell-7.7.0-win-x64.zip'
            browser_download_url = 'https://example.test/PowerShell-7.7.0-win-x64.zip'
        })
}
try
{
    $env:Path = $installDir
    New-Item -ItemType Directory -Force -Path $script:testRoot | Out-Null
    $packageDir = Join-Path -Path $script:testRoot -ChildPath 'package'
    New-Item -ItemType Directory -Path $packageDir | Out-Null
    Set-Content -LiteralPath (Join-Path $packageDir 'pwsh.exe') -Value 'new'
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::CreateFromDirectory($packageDir, $script:testZip)
    Invoke-PwshUpstallWindows -Force -OutDir $downloadDir -WhatIf
    if (Test-Path -LiteralPath $marker) { throw 'WhatIf created a marker.' }
    if ($script:addedPaths -or $script:removedPaths) { throw 'WhatIf updated PATH.' }

    New-Item -ItemType Directory -Force -Path $installDir | Out-Null
    Set-Content -LiteralPath (Join-Path $installDir 'pwsh.exe') -Value 'old'
    $failure = $null
    try { Invoke-PwshUpstallWindows -Force -OutDir $downloadDir }
    catch { $failure = $_.Exception.Message }
    if ($failure -notlike '*not managed by this script*') { throw "Unmanaged installation was not protected: $failure" }
    Remove-Item -LiteralPath $installDir -Recurse -Force

    $warnings = Invoke-PwshUpstallWindows -Force -OutDir $downloadDir 3>&1 | Join-TestOutput
    if ($warnings -match "When you type 'pwsh'|Other PowerShell installations") { throw "Warned about the only installation: $warnings" }
    $markerLines = @(Get-Content -LiteralPath $marker | Where-Object { $_.Trim() -and -not $_.Trim().StartsWith('#') })
    if ($markerLines.Count -ne 1 -or $markerLines[0] -ne '7.7.0') { throw 'Install did not create a marker.' }
    Set-Content -LiteralPath $marker -Value '8.0.0'
    $failure = $null
    try { Invoke-PwshUpstallWindows -Uninstall }
    catch { $failure = $_.Exception.Message }
    if ($failure -notlike '*Invalid PowerShell install marker*' -or -not (Test-Path -LiteralPath $installDir))
    {
        throw "Invalid marker did not prevent uninstall: $failure"
    }
    Set-Content -LiteralPath $marker -Value '7.7.0'
    $script:testRelease.tag_name = 'v7.7.1'
    $script:testInstalledVersion = '7.7.1'
    Invoke-PwshUpstallWindows -OutDir $downloadDir
    $markerLines = @(Get-Content -LiteralPath $marker | Where-Object { $_.Trim() -and -not $_.Trim().StartsWith('#') })
    if ($markerLines.Count -ne 1 -or $markerLines[0] -ne '7.7.1') { throw 'Upgrade did not replace the marker.' }
    if ((Get-Content -LiteralPath (Join-Path $installDir 'pwsh.exe') -Raw).Trim() -ne 'new') { throw 'Upgrade did not replace the package.' }
    if (Test-Path -LiteralPath "$installDir.pwsh-upstall-old") { throw 'Upgrade kept the previous package.' }
    if ($script:addedPaths.Count -ne 2 -or $script:removedPaths) { throw 'In-place upgrade should not remove the target PATH entry.' }

    $script:addedPaths = @()
    $olderDir = Join-Path -Path $script:testRoot -ChildPath 'PowerShell\6'
    $previewDir = Join-Path -Path $script:testRoot -ChildPath 'PowerShell\7-preview'
    $unmanagedDir = Join-Path -Path $script:testRoot -ChildPath 'PowerShell\8'
    New-Item -ItemType Directory -Path $olderDir, $unmanagedDir | Out-Null
    Set-Content -LiteralPath (Join-Path $olderDir '.pwsh-upstall') -Value '6.2.7'
    Set-Content -LiteralPath (Join-Path $unmanagedDir 'pwsh.exe') -Value 'unmanaged'
    $script:testRelease.tag_name = 'v7.8.0-preview.1'
    $script:testInstalledVersion = $null

    $dryRun = Invoke-PwshUpstallWindows -OutDir $downloadDir -WhatIf 3>&1 6>&1 | Join-TestOutput
    if ($dryRun -notmatch 'Would remove.*6\.2\.7' -or $dryRun -notmatch 'Would remove.*7\.7\.1') { throw 'WhatIf did not list previous versions.' }
    if ($dryRun -match [regex]::Escape((Join-Path $installDir 'pwsh.exe'))) { throw 'WhatIf warned about a managed installation it would remove.' }
    if ($dryRun -notmatch ([regex]::Escape((Join-Path $unmanagedDir 'pwsh.exe')) + ' \(not on PATH\)')) { throw "WhatIf did not warn about an unmanaged installation:`n$dryRun" }
    if ((Test-Path -LiteralPath $previewDir) -or $script:addedPaths -or $script:removedPaths) { throw 'WhatIf changed the installation.' }

    $script:busyDirectory = $installDir
    $failure = $null
    try { Invoke-PwshUpstallWindows -OutDir $downloadDir }
    catch { $failure = $_.Exception.Message }
    if ($failure -ne "In use: $installDir" -or (Test-Path -LiteralPath $previewDir)) { throw "Busy installation did not block the switch: $failure" }
    $script:busyDirectory = $null

    $validZip = $script:testZip
    $script:testZip = Join-Path -Path $script:testRoot -ChildPath 'empty.zip'
    [System.IO.Compression.ZipFile]::CreateFromDirectory($downloadDir, $script:testZip)
    $failure = $null
    try { Invoke-PwshUpstallWindows -OutDir $downloadDir }
    catch { $failure = $_.Exception.Message }
    if ($failure -notlike '*does not contain pwsh.exe*') { throw "Expected invalid ZIP to fail: $failure" }
    if (-not (Test-Path -LiteralPath $marker) -or -not (Test-Path -LiteralPath $olderDir) -or $script:addedPaths -or $script:removedPaths)
    {
        throw 'Previous installations changed before a successful install.'
    }

    $script:testZip = $validZip
    # The same version on PATH is not proof that the managed preview is installed.
    $script:testInstalledVersion = '7.8.0-preview.1'
    Invoke-PwshUpstallWindows -OutDir $downloadDir
    foreach ($previous in @($installDir, $olderDir))
    {
        if ((Test-Path -LiteralPath $previous) -or $previous -notin $script:removedPaths) { throw "Kept previous installation or PATH entry: $previous" }
    }
    if ($unmanagedDir -in $script:removedPaths) { throw 'Switching releases removed an unmanaged PATH entry.' }
    if (-not (Test-Path -LiteralPath (Join-Path $previewDir 'pwsh.exe')) -or $previewDir -notin $script:addedPaths -or $previewDir -in $script:removedPaths)
    {
        throw 'Preview installation or PATH entry is missing.'
    }

    $script:addedPaths = @()
    $script:removedPaths = @()
    New-Item -ItemType Directory -Path $installDir | Out-Null
    Set-Content -LiteralPath $marker -Value '7.7.1'
    Invoke-PwshUpstallWindows -OutDir $downloadDir
    if ((Test-Path -LiteralPath $installDir) -or $script:addedPaths -or $installDir -notin $script:removedPaths)
    {
        throw 'An already-current install should remove stale versions without reinstalling.'
    }
    if (-not (Test-Path -LiteralPath (Join-Path $unmanagedDir 'pwsh.exe')) -or $unmanagedDir -in $script:removedPaths)
    {
        throw 'Cleanup touched an unmanaged installation.'
    }

    $shadowDir = Join-Path -Path $script:testRoot -ChildPath 'shadow'
    $shadowPwsh = [regex]::Escape((Join-Path $shadowDir 'pwsh.exe'))
    New-Item -ItemType Directory -Path $shadowDir | Out-Null
    Set-Content -LiteralPath (Join-Path $shadowDir 'pwsh.exe') -Value 'shadow'
    $script:testSavedPath.Machine = $previewDir
    $env:Path = "$shadowDir;$previewDir"
    $warnings = Invoke-PwshUpstallWindows -OutDir $downloadDir 3>&1 6>$null | Join-TestOutput
    if ($warnings -notmatch "Current session PATH: When you type 'pwsh', Windows finds $shadowPwsh before PowerShell 7\.8\.0-preview\.1" -or $warnings -match 'Saved PATH')
    {
        throw "Misreported a session-only PATH conflict: $warnings"
    }

    $env:Path = "$previewDir;$shadowDir"
    $script:testSavedPath.Machine = "$shadowDir;$previewDir"
    $warnings = Invoke-PwshUpstallWindows -OutDir $downloadDir 3>&1 6>$null | Join-TestOutput
    if ($warnings -notmatch "Saved PATH: When you type 'pwsh', Windows finds $shadowPwsh" -or $warnings -match 'Current session PATH') { throw "Misreported a saved PATH conflict: $warnings" }

    $env:Path = "`"$shadowDir\`";$previewDir;$shadowDir"
    $warnings = Invoke-PwshUpstallWindows -OutDir $downloadDir 3>&1 6>$null | Join-TestOutput
    if ($warnings -notmatch "Current session PATH / Saved PATH: When you type 'pwsh', Windows finds $shadowPwsh" -or [regex]::Matches($warnings, $shadowPwsh).Count -ne 1)
    {
        throw "Did not combine duplicate PATH conflicts: $warnings"
    }

    $env:Path = $previewDir
    $script:testSavedPath.Machine = $previewDir
    $script:testSavedPath.User = $shadowDir
    $warnings = Invoke-PwshUpstallWindows -OutDir $downloadDir 3>&1 6>$null | Join-TestOutput
    if ($warnings -match "When you type 'pwsh'" -or $warnings -notmatch "$shadowPwsh \(Saved PATH\)") { throw "Misreported a later user PATH entry: $warnings" }

    $env:Path = "$previewDir;$shadowDir"
    $script:testSavedPath.Machine = ''
    $warnings = Invoke-PwshUpstallWindows -Force -WhatIf -OutDir $downloadDir 3>&1 6>$null | Join-TestOutput
    if ($warnings -notmatch "Current session PATH: When you type 'pwsh', Windows would find $shadowPwsh" -or $warnings -match 'Saved PATH' -or $env:Path -ne "$previewDir;$shadowDir")
    {
        throw "WhatIf did not preview the separate session and machine PATH updates: $warnings"
    }

    $env:LOCALAPPDATA = $script:testRoot
    $windowsApps = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps'
    New-Item -ItemType Directory -Path $windowsApps -Force | Out-Null
    $aliasPath = Join-Path $windowsApps 'pwsh.exe'
    New-Item -ItemType File -Path $aliasPath | Out-Null
    $script:testSavedPath.Machine = $previewDir
    $script:testSavedPath.User = $windowsApps
    $env:Path = "$windowsApps;$previewDir"
    $warnings = Invoke-PwshUpstallWindows -OutDir $downloadDir 3>&1 6>$null | Join-TestOutput
    if ($warnings -notmatch "Current session PATH: .* $([regex]::Escape($aliasPath)) \(app execution alias\) before PowerShell" -or
        $warnings -notmatch 'Microsoft Store.*App execution aliases')
    {
        throw "Missing guidance for an earlier Windows app execution alias: $warnings"
    }

    $env:Path = "$previewDir;$windowsApps"
    $warnings = Invoke-PwshUpstallWindows -OutDir $downloadDir 3>&1 6>$null | Join-TestOutput
    if ($warnings -notmatch '\(app execution alias\)' -or $warnings -match 'Microsoft Store|When you type')
    {
        throw "Misreported a later Windows app execution alias: $warnings"
    }

    Invoke-PwshUpstallWindows -Uninstall -WhatIf
    if (-not (Test-Path -LiteralPath $previewDir)) { throw 'WhatIf removed the installation.' }
    Invoke-PwshUpstallWindows -Uninstall
    if (Test-Path -LiteralPath $previewDir) { throw 'Uninstall did not remove the marked installation.' }
    if ($previewDir -notin $script:removedPaths) { throw 'Expected uninstall to remove the preview PATH entry.' }
    Write-Host 'Windows installation marker tests passed.'
}
finally
{
    $env:Path = $originalPath
    $env:LOCALAPPDATA = $originalLocalAppData
}
