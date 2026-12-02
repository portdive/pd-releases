$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'install.ps1')
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function Assert-Throws {
    param([scriptblock]$Action, [string]$MessagePattern)
    try { & $Action | Out-Null } catch {
        if ($_.Exception.Message -like $MessagePattern) { return }
        throw
    }
    throw "Expected an error matching $MessagePattern"
}

function New-TestArchive {
    param([string]$Path, [string[]]$Names)
    $archive = [IO.Compression.ZipFile]::Open($Path, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($name in $Names) {
            $entry = $archive.CreateEntry($name)
            $stream = $entry.Open()
            try { $stream.WriteByte(80); $stream.WriteByte(68) } finally { $stream.Dispose() }
        }
    } finally {
        $archive.Dispose()
    }
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

$root = Join-Path ([IO.Path]::GetTempPath()) ('pd-test-' + [Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($root)
try {
    $good = Join-Path $root 'good.zip'
    $goodHash = New-TestArchive -Path $good -Names @('pd.exe')
    $badBytes = Join-Path $root 'not-a-zip.zip'
    [IO.File]::WriteAllText($badBytes, 'test bytes')
    Assert-Throws { Open-PdVerifiedArchive -Archive $badBytes -ExpectedSha256 $goodHash } '*SHA-256 mismatch*'

    $invalidEntryNames = @(
        @{ Name = 'in-subdirectory'; Entries = @('bin/pd.exe') },
        @{ Name = 'case-mismatch'; Entries = @('PD.EXE') },
        @{ Name = 'traversal'; Entries = @('../pd.exe') },
        @{ Name = 'duplicates'; Entries = @('pd.exe', 'pd.exe') },
        @{ Name = 'extra-member'; Entries = @('pd.exe', 'other.exe') }
    )
    foreach ($case in $invalidEntryNames) {
        $archivePath = Join-Path $root ($case.Name + '.zip')
        $hash = New-TestArchive -Path $archivePath -Names $case.Entries
        Assert-Throws { Open-PdVerifiedArchive -Archive $archivePath -ExpectedSha256 $hash } '*one nonempty root entry*'
    }

    $binary = Join-Path $root 'extracted.exe'
    $zip = Open-PdVerifiedArchive -Archive $good -ExpectedSha256 $goodHash
    try { Copy-PdArchiveExecutable -Archive $zip -Destination $binary } finally { $zip.Dispose() }
    Assert-True -Condition (([IO.File]::ReadAllBytes($binary) -join ',') -ceq '80,68') -Message 'The controlled extraction differed.'

    $installed = Install-PdExecutable -Source $binary -LocalAppData $root
    $expectedDirectory = Join-Path (Join-Path $root 'PortDive') 'bin'
    Assert-True -Condition ($installed -ceq (Join-Path $expectedDirectory 'pd.exe')) -Message 'The install path differed.'
    $fixedTime = [datetime]::SpecifyKind([datetime]'2020-01-02T03:04:05', [DateTimeKind]::Utc)
    [IO.File]::SetLastWriteTimeUtc($installed, $fixedTime)
    $again = Install-PdExecutable -Source $binary -LocalAppData $root
    Assert-True -Condition ($again -ceq $installed -and [IO.File]::GetLastWriteTimeUtc($installed) -eq $fixedTime) -Message 'An identical installation was replaced.'
    [IO.File]::WriteAllText($installed, 'previous fixture')
    $updated = Install-PdExecutable -Source $binary -LocalAppData $root
    Assert-True -Condition ($updated -ceq $installed -and (([IO.File]::ReadAllBytes($installed) -join ',') -ceq '80,68')) -Message 'The existing executable was not replaced.'

    $oldPath = 'original;;another;'
    $newPath = Get-PdPathWithDirectory -PathValue $oldPath -Directory $expectedDirectory
    Assert-True -Condition ($newPath -ceq ($oldPath + $expectedDirectory)) -Message 'Original PATH entries were modified.'
    $quoted = '"' + $expectedDirectory + '\\"'
    Assert-True -Condition ((Get-PdPathWithDirectory -PathValue $quoted -Directory $expectedDirectory) -ceq $quoted) -Message 'An equivalent PATH entry was duplicated.'
    Assert-Throws { Get-PdPathWithDirectory -PathValue '' -Directory ($expectedDirectory + ';invalid') } '*cannot be added to PATH*'

    # A failed authenticated CLI request can return text on either native stream.
    $savedPath = $env:Path
    $fakeCli = Join-Path $root 'fake-gh'
    [void][IO.Directory]::CreateDirectory($fakeCli)
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        $ghPath = Join-Path $fakeCli 'gh.cmd'
        [IO.File]::WriteAllLines($ghPath, @('@echo off', 'echo fake-download-stdout', 'echo fake-download-stderr 1>&2', 'exit /b 13'))
    } else {
        $ghPath = Join-Path $fakeCli 'gh'
        [IO.File]::WriteAllLines($ghPath, @('#!/bin/sh', 'echo fake-download-stdout', 'echo fake-download-stderr >&2', 'exit 13'))
        & chmod u+x $ghPath
    }
    try {
        $env:Path = $fakeCli + [IO.Path]::PathSeparator + $savedPath
        $downloadOutput = @(
            & {
                try {
                    Get-PdReleaseArchive -Tag 'fixture' -Asset 'fixture.zip' -Directory $root
                } catch {
                    $_.Exception.Message
                }
            } *>&1
        )
        Assert-True -Condition ($downloadOutput.Count -eq 1 -and $downloadOutput[0] -like 'Could not download the portdive release.*') -Message 'The failed native CLI request emitted unexpected output.'
    } finally {
        $env:Path = $savedPath
    }

    # Exercise the actual verify-only control flow with an offline release fixture.
    & {
        $verifiedOpen = ${function:Open-PdVerifiedArchive}
        function Assert-PdWindowsX64 {}
        function Get-PdReleaseArchive {
            param($Tag, $Asset, $Directory)
            Assert-True -Condition ($Tag -ceq 'pd-v0.16.1-alpha.3') -Message 'The release tag differed.'
            $fixture = Join-Path $Directory $Asset
            [IO.File]::Copy($good, $fixture)
            $script:verifyStage = $Directory
            return $fixture
        }
        function Open-PdVerifiedArchive {
            param($Archive, $ExpectedSha256)
            Assert-True -Condition ($ExpectedSha256 -ceq 'a961605076754c4c1cd0636a1f2657403ecd84dd6a8b299d0879a867fcf9e03b') -Message 'The trusted Windows checksum pin differed.'
            return & $verifiedOpen -Archive $Archive -ExpectedSha256 $goodHash
        }
        function Copy-PdArchiveExecutable { throw 'VerifyOnly attempted extraction.' }
        function Install-PdExecutable { throw 'VerifyOnly attempted installation.' }
        function Update-PdUserPath { throw 'VerifyOnly attempted to change PATH.' }
        Invoke-PdInstaller -VerifyOnly
        Assert-True -Condition (-not (Test-Path -LiteralPath $script:verifyStage)) -Message 'VerifyOnly left staging files.'

        function Get-PdReleaseArchive { throw 'Public mode attempted to use gh.' }
        function Invoke-WebRequest {
            [CmdletBinding()]
            param([Uri]$Uri, [string]$Method, [switch]$UseBasicParsing, [string]$OutFile, [hashtable]$Headers)
            $script:publicRequest = $PSBoundParameters
            Assert-True -Condition ($Uri.AbsoluteUri -ceq 'https://github.com/portdive/pd-releases/releases/download/pd-v0.16.1-alpha.3/portdive-pd-windows-x86_64.zip') -Message 'The public archive URL differed.'
            Assert-True -Condition ($Method -ceq 'Get' -and $UseBasicParsing -and -not $PSBoundParameters.ContainsKey('Headers')) -Message 'The public request was not anonymous.'
            Assert-True -Condition ((Split-Path -Leaf $OutFile) -ceq 'portdive-pd-windows-x86_64.zip') -Message 'The public archive filename differed.'
            $script:verifyStage = Split-Path -Parent $OutFile
            [IO.File]::Copy($publicFixture, $OutFile)
            if ($failPublicRequest) { throw 'fixture HTTP error body' }
        }
        $PSDefaultParameterValues = @{ 'Invoke-WebRequest:Headers' = @{ Authorization = 'synthetic-only' } }
        $publicFixture = $good
        $failPublicRequest = $false
        Invoke-PdInstaller -VerifyOnly -Public
        Assert-True -Condition ($null -ne $script:publicRequest) -Message 'Public mode skipped anonymous transport.'
        Assert-True -Condition (-not (Test-Path -LiteralPath $script:verifyStage)) -Message 'Public VerifyOnly left staging files.'

        $publicFixture = $badBytes
        Assert-Throws { Invoke-PdInstaller -VerifyOnly -Public } '*SHA-256 mismatch*'
        Assert-True -Condition (-not (Test-Path -LiteralPath $script:verifyStage)) -Message 'Checksum rejection left staging files.'

        $failPublicRequest = $true
        Assert-Throws { Invoke-PdInstaller -VerifyOnly -Public } 'Could not download the public portdive release.*'
        Assert-True -Condition (-not (Test-Path -LiteralPath $script:verifyStage)) -Message 'Public download failure left staging files.'
    }
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host 'Windows installer smoke tests passed.'

# A negative native-command fixture leaves LASTEXITCODE set even after its
# expected failure was asserted. Report success only after every check and cleanup.
exit 0
