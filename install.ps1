# PortDive pd Windows installer
# Use -Public for anonymous download from the published release.
# Without -Public the installer uses an authenticated GitHub CLI session.
[CmdletBinding()]
param([switch]$VerifyOnly, [switch]$Public)

function Assert-PdWindowsX64 {
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
        throw 'This installer requires Windows. Use install.sh on macOS or Linux.'
    }
    $architecture = $null
    if ('System.Runtime.InteropServices.RuntimeInformation' -as [type]) {
        $architecture = [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString()
    } elseif ($env:PROCESSOR_ARCHITEW6432) {
        $architecture = $env:PROCESSOR_ARCHITEW6432
    } else {
        $architecture = $env:PROCESSOR_ARCHITECTURE
    }
    if ($architecture -notin @('X64', 'AMD64')) {
        throw 'This release contains a Windows x86_64 build only.'
    }
}

function Get-PdReleaseArchive {
    param([string]$Tag, [string]$Asset, [string]$Directory)
    $gh = Get-Command gh -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $gh) {
        throw 'GitHub CLI (gh) is required. Install it and sign in to github.com with gh auth login.'
    }
    # Control stderr and exit handling without printing credential or HTTP context.
    $ErrorActionPreference = 'Continue'
    $PSNativeCommandUseErrorActionPreference = $false
    & $gh.Path release download $Tag --repo 'github.com/portdive/pd-releases' --pattern $Asset --dir $Directory *> $null
    $downloadExit = $LASTEXITCODE
    if ($downloadExit -ne 0) {
        throw 'Could not download the portdive release. Check gh auth status --hostname github.com and asset availability.'
    }
    return (Join-Path $Directory $Asset)
}

function Get-PdPublicReleaseArchive {
    param([string]$Destination)
    $uri = [Uri]'https://github.com/portdive/pd-releases/releases/download/pd-v0.16.1-alpha.3/portdive-pd-windows-x86_64.zip'
    # Ignore ambient request defaults so public mode never inherits auth or a session.
    $PSDefaultParameterValues = @{}
    try {
        $null = Invoke-WebRequest -Uri $uri -Method Get -UseBasicParsing -OutFile $Destination -ErrorAction Stop
    } catch {
        throw 'Could not download the public portdive release. Check that the tag and asset are published.'
    }
    return $Destination
}

function Open-PdVerifiedArchive {
    param([string]$Archive, [string]$ExpectedSha256)
    $file = Get-Item -LiteralPath $Archive -Force -ErrorAction Stop
    if ($file.PSIsContainer -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'The downloaded asset must be a regular file.'
    }
    if ((Get-FileHash -LiteralPath $Archive -Algorithm SHA256 -ErrorAction Stop).Hash -ine $ExpectedSha256) {
        throw 'Windows release SHA-256 mismatch. Installation stopped before extraction.'
    }
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem -ErrorAction Stop
    $zip = [IO.Compression.ZipFile]::OpenRead($Archive)
    try {
        if ($zip.Entries.Count -ne 1 -or $zip.Entries[0].FullName -cne 'pd.exe' -or
                $zip.Entries[0].Length -le 0) {
            throw 'The verified release must contain one nonempty root entry named pd.exe.'
        }
        return $zip
    } catch {
        $zip.Dispose()
        throw
    }
}

