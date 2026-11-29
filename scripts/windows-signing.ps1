# SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
#
# SPDX-License-Identifier: AGPL-3.0-or-later

param(
    [Parameter(Mandatory)]
    [ValidateSet('Prepare', 'Sign', 'Cleanup')]
    [string]$Action,
    [string[]]$FilePath
)

$ErrorActionPreference = 'Stop'

if (-not $env:RUNNER_TEMP) {
    throw 'RUNNER_TEMP is not configured.'
}
$signingDir = Join-Path $env:RUNNER_TEMP 'fluffychat-windows-signing'
$keystorePath = Join-Path $signingDir 'release.jks'
$pfxPath = Join-Path $signingDir 'signing.p12'
$rootMarkerPath = Join-Path $signingDir 'added-root.txt'

function Get-SignToolPath {
    $sdkBin = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\bin'
    if (Test-Path -LiteralPath $sdkBin -PathType Container) {
        $sdkVersions = Get-ChildItem -LiteralPath $sdkBin -Directory |
            Where-Object { $_.Name -match '^\d+\.\d+\.\d+\.\d+$' } |
            Sort-Object { [version]$_.Name } -Descending
        foreach ($sdkVersion in $sdkVersions) {
            $candidate = Join-Path $sdkVersion.FullName 'x64\signtool.exe'
            if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                return $candidate
            }
        }
    }
    $command = Get-Command signtool.exe -ErrorAction SilentlyContinue
    if ($command) {
        return $command.Source
    }
    throw 'SignTool was not found in the Windows SDK.'
}

if ($Action -eq 'Cleanup') {
    if (-not (Test-Path -LiteralPath $signingDir -PathType Container)) {
        return
    }
    $cleanupErrors = [System.Collections.Generic.List[string]]::new()
    if (Test-Path -LiteralPath $rootMarkerPath -PathType Leaf) {
        try {
            $rootThumbprint = [System.IO.File]::ReadAllText($rootMarkerPath).Trim()
            if ($rootThumbprint -notmatch '^[A-F0-9]{40}$') {
                throw 'The temporary root certificate record is invalid.'
            }
            $rootStore = [System.Security.Cryptography.X509Certificates.X509Store]::new('Root', 'LocalMachine')
            try {
                $rootStore.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadWrite)
                $matches = $rootStore.Certificates.Find(
                    [System.Security.Cryptography.X509Certificates.X509FindType]::FindByThumbprint,
                    $rootThumbprint,
                    $false
                )
                foreach ($certificate in $matches) {
                    $rootStore.Remove($certificate)
                    $certificate.Dispose()
                }
            } finally {
                $rootStore.Close()
            }
            Remove-Item -LiteralPath $rootMarkerPath
        } catch {
            $cleanupErrors.Add($_.Exception.Message)
        }
    }
    foreach ($temporaryFile in @($keystorePath, $pfxPath)) {
        try {
            if (Test-Path -LiteralPath $temporaryFile -PathType Leaf) {
                Remove-Item -LiteralPath $temporaryFile
            }
        } catch {
            $cleanupErrors.Add($_.Exception.Message)
        }
    }
    if ($cleanupErrors.Count -gt 0) {
        throw "Windows signing cleanup failed: $($cleanupErrors -join '; ')"
    }
    Remove-Item -LiteralPath $signingDir
    return
}

if (-not $env:ANDROID_KEYSTORE_PASSWORD) {
    throw 'ANDROID_KEYSTORE_PASSWORD is not configured.'
}

if ($Action -eq 'Sign') {
    if (-not $FilePath -or -not $env:WINDOWS_SIGNING_PFX -or
        -not $env:WINDOWS_SIGNING_THUMBPRINT -or -not $env:WINDOWS_SIGNTOOL_PATH) {
        throw 'The files or prepared Windows signing identity are not configured.'
    }
    if (-not (Test-Path -LiteralPath $env:WINDOWS_SIGNING_PFX -PathType Leaf) -or
        -not (Test-Path -LiteralPath $env:WINDOWS_SIGNTOOL_PATH -PathType Leaf)) {
        throw 'The prepared Windows signing identity or SignTool is missing.'
    }
    foreach ($target in $FilePath) {
        $targetPath = (Get-Item -LiteralPath $target).FullName
        & $env:WINDOWS_SIGNTOOL_PATH sign /f $env:WINDOWS_SIGNING_PFX `
            /p $env:ANDROID_KEYSTORE_PASSWORD /sha1 $env:WINDOWS_SIGNING_THUMBPRINT `
            /fd SHA256 /tr http://timestamp.digicert.com /td SHA256 $targetPath
        if ($LASTEXITCODE -ne 0) {
            throw "SignTool could not sign $targetPath (exit code $LASTEXITCODE)."
        }
        & $env:WINDOWS_SIGNTOOL_PATH verify /pa /all /v $targetPath
        if ($LASTEXITCODE -ne 0) {
            throw "SignTool could not verify $targetPath (exit code $LASTEXITCODE)."
        }
        $signature = Get-AuthenticodeSignature -LiteralPath $targetPath
        if ($signature.Status -ne 'Valid' -or
            $signature.SignerCertificate.Thumbprint -ne $env:WINDOWS_SIGNING_THUMBPRINT -or
            -not $signature.TimeStamperCertificate) {
            throw "The signature, timestamp, or signing identity is invalid for $targetPath."
        }
    }
    return
}

