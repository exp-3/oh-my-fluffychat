# SPDX-FileCopyrightText: 2019-Present Christian Kußowski
# SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat and Oh-My-FluffyChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# Packages an existing `flutter build windows` output into an installer
# (build/windows/installer/fluffychat-windows-x64-setup.exe).
param(
    [ValidateSet("Release", "Debug")]
    [string]$BuildMode = "Release",
    [string]$AppVersion,
    [switch]$Sign
)

$ErrorActionPreference = "Stop"

$buildDir = "build\windows\x64\runner\$BuildMode"
if (-not (Test-Path "$buildDir\fluffychat.exe")) {
    throw "No Windows build found in $buildDir. Run 'flutter build windows' first."
}

$version = $AppVersion
if ([string]::IsNullOrEmpty($version)) {
    $version = ((Select-String -Path pubspec.yaml -Pattern '^version:\s*(.+)$').Matches[0].Groups[1].Value -split '\+')[0].Trim()
}
if ($version -cnotmatch '\A[0-9]+\.[0-9]+\.[0-9]+(?:\.[0-9]+)?\z') {
    throw "The Windows package version must contain three or four numeric components."
}
foreach ($component in $version.Split('.')) {
    $numericComponent = 0
    if (-not [int]::TryParse($component, [ref]$numericComponent) -or $numericComponent -gt 65535) {
        throw "Windows package version components must be between 0 and 65535."
    }
}

# Ship the Visual C++ runtime next to the executable, as it is not
# installed on every Windows machine.
foreach ($dll in @("msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll")) {
    Copy-Item "$env:SystemRoot\System32\$dll" $buildDir -Force
}

$isccArguments = @("/DAppVersion=$version", "/DBuildDir=..\$buildDir")
if ($Sign) {
    $signingScript = Join-Path $PSScriptRoot "windows-signing.ps1"
    & $signingScript -Action Sign -FilePath (Join-Path $buildDir "fluffychat.exe")
    $bundleBinaries = Get-ChildItem -LiteralPath $buildDir -File -Recurse |
        Where-Object { $_.Extension -in @(".exe", ".dll") -and $_.Name -ne "fluffychat.exe" }
    foreach ($binary in $bundleBinaries) {
        $signature = Get-AuthenticodeSignature -LiteralPath $binary.FullName
        if ($signature.Status -eq "NotSigned") {
            & $signingScript -Action Sign -FilePath $binary.FullName
            continue
        }
        if ($signature.Status -ne "Valid") {
            throw "The existing signature on $($binary.FullName) is not valid: $($signature.Status)"
        }
        Write-Output "Keeping the existing signature on $($binary.Name)."
    }
    $pwshPath = (Get-Command pwsh -CommandType Application -ErrorAction Stop).Source
    $isccArguments += "/DSignWindowsRelease=1"
    $isccArguments += '/SFluffyChatSign=$q{0}$q -NoLogo -NoProfile -NonInteractive -File $q{1}$q -Action Sign -FilePath $f' -f $pwshPath, $signingScript
}

$iscc = Get-ChildItem "${env:ProgramFiles(x86)}\Inno Setup*\ISCC.exe", "$env:ProgramFiles\Inno Setup*\ISCC.exe" -ErrorAction SilentlyContinue |
    Select-Object -First 1
if (-not $iscc) {
    throw "Inno Setup not found. Install it with 'choco install innosetup'."
}

& $iscc.FullName @isccArguments windows\installer.iss
if ($LASTEXITCODE -ne 0) {
    throw "Inno Setup failed with exit code $LASTEXITCODE"
}

if ($Sign) {
    $installerPath = "build\windows\installer\fluffychat-windows-x64-setup.exe"
    $installerSignature = Get-AuthenticodeSignature -LiteralPath $installerPath
    if ($installerSignature.Status -ne "Valid" -or
        $installerSignature.SignerCertificate.Thumbprint -ne $env:WINDOWS_SIGNING_THUMBPRINT -or
        -not $installerSignature.TimeStamperCertificate) {
        throw "The Windows installer does not have the configured valid signature and timestamp."
    }
}

$sevenZip = "$env:ProgramFiles\7-Zip\7z.exe"
if (-not (Test-Path -LiteralPath $sevenZip -PathType Leaf)) {
    throw "7-Zip not found. Install it with 'choco install 7zip'."
}

$archivePath = "build\windows\installer\fluffychat-windows-x64.7z"
if (Test-Path -LiteralPath $archivePath) {
    Remove-Item -LiteralPath $archivePath
}

& $sevenZip a -t7z $archivePath "$buildDir\*"
if ($LASTEXITCODE -ne 0) {
    throw "7-Zip failed with exit code $LASTEXITCODE"
}
