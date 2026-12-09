$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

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
    'Assert-NoProcessRunningFromDirectory' = 'function Assert-NoProcessRunningFromDirectory { param($Directory) }'
    'Update-MachinePathEntry' = 'function Update-MachinePathEntry { param($Directory, [switch]$Remove) $script:pathChanges++ }'
    'Show-RemainingPwshUserDirs' = 'function Show-RemainingPwshUserDirs {}'
    'Test-DiskSpace' = 'function Test-DiskSpace { param($Path, $RequiredMB) return $true }'
    'Save-VerifiedAsset' = 'function Save-VerifiedAsset { param($Asset, $ShaAsset, $DestinationDirectory, [switch]$SkipVerification) return $script:testZip }'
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
$script:pathChanges = 0
$script:testRelease = [PSCustomObject]@{
    tag_name = 'v7.7.0'
    assets = @([PSCustomObject]@{
            name = 'PowerShell-7.7.0-win-x64.zip'
            browser_download_url = 'https://example.test/PowerShell-7.7.0-win-x64.zip'
        })
}
try
{
    New-Item -ItemType Directory -Force -Path $script:testRoot | Out-Null
    $packageDir = Join-Path -Path $script:testRoot -ChildPath 'package'
    New-Item -ItemType Directory -Path $packageDir | Out-Null
    Set-Content -LiteralPath (Join-Path $packageDir 'pwsh.exe') -Value 'new'
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::CreateFromDirectory($packageDir, $script:testZip)
    Invoke-PwshUpstallWindows -Force -OutDir $downloadDir -WhatIf
    if (Test-Path -LiteralPath $marker) { throw 'WhatIf created a marker.' }
    if ($script:pathChanges) { throw 'WhatIf updated PATH.' }

    New-Item -ItemType Directory -Force -Path $installDir | Out-Null
    Set-Content -LiteralPath (Join-Path $installDir 'pwsh.exe') -Value 'old'
    $failure = $null
    try { Invoke-PwshUpstallWindows -Force -OutDir $downloadDir }
    catch { $failure = $_.Exception.Message }
    if ($failure -notlike '*not managed by this script*') { throw "Unmanaged installation was not protected: $failure" }
    Remove-Item -LiteralPath $installDir -Recurse -Force

    Invoke-PwshUpstallWindows -Force -OutDir $downloadDir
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
    Invoke-PwshUpstallWindows -Force -OutDir $downloadDir
    $markerLines = @(Get-Content -LiteralPath $marker | Where-Object { $_.Trim() -and -not $_.Trim().StartsWith('#') })
    if ($markerLines.Count -ne 1 -or $markerLines[0] -ne '7.7.1') { throw 'Upgrade did not replace the marker.' }
    if ((Get-Content -LiteralPath (Join-Path $installDir 'pwsh.exe') -Raw).Trim() -ne 'new') { throw 'Upgrade did not replace the package.' }

    Invoke-PwshUpstallWindows -Uninstall -WhatIf
    if (-not (Test-Path -LiteralPath $marker)) { throw 'WhatIf removed the installation.' }
    Invoke-PwshUpstallWindows -Uninstall
    if (Test-Path -LiteralPath $installDir) { throw 'Uninstall did not remove the marked installation.' }
    if ($script:pathChanges -ne 3) { throw 'Expected PATH updates for install, upgrade, and uninstall only.' }
    Write-Host 'Windows installation marker tests passed.'
}
finally
{
    if (Test-Path -LiteralPath $script:testRoot) { Remove-Item -LiteralPath $script:testRoot -Recurse -Force }
}