function Copy-PdArchiveExecutable {
    param([IO.Compression.ZipArchive]$Archive, [string]$Destination)
    $inputFile = $Archive.Entries[0].Open()
    try {
        $outputFile = [IO.File]::Open($Destination, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try {
            $inputFile.CopyTo($outputFile)
        } finally {
            $outputFile.Dispose()
        }
    } finally {
        $inputFile.Dispose()
    }
}

function Assert-PdLocalItem {
    param([string]$Path, [switch]$Directory)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($item -and (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
            ($item.PSIsContainer -ne $Directory.IsPresent))) {
        throw 'The per-user portdive install path contains an unexpected file, directory, or link.'
    }
}

function Install-PdExecutable {
    param([string]$Source, [string]$LocalAppData)
    $product = Join-Path $LocalAppData 'PortDive'
    $bin = Join-Path $product 'bin'
    $destination = Join-Path $bin 'pd.exe'
    foreach ($path in @($product, $bin)) {
        Assert-PdLocalItem -Path $path -Directory
        [void][IO.Directory]::CreateDirectory($path)
        Assert-PdLocalItem -Path $path -Directory
    }
    Assert-PdLocalItem -Path $destination
    if ([IO.File]::Exists($destination) -and
            (Get-FileHash -LiteralPath $Source -Algorithm SHA256).Hash -eq
            (Get-FileHash -LiteralPath $destination -Algorithm SHA256).Hash) {
        return $destination
    }

    $candidate = Join-Path $bin ('.pd-' + [Guid]::NewGuid().ToString('N') + '.tmp')
    try {
        # Stage on the destination volume so replacing an old executable is atomic.
        [IO.File]::Copy($Source, $candidate, $false)
        Assert-PdLocalItem -Path $destination
        if ([IO.File]::Exists($destination)) {
            [IO.File]::Replace($candidate, $destination, [NullString]::Value)
        } else {
            [IO.File]::Move($candidate, $destination)
        }
    } catch {
        throw 'Could not replace the per-user pd.exe. Close any running pd process and retry.'
    } finally {
        if ([IO.File]::Exists($candidate)) { [IO.File]::Delete($candidate) }
    }
    return $destination
}

function Get-PdPathWithDirectory {
    param([AllowEmptyString()][string]$PathValue, [string]$Directory)
    if ($Directory.Contains(';')) {
        throw 'The per-user portdive directory contains a character that cannot be added to PATH.'
    }
    $expected = [IO.Path]::GetFullPath($Directory).TrimEnd([char[]]@('\', '/'))
    foreach ($entry in $PathValue.Split(';')) {
        $expanded = [Environment]::ExpandEnvironmentVariables($entry.Trim().Trim('"'))
        try {
            if (-not [IO.Path]::IsPathRooted($expanded)) { continue }
            $expanded = [IO.Path]::GetFullPath($expanded).TrimEnd([char[]]@('\', '/'))
        } catch {
            continue  # Preserve invalid or unexpanded entries exactly as stored.
        }
        if ([string]::Equals($expanded, $expected, [StringComparison]::OrdinalIgnoreCase)) {
            return $PathValue
        }
    }
    if ([string]::IsNullOrEmpty($PathValue)) { return $Directory }
    if ($PathValue.EndsWith(';')) { return $PathValue + $Directory }
    return $PathValue + ';' + $Directory
}

function Update-PdUserPath {
    param([string]$Directory)
    $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Environment')
    try {
        $raw = $key.GetValue('Path', $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        $kind = [Microsoft.Win32.RegistryValueKind]::String
        if ($null -ne $raw) {
            $kind = $key.GetValueKind('Path')
            if ($kind -notin @([Microsoft.Win32.RegistryValueKind]::String, [Microsoft.Win32.RegistryValueKind]::ExpandString)) {
                throw 'The existing user PATH is not a supported registry string.'
            }
        }
        $userPath = Get-PdPathWithDirectory -PathValue ([string]$raw) -Directory $Directory
        $processPath = Get-PdPathWithDirectory -PathValue ([string]$env:Path) -Directory $Directory
        if ($userPath.Length -ge 32767 -or $processPath.Length -ge 32767) {
            throw 'PATH is too long to add the per-user portdive directory.'
        }
        if ($userPath -cne [string]$raw) {
            $key.SetValue('Path', $userPath, $kind)
        }
        $env:Path = $processPath
    } finally {
        if ($key) { $key.Dispose() }
    }
}

function Invoke-PdInstaller {
    param([switch]$VerifyOnly, [switch]$Public)

    $ErrorActionPreference = 'Stop'
    $Tag = 'pd-v0.16.1-alpha.3'
    $Asset = 'portdive-pd-windows-x86_64.zip'
    # Official SHA-256 value for the published release asset.
    $ExpectedSha256 = 'a961605076754c4c1cd0636a1f2657403ecd84dd6a8b299d0879a867fcf9e03b'

    Assert-PdWindowsX64
    $localAppData = $null
    if (-not $VerifyOnly) {
        $localAppData = [Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)
        if (-not $localAppData -or -not [IO.Path]::IsPathRooted($localAppData) -or $localAppData.Contains(';')) {
            throw 'Windows did not provide a usable per-user LocalAppData install directory.'
        }
    }

    $directory = Join-Path ([IO.Path]::GetTempPath()) ('portdive-pd-' + [Guid]::NewGuid().ToString('N'))
    [void](New-Item -ItemType Directory -Path $directory -ErrorAction Stop)
    $downloadPath = Join-Path $directory $Asset
    $executable = Join-Path $directory 'pd.exe'
    try {
        $package = if ($Public) {
            Get-PdPublicReleaseArchive -Destination $downloadPath
        } else {
            Get-PdReleaseArchive -Tag $Tag -Asset $Asset -Directory $directory
        }
        $zip = Open-PdVerifiedArchive -Archive $package -ExpectedSha256 $ExpectedSha256
        try {
            if ($VerifyOnly) {
                Write-Host "Verified $Tag Windows x86_64 release."
                return
            }
            Copy-PdArchiveExecutable -Archive $zip -Destination $executable
        } finally {
            $zip.Dispose()
        }
        $installed = Install-PdExecutable -Source $executable -LocalAppData $localAppData
        try {
            Update-PdUserPath -Directory ([IO.Path]::GetDirectoryName($installed))
        } catch {
            throw "pd.exe is installed at $installed, but user PATH could not be updated. Run it at that location or retry after reviewing PATH."
        }
        Write-Host "Installed $Tag at $installed"
        Write-Host 'PATH is updated for this shell and in your user settings.'
    } finally {
        # Clean the two expected staging files without recursing into unexpected contents.
        foreach ($path in @($downloadPath, $executable)) {
            Remove-Item -LiteralPath $path -ErrorAction SilentlyContinue
        }
        try {
            [IO.Directory]::Delete($directory, $false)
        } catch {
            Write-Verbose 'The temporary staging directory could not be removed.'
        }
    }
}

# Dot-sourcing makes the installer helpers available to the offline smoke tests.
if ($MyInvocation.InvocationName -ne '.') {
    Invoke-PdInstaller -VerifyOnly:$VerifyOnly -Public:$Public
}