if (-not $env:ANDROID_KEYSTORE_BASE64 -or -not $env:GITHUB_ENV) {
    throw 'ANDROID_KEYSTORE_BASE64 or GITHUB_ENV is not configured.'
}
$signToolPath = Get-SignToolPath
$keytoolPath = (Get-Command keytool.exe -ErrorAction Stop).Source
New-Item -ItemType Directory -Path $signingDir | Out-Null
[System.IO.File]::WriteAllBytes($keystorePath, [Convert]::FromBase64String($env:ANDROID_KEYSTORE_BASE64))
$keystoreInfo = & $keytoolPath '-J-Duser.language=en' '-J-Duser.country=US' -list -v `
    -keystore $keystorePath -storepass:env ANDROID_KEYSTORE_PASSWORD 2>&1
if ($LASTEXITCODE -ne 0) {
    $keytoolError = ($keystoreInfo | Select-Object -Last 3) -join [Environment]::NewLine
    throw "Unable to inspect the Android keystore (exit code $LASTEXITCODE): $keytoolError"
}
$keyAlias = $null
$currentAlias = $null
foreach ($line in $keystoreInfo) {
    if ($line -match '^Alias name: (.+)$') {
        $currentAlias = $Matches[1]
    }
    if ($line -match '^Entry type: PrivateKeyEntry\s*$') {
        $keyAlias = $currentAlias
        break
    }
}
$keystoreInfo = $null
if (-not $keyAlias) {
    throw 'No signing private key was found in the Android keystore.'
}
& $keytoolPath '-J-Dkeystore.pkcs12.certProtectionAlgorithm=PBEWithSHA1AndDESede' `
    '-J-Dkeystore.pkcs12.keyProtectionAlgorithm=PBEWithSHA1AndDESede' `
    '-J-Dkeystore.pkcs12.macAlgorithm=HmacPBESHA1' -importkeystore -noprompt `
    -srckeystore $keystorePath -srcalias $keyAlias `
    -srcstorepass:env ANDROID_KEYSTORE_PASSWORD -srckeypass:env ANDROID_KEYSTORE_PASSWORD `
    -destkeystore $pfxPath -deststoretype PKCS12 `
    -deststorepass:env ANDROID_KEYSTORE_PASSWORD -destkeypass:env ANDROID_KEYSTORE_PASSWORD
if ($LASTEXITCODE -ne 0) {
    throw 'Unable to convert the Android signing identity to PKCS#12.'
}

$certificates = [System.Security.Cryptography.X509Certificates.X509Certificate2Collection]::new()
try {
    $certificates.Import($pfxPath, $env:ANDROID_KEYSTORE_PASSWORD,
        [System.Security.Cryptography.X509Certificates.X509KeyStorageFlags]::EphemeralKeySet)
    $signingCertificates = @($certificates | Where-Object { $_.HasPrivateKey })
    if ($signingCertificates.Count -ne 1) {
        throw 'Expected one signing private key in the temporary PKCS#12 identity.'
    }
    $signingCertificate = $signingCertificates[0]
    $codeSigningUsage = @($signingCertificate.Extensions | Where-Object {
        $_ -is [System.Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension]
    } | ForEach-Object { $_.EnhancedKeyUsages } | Where-Object { $_.Value -eq '1.3.6.1.5.5.7.3.3' })
    if ($codeSigningUsage.Count -eq 0) {
        throw 'The existing signing certificate does not allow code signing.'
    }
    if ([DateTime]::Now -lt $signingCertificate.NotBefore -or
        [DateTime]::Now -gt $signingCertificate.NotAfter) {
        throw 'The existing signing certificate is outside its validity period.'
    }
    $rootCertificates = @($certificates | Where-Object {
        $_.Subject -eq $_.Issuer -and @($_.Extensions | Where-Object {
            $_ -is [System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension] -and
            $_.CertificateAuthority
        }).Count -gt 0
    })
    if ($rootCertificates.Count -ne 1) {
        throw 'Expected one private root CA in the signing certificate chain.'
    }
    $rootCertificate = $rootCertificates[0]
    # Machine trust avoids an interactive root import prompt on the elevated CI runner.
    $rootStore = [System.Security.Cryptography.X509Certificates.X509Store]::new('Root', 'LocalMachine')
    try {
        $rootStore.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadWrite)
        $existingRoots = $rootStore.Certificates.Find(
            [System.Security.Cryptography.X509Certificates.X509FindType]::FindByThumbprint,
            $rootCertificate.Thumbprint,
            $false
        )
        if ($existingRoots.Count -eq 0) {
            [System.IO.File]::WriteAllText($rootMarkerPath, $rootCertificate.Thumbprint)
            $rootStore.Add($rootCertificate)
        }
        foreach ($existingRoot in $existingRoots) {
            $existingRoot.Dispose()
        }
    } finally {
        $rootStore.Close()
    }
    $chain = [System.Security.Cryptography.X509Certificates.X509Chain]::new()
    try {
        $chain.ChainPolicy.RevocationMode = [System.Security.Cryptography.X509Certificates.X509RevocationMode]::NoCheck
        $chain.ChainPolicy.ExtraStore.AddRange($certificates)
        $chain.ChainPolicy.ApplicationPolicy.Add([System.Security.Cryptography.Oid]::new('1.3.6.1.5.5.7.3.3'))
        if (-not $chain.Build($signingCertificate)) {
            throw 'The existing certificate chain is not valid for code signing.'
        }
    } finally {
        $chain.Dispose()
    }
    [System.IO.File]::AppendAllLines($env:GITHUB_ENV, [string[]]@(
        "WINDOWS_SIGNING_PFX=$pfxPath",
        "WINDOWS_SIGNING_THUMBPRINT=$($signingCertificate.Thumbprint)",
        "WINDOWS_SIGNTOOL_PATH=$signToolPath"
    ), [System.Text.UTF8Encoding]::new($false))
} finally {
    foreach ($certificate in $certificates) {
        $certificate.Dispose()
    }
}
Remove-Item -LiteralPath $keystorePath
