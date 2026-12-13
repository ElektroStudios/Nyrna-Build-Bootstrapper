<#PSScriptInfo
.VERSION 1.1
#>

# Copyright 2026 ElektroStudios

# SPDX-License-Identifier: MIT

#Requires -Version 5.1

<#
.SYNOPSIS
    Acquires, builds and packages Nyrna for Windows.
.DESCRIPTION
    Builds a private snapshot of the official main branch or a selected checkout.
    Reuses compatible Flutter and Visual Studio tools, installs only missing
    prerequisites, and publishes the distribution after validation.
    Does not publish releases or modify the original checkout's build files.
.PARAMETER RepoDir
    Existing Nyrna checkout; no automatic source update.
.PARAMETER DistDir
    External timestamped output parent. Standalone default: nyrna-build.
    Existing checkout default: output/.
.PARAMETER BaseDir
    Reusable toolchain/cache directory; defaults to nyrna-toolchain beside the source.
    Use a path without whitespace or parentheses. A parenthesized default path
    offers an isolated Dart workspace with explicit interactive approval.
.PARAMETER FlutterDir
    Explicit Flutter SDK root containing bin\flutter.bat and bin\dart.bat.
.PARAMETER FlutterVersion
    Optional exact stable Flutter version, subject to upstream SDK constraints.
.PARAMETER VisualStudioPath
    Explicit registered Visual Studio instance. Must be selectable by Flutter.
.PARAMETER AllowPrerelease
    Permit modifying a prerelease instance when no complete instance is available.
.PARAMETER NoVisualStudioChanges
    Prevent any Visual Studio installation or modification.
.PARAMETER Target
    Portable, Installer, Both or Unpacked. Omit for interactive selection.
.PARAMETER UpdateSource
    Fast-forward a clean official standalone checkout only.
.PARAMETER NoInstall
    Do not provision missing Git, Flutter, VS, portable Inno Setup or Pub packages.
    Flutter itself may acquire engine artifacts; this is not offline isolation.
.PARAMETER RunTests
    Run upstream Flutter tests before building.
.PARAMETER AssumeYes
    Skip confirmation; requires explicit Target.
.PARAMETER NoPause
    Skip the final console pause.
#>
[CmdletBinding()]
param(
    [string] $RepoDir = '',
    [string] $DistDir = '',
    [string] $BaseDir = '',
    [string] $FlutterDir = '',
    [string] $FlutterVersion = '',
    [string] $VisualStudioPath = '',
    [switch] $AllowPrerelease,
    [switch] $NoVisualStudioChanges,
    [ValidateSet('Portable','Installer','Both','Unpacked')] [string] $Target = '',
    [switch] $UpdateSource,
    [switch] $NoInstall,
    [switch] $RunTests,
    [switch] $AssumeYes,
    [switch] $NoPause
)
$script:CurrentBuildStep = 'Initial checks'
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$sourceUrl = 'https://github.com/Merrit/nyrna.git'
$upstreamBranch = 'main'
$originalTls = [Net.ServicePointManager]::SecurityProtocol
$originalConsoleEncoding = [Console]::OutputEncoding
$originalEnvironment = @{}
foreach ($name in @('Path','GIT_OPTIONAL_LOCKS','PUB_CACHE','FLUTTER_SUPPRESS_ANALYTICS','FLUTTER_ROOT','CI','GITHUB_ACTIONS','GITHUB_TOKEN','GH_TOKEN','CMAKE_GENERATOR_INSTANCE','CMAKE_GENERATOR','CMAKE_GENERATOR_PLATFORM','CMAKE_GENERATOR_TOOLSET','CMAKE_TOOLCHAIN_FILE','CMAKE_POLICY_DEFAULT_CMP0149','CMAKE_WINDOWS_KITS_10_DIR','VSINSTALLDIR','VCINSTALLDIR','VCToolsInstallDir','WindowsSdkDir','WindowsSDKVersion','INCLUDE','LIB','LIBPATH')) {
    $originalEnvironment[$name] = [Environment]::GetEnvironmentVariable($name,'Process')
}
$cacheLock = $null
$dartLock = $null
$sourceLock = $null
$workDir = ''
$publishStage = ''
$exitCode = 1
$cancelled = $false

# Read a complete line so users can edit the choice before pressing Enter.
function Assert-WindowsFilePath([string] $FilePath, [switch] $Directory) {
    # Count UTF-16 code units before legacy APIs try to normalize the path.
    $parentLength = [Math]::Max($FilePath.LastIndexOf('/'),$FilePath.LastIndexOf('\'))
    if ($Directory) { $parentLength = $FilePath.TrimEnd([char[]]'\/').Length }
    if ($FilePath.Length -ge 260 -or $parentLength -ge 248) {
        throw "Windows path too long for legacy tools ($($FilePath.Length.ToString('N0')) characters, directory $($parentLength.ToString('N0'))). Use a shorter workspace. Path: $FilePath"
    }
}

# The short key names the file only. Callers must verify the complete published digest.
function Get-CompactCacheFile([string] $Directory, [string] $Digest, [string] $Suffix, [string] $Prefix = '') {
    if ($Digest -notmatch '^(?:[a-f0-9]{40}|[a-f0-9]{64}|[a-f0-9]{128})$') { throw 'Invalid cache digest.' }
    $short = [IO.Path]::Combine($Directory,($Prefix + $Digest.Substring(0,16) + $Suffix))
    $old = [IO.Path]::Combine($Directory,($Prefix + $Digest + $Suffix))
    if (-not [IO.File]::Exists($short) -and $old.Length -lt 260 -and [IO.File]::Exists($old)) { return $old }
    return $short
}

function New-StagingPath(
    [string] $Parent,
    [ValidatePattern('^\.[a-z]+(?:-[a-z]+)*-$|^\.f$')][string] $Prefix,
    [ValidateRange(8,12)][int] $TokenLength = 12
) {
    # Keep a short random suffix and reject collisions before creating anything.
    $token = [guid]::NewGuid().ToString('N').Substring(0,$TokenLength)
    $candidate = [IO.Path]::Combine($Parent,($Prefix + $token))
    Assert-WindowsFilePath $candidate -Directory
    if (Test-Path -LiteralPath $candidate) { throw "Staging path already exists: $candidate" }
    return $candidate
}

function New-DownloadStagingPath([string]$FinalPath) {
    # Keep the digest in the verified cache filename, not in the temporary name.
    # Windows curl can misreport long output paths as 'bad output glob' (exit 3).
    if ($FinalPath.Length -ge 260) { throw 'Download cache path is too long for legacy Windows tools. Use a shorter toolchain path; existing cache files are preserved.' }
    $directory = [IO.Path]::GetDirectoryName($FinalPath)
    if ([string]::IsNullOrWhiteSpace($directory)) { throw 'Expected an absolute download cache path.' }
    $temporary = [IO.Path]::Combine($directory,('.dl-' + [Guid]::NewGuid().ToString('N').Substring(0,12) + '.part'))
    if ($temporary.Length -ge 260) { throw 'Download staging path is too long. Use a shorter toolchain path.' }
    if ([IO.File]::Exists($temporary) -or [IO.Directory]::Exists($temporary)) { throw 'Download staging path already exists; preserved.' }
    $temporary
}

# Only pass private paths created by this run. Never descend into links or junctions.
function Remove-OwnedTree([string] $Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $pending = [Collections.Generic.Stack[string]]::new()
    $directories = [Collections.Generic.Stack[string]]::new()
    $pending.Push($Path)
    while ($pending.Count) {
        $current = $pending.Pop()
        $attributes = [IO.File]::GetAttributes($current)
        $directory = $attributes -band [IO.FileAttributes]::Directory
        if ($attributes -band [IO.FileAttributes]::ReparsePoint) {
            if ($directory) { [IO.Directory]::Delete($current,$false) }
            else { [IO.File]::Delete($current) }
            continue
        }
        if ($attributes -band [IO.FileAttributes]::ReadOnly) {
            [IO.File]::SetAttributes($current,($attributes -band (-bnot [IO.FileAttributes]::ReadOnly)))
        }
        if ($directory) {
            $directories.Push($current)
            foreach ($child in [IO.Directory]::EnumerateFileSystemEntries($current)) { $pending.Push($child) }
        } else { [IO.File]::Delete($current) }
    }
    while ($directories.Count) { [IO.Directory]::Delete($directories.Pop(),$false) }
}

function Clear-BuildTemporaryPath([string] $Path) {
    if (-not $Path) { return }
    try { Remove-OwnedTree $Path }
    catch { Write-Warning "Could not remove temporary path '$Path'. $($_.Exception.Message)" }
}

function Acquire-Lock([string] $Path) {
    if (Test-Path -LiteralPath $Path) { if ((Get-Item -LiteralPath $Path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Unsafe lock file: $Path" } }
    try { return [IO.File]::Open($Path,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None) }
    catch { throw "Could not acquire exclusive lock: $Path. Another build may be running. $($_.Exception.Message)" }
}

function Get-SourceLock([string] $Source, [string] $Project) {
    $directory = Join-Path $env:LOCALAPPDATA "$Project\locks"
    Assert-PortableDirectory $directory
    [void][IO.Directory]::CreateDirectory($directory)
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes($Source.TrimEnd('\').ToUpperInvariant())
        $key = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','')
    } finally { $sha.Dispose() }
    return Acquire-Lock (Join-Path $directory "$key.lock")
}

function Update-StandaloneCheckout([string] $Git, [string] $Directory, [string] $Branch) {
    if (Capture $Git @('-C',$Directory,'status','--porcelain','--untracked-files=normal')) {
        throw "Cannot update a checkout with local changes. Commit or move them first. Source: $Directory"
    }
    Step 'Updating the official checkout'
    Run $Git @('-C',$Directory,'fetch','--tags','origin',$Branch)
    Run $Git @('-C',$Directory,'merge-base','--is-ancestor','HEAD','FETCH_HEAD')
    Run $Git @('-C',$Directory,'merge','--ff-only','FETCH_HEAD')
    Run $Git @('-C',$Directory,'submodule','update','--init','--recursive')
}

function New-StandaloneCheckout([string] $Git, [string] $Destination, [string] $Url, [string] $Branch, [scriptblock] $Validate) {
    Step "Cloning official sources ($Branch)"
    $stage = New-StagingPath ([IO.Path]::GetDirectoryName($Destination)) '.clone-'
    New-Item -ItemType Directory -Path $stage -ErrorAction Stop | Out-Null
    try {
        Run $Git @('clone','--branch',$Branch,'--recurse-submodules','--',$Url,$stage)
        & $Validate $Git $stage
        [IO.Directory]::Move($stage,$Destination)
        $stage = ''
    } finally { Clear-BuildTemporaryPath $stage }
}

# Local publication time. Division slash (U+2215) and ratio sign (U+2236) are literal filename characters.
function Get-BuildOutputPath([string] $Root, [datetime] $Time = [datetime]::Now) {
    $label = $Time.ToString('yyyy∕MM∕dd HH∶mm∶ss', [Globalization.CultureInfo]::InvariantCulture)
    $path = Join-Path $Root $label
    $index = 1
    while (Test-Path -LiteralPath $path) {
        $index++
        $path = Join-Path $Root ('{0} ({1})' -f $label,$index)
    }
    return $path
}

function Write-BuildFailure([System.Management.Automation.ErrorRecord] $Failure) {
    Write-Host "`n[ERROR] [$script:CurrentBuildStep] $($Failure.Exception.Message)" -ForegroundColor Red
    if ($Failure.ScriptStackTrace) { Write-Host $Failure.ScriptStackTrace -ForegroundColor DarkGray }
}

function Wait-BuildExit([bool] $Skip) {
    if ($Skip -or [Console]::IsInputRedirected) { return }
    try { [void](Read-Host 'Press Enter to exit') }
    catch { Write-Verbose 'Interactive pause unavailable.' }
}

function Read-BuildSelection([string[]] $Options) {
    Write-Host "`nSelect build target:`n" -ForegroundColor Cyan
    for ($i = 0; $i -lt $Options.Count; $i++) {
        Write-Host ('  [{0}] {1}' -f ($i + 1),$Options[$i])
    }
    Write-Host "`n  [0] Exit`n"
    return (Read-MenuChoice "Select an option [0-$($Options.Count)]" ([string[]](0..$Options.Count)))
}

function Read-MenuChoice([string] $Prompt, [string[]] $Allowed) {
    while ($true) {
        $line = Read-Host $Prompt
        if ($null -eq $line) { throw 'Input ended before a choice was submitted.' }
        $choice = $line.Trim()
        Write-Host ''
        if ($choice -in $Allowed) {
            $script:MenuGapWritten = $true
            return $choice
        }
        Write-Host ("Enter one of the following options: {0}." -f ($Allowed -join ', ')) -ForegroundColor Yellow
    }
}

function Step([string] $Message) {
    $script:CurrentBuildStep = $Message
    # The prompt already printed the separator before the next stage.
    if (-not (Get-Variable -Name MenuGapWritten -Scope Script -ValueOnly -ErrorAction Ignore)) { Write-Host '' }
    $script:MenuGapWritten = $false
    Write-Host "=== $Message ===" -ForegroundColor Cyan
}

# Native stdout must not become an accidental function return value.
function Run([string] $Exe, [string[]] $Arguments, [int[]] $Accepted = @(0)) {
    if (-not (Test-Path -LiteralPath $Exe -PathType Leaf)) { throw "Executable not found: $Exe" }
    $previous = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        & $Exe @Arguments | Out-Host
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = $previous }
    if ($Accepted -notcontains $code) { throw "Command failed ($code): $Exe $($Arguments -join ' ')" }
}

function Capture([string] $Exe, [string[]] $Arguments, [int[]] $Accepted = @(0)) {
    if (-not (Test-Path -LiteralPath $Exe -PathType Leaf)) { throw "Executable not found: $Exe" }
    $previous = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $output = @(& $Exe @Arguments 2>$null)
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = $previous }
    if ($Accepted -notcontains $code) { throw "Command failed ($code): $Exe $($Arguments -join ' ')" }
    return ($output -join "`n").Trim()
}

function Probe-Version([string] $Exe) {
    try { return (Capture $Exe @('--version')) } catch { Write-Verbose $_.Exception.Message; return '' }
}
function Find-Exe([string] $Name) {
    $cmd = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -ne $cmd) { return $cmd.Source }
}
function Get-Property($Object, [string] $Name) {
    if ($null -ne $Object -and $Object.PSObject.Properties[$Name]) { return $Object.$Name }
}
function Get-FullPath([string] $Path) {
    $full = [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path))
    if ($full -eq [IO.Path]::GetPathRoot($full)) { return $full }
    return $full.TrimEnd('\')
}
# Native Dart hooks can invoke dart.exe through cmd.exe without quoting its path.
function Test-BuildPathWhitespace([string] $Path) {
    return ($Path -match '\s')
}
function Assert-BuildPathWhitespaceFree([string] $Path, [string] $Label) {
    if (Test-BuildPathWhitespace $Path) {
        throw "$Label path must not contain whitespace: $Path. Dart native hooks may fail. Choose a whitespace-free path explicitly; no paths will be relocated."
    }
}
function Resolve-ToolchainBase([string] $Source, [string] $Requested) {
    $resolved = if ($Requested) { Get-FullPath $Requested } else { Join-Path (Split-Path -Parent $Source) 'nyrna-toolchain' }
    Assert-BuildPathWhitespaceFree $resolved 'Toolchain (-BaseDir)'
    return $resolved
}
function Resolve-PubCachePath([string] $CacheRoot, [string] $Configured) {
    $resolved = if ($Configured) { Get-FullPath $Configured } else { Join-Path $CacheRoot 'pub-cache' }
    Assert-BuildPathWhitespaceFree $resolved 'PUB_CACHE'
    return $resolved
}
function Test-Within([string] $Child, [string] $Parent) {
    $c = Get-FullPath $Child; $p = Get-FullPath $Parent
    return ($c.Equals($p,[StringComparison]::OrdinalIgnoreCase) -or $c.StartsWith($p.TrimEnd('\') + '\',[StringComparison]::OrdinalIgnoreCase))
}
# Refuse reparse points in managed paths, including ancestors of not-yet-created paths.
function Assert-SafeDirectory([string] $Path) {
    $full = [IO.Path]::GetFullPath($Path)
    if ($full.StartsWith('\\') -or $full -match '[%&!^`|<>;]') { throw "Use a local path without command-shell metacharacters: $full" }
    $cursor = $full
    while ($cursor) {
        if (Test-Path -LiteralPath $cursor) {
            $item = Get-Item -LiteralPath $cursor -Force
            if (-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Unsafe directory or reparse point: $cursor" }
        }
        $parent = [IO.Path]::GetDirectoryName($cursor.TrimEnd('\'))
        if (-not $parent -or $parent -eq $cursor) { break }
        $cursor = $parent
    }
}
function Ensure-Directory([string] $Path) {
    Assert-SafeDirectory $Path
    [void][IO.Directory]::CreateDirectory($Path)
}
# Delete only operation-owned trees without traversing directory junctions or
# symlinks. Windows PowerShell 5.1 Remove-Item -Recurse can follow reparse points.
function Add-ToolPath([string] $Directory) {
    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) { throw "Missing tool directory: $Directory" }
    $entries = @($env:Path -split ';' | Where-Object { $_ -and $_.TrimEnd('\') -ne $Directory.TrimEnd('\') })
    $env:Path = (@($Directory) + $entries) -join ';'
}
function Quote-NativeArgument([string]$Value) {
    # Windows CommandLineToArgvW/CRT-compatible quoting, including trailing backslashes.
    if ($Value.Length -gt 0 -and $Value -notmatch '[\s"]') { return $Value }
    $b = [System.Text.StringBuilder]::new()
    [void]$b.Append('"'); $slashes = 0
    foreach ($ch in $Value.ToCharArray()) {
        if ($ch -eq '\') { $slashes++; continue }
        if ($ch -eq '"') { [void]$b.Append(('\' * (2 * $slashes + 1))); [void]$b.Append('"') }
        else { [void]$b.Append(('\' * $slashes)); [void]$b.Append($ch) }
        $slashes = 0
    }
    [void]$b.Append(('\' * (2 * $slashes))); [void]$b.Append('"'); $b.ToString()
}
function Join-NativeArguments([string[]]$Arguments) { (($Arguments | ForEach-Object { Quote-NativeArgument $_ }) -join ' ') }
function Get-DownloadCurl {
    # Prefer the Windows-provided executable. Never resolve PowerShell's curl alias.
    $systemCurl = Join-Path $env:SystemRoot 'System32\curl.exe'
    if ([IO.File]::Exists($systemCurl)) { return $systemCurl }
    # An elevated bootstrapper must not execute a user-controlled PATH binary.
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        $principal = [Security.Principal.WindowsPrincipal]::new($identity)
        if ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { return $null }
    } finally { $identity.Dispose() }
    $command = Get-Command -Name 'curl.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -ne $command) { return $command.Source }
    return $null
}
function Invoke-CurlDownload([string]$Curl,[string]$Uri,[string]$Path,[switch]$NoRedirect) {
    # Ignore .curlrc. Use the directory and leaf separately to avoid Windows output glob errors.
    $arguments = @('--disable','--globoff','--fail','--proto','=https','--proto-redir','=https',
        '--connect-timeout','30','--speed-limit','1','--speed-time','120','--retry','2')
    if ($NoRedirect) { $arguments += @('--location','--max-redirs','0') }
    else { $arguments += '--location' }
    $arguments += @('--output',[IO.Path]::GetFileName($Path),'--url',$Uri)
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = $Curl
    $info.WorkingDirectory = [IO.Path]::GetDirectoryName($Path)
    $info.Arguments = Join-NativeArguments $arguments
    $info.UseShellExecute = $false
    # Inherit stdout/stderr so the native meter is visible and never enters a PS pipeline.
    $process = [Diagnostics.Process]::new(); $process.StartInfo = $info
    $started = $false
    try {
        if (-not $process.Start()) { throw 'Unable to start curl.exe.' }
        $started = $true
        while (-not $process.WaitForExit(250)) { }
        if ($process.ExitCode -ne 0) { throw "curl.exe download failed (exit $($process.ExitCode))." }
    } finally {
        # Cancel only this operation's own process, never other curl sessions.
        if ($started -and -not $process.HasExited) {
            try { $process.Kill(); $process.WaitForExit() } catch { if (-not $process.HasExited) { throw } }
        }
        $process.Dispose()
    }
}
function Invoke-BitsDownload([string]$Uri,[string]$Path,[switch]$NoRedirect) {
    $job = $null
    try {
        Import-Module BitsTransfer -ErrorAction Stop
        $options = @{}
        # BG_HTTP_REDIRECT_POLICY_DISALLOW for the exact Flutter SDK URL.
        if ($NoRedirect) { $options.SecurityFlags = 0x200 }
        $job = Start-BitsTransfer @options -Source $Uri -Destination $Path -Priority Foreground -Asynchronous -DisplayName ('Bootstrapper-download-'+[Guid]::NewGuid().ToString('N')) -ErrorAction Stop
        $lastBytes = [uint64]0; $idle = [Diagnostics.Stopwatch]::StartNew()
        do {
            try { $state = Get-BitsTransfer -JobId $job.JobId -ErrorAction Stop }
            catch {
                if ($_.CategoryInfo.Category -eq 'ObjectNotFound') { throw [OperationCanceledException]::new('BITS job no longer exists.') }
                throw
            }
            if ($null -eq $state) { throw [OperationCanceledException]::new('BITS job no longer exists.') }
            $job = $state
            switch ([string]$job.JobState) {
                'Transferred' { Complete-BitsTransfer -BitsJob $job -ErrorAction Stop | Out-Null; $job = $null; return }
                'Error' { throw "BITS transfer failed: $($job.ErrorDescription)" }
                'TransientError' { throw "BITS transient transfer error: $($job.ErrorDescription)" }
                { $_ -in @('Cancelled','Canceled') } { throw [OperationCanceledException]::new('BITS transfer was cancelled.') }
                'Suspended' { throw [OperationCanceledException]::new('BITS transfer was suspended.') }
                'Acknowledged' { throw 'BITS transfer ended unexpectedly.' }
            }
            $received = [uint64]$job.BytesTransferred
            if ($received -ne $lastBytes) { $lastBytes = $received; $idle.Restart() }
            if ($idle.Elapsed.TotalSeconds -ge 120) { throw 'BITS transfer made no progress for 120 seconds.' }
            if ($job.BytesTotal -gt 0 -and $job.BytesTotal -ne [uint64]::MaxValue) {
                Write-Host ('  BITS: {0:N1} / {1:N1} MiB ({2:N1}%)' -f ($received/1MB),($job.BytesTotal/1MB),(100.0*$received/$job.BytesTotal))
            } else { Write-Host ('  BITS: {0:N1} MiB received' -f ($received/1MB)) }
            Start-Sleep -Seconds 5
        } while ($true)
    } finally {
        if ($null -ne $job) { Remove-BitsTransfer -BitsJob $job -Confirm:$false -ErrorAction SilentlyContinue }
    }
}
# Public HTTPS files only. The caller owns staging, verification, promotion and cleanup.
function Receive-DownloadFile([string]$Uri,[string]$Path,[int]$TimeoutSec=900,[switch]$NoRedirect) {
    if (-not [IO.Path]::IsPathRooted($Path) -or $Path.Length -ge 260) { throw 'Use a shorter, absolute download path.' }
    if (-not ([uri]$Uri).IsAbsoluteUri -or ([uri]$Uri).Scheme -ne 'https') { throw 'Only HTTPS downloads are supported.' }
    if (Test-Path -LiteralPath $Path) { throw 'Download destination already exists; refusing to overwrite it.' }
    $curl = Get-DownloadCurl
    if ($curl) {
        Write-Host 'Download transport: curl.exe'
        try { Invoke-CurlDownload $curl $Uri $Path -NoRedirect:$NoRedirect }
        catch {
            if ($_.Exception.Message -notmatch '^curl\.exe download failed \(exit (5|6|7|16|18|22|28|52|55|56|92)\)\.$') { throw }
            Write-Warning "$($_.Exception.Message) Trying another HTTPS transport."
            if ([IO.File]::Exists($Path)) { [IO.File]::Delete($Path) }
            $curl = $null
        }
    }
    if (-not $curl) {
        $completed = $false
        if (Get-Command -Name Start-BitsTransfer -ErrorAction SilentlyContinue) {
            Write-Host 'Download transport: BITS (foreground)'
            try { Invoke-BitsDownload $Uri $Path -NoRedirect:$NoRedirect; $completed = $true }
            catch {
                if ($_.Exception -is [System.Management.Automation.PipelineStoppedException] -or $_.Exception -is [OperationCanceledException]) { throw }
                Write-Warning "BITS failed: $($_.Exception.Message). Falling back to Invoke-WebRequest."
                if ([IO.File]::Exists($Path)) { [IO.File]::Delete($Path) }
            }
        }
        if (-not $completed) {
            Write-Host 'Download transport: Invoke-WebRequest (console progress disabled)'
            # Local preference only: avoid the Windows PowerShell 5.1 rendering bottleneck.
            $ProgressPreference = 'SilentlyContinue'
            $options = @{}
            if ($NoRedirect) { $options.MaximumRedirection = 0 }
            Invoke-WebRequest @options -UseBasicParsing -Uri $Uri -TimeoutSec $TimeoutSec -OutFile $Path -ErrorAction Stop
        }
    }
    if (-not [IO.File]::Exists($Path) -or (Get-Item -LiteralPath $Path -Force).Length -le 0) { throw 'Download did not produce a nonempty file.' }
}

function Assert-PortableDirectory([string] $Directory) {
    $item = [IO.DirectoryInfo]::new($Directory)
    while ($null -ne $item) {
        if ((Test-Path -LiteralPath $item.FullName) -and
            (-not $item.Exists -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint))) {
            throw "Unsafe tool directory: $($item.FullName)"
        }
        $item = $item.Parent
    }
}

function Test-PortableTool([string] $Exe, [string] $VersionPattern) {
    if (-not [IO.File]::Exists($Exe)) { return $false }
    Assert-PortableDirectory ([IO.Path]::GetDirectoryName($Exe))
    if ([IO.File]::GetAttributes($Exe) -band [IO.FileAttributes]::ReparsePoint) { throw "Linked executable: $Exe" }
    return ((Capture $Exe @('--version')) -match $VersionPattern)
}

function Refresh-FallbackPath {
    $entries = @($env:Path -split ';') + @([Environment]::GetEnvironmentVariable('Path','Machine') -split ';') + @([Environment]::GetEnvironmentVariable('Path','User') -split ';')
    $env:Path = (($entries | Where-Object { $_ } | ForEach-Object { [Environment]::ExpandEnvironmentVariables($_) } | Select-Object -Unique) -join ';')
}

# A command alias may exist without a working App Installer registration.
# Probe the actual executable and also check the standard per-user alias path
# when the current console inherited an old PATH.
function Find-WorkingWinGet {
    $candidates = @(Get-Command 'winget.exe' -CommandType Application -All -ErrorAction SilentlyContinue | ForEach-Object { $_.Source })
    $localAppData = [Environment]::GetFolderPath('LocalApplicationData')
    if ($localAppData) {
        $aliasPath = Join-Path $localAppData 'Microsoft\WindowsApps\winget.exe'
        if (Test-Path -LiteralPath $aliasPath -PathType Leaf) { $candidates += $aliasPath }
    }
    foreach ($candidate in ($candidates | Where-Object { $_ } | Select-Object -Unique)) {
        try { $version = & $candidate --version 2>$null; if ($LASTEXITCODE -ne 0) { continue } } catch { continue }
        if ($version -match '(?m)^v?\d+\.\d+') { return $candidate }
    }
    return $null
}

# Register an existing/provisioned App Installer without downloading an update.
# This is a recovery probe, not a mandatory prerequisite: a clean Windows image
# may have no package to register yet.
function Register-ExistingAppInstaller {
    $command = Get-Command 'Add-AppxPackage' -ErrorAction SilentlyContinue
    if ($null -eq $command -or -not $command.Parameters.ContainsKey('RegisterByFamilyName')) { return }
    try {
        Add-AppxPackage -RegisterByFamilyName -MainPackage 'Microsoft.DesktopAppInstaller_8wekyb3d8bbwe' -ErrorAction Stop | Out-Null
    } catch {
        Write-Warning "App Installer registration did not succeed: $($_.Exception.Message)"
    }
}

function Install-WinGetClient {
    if ($NoInstall) { throw 'WinGet setup disabled by -NoInstall.' }
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    if ([Environment]::OSVersion.Version.Build -lt 17763) {
        throw 'WinGet requires Windows 10 version 1809 (build 17763) or a newer supported Windows release.'
    }
    Step 'Bootstrapping WinGet using Microsoft.WinGet.Client'
    try {
        $module = Get-Module -ListAvailable -Name 'Microsoft.WinGet.Client' | Sort-Object Version -Descending | Select-Object -First 1
        if ($null -eq $module) {
            # Older Windows PowerShell installations may lack the NuGet provider.
            # TLS 1.2 has already been enabled by the main script.
            $provider = Get-PackageProvider -Name NuGet -ListAvailable -ErrorAction SilentlyContinue | Where-Object { $_.Version -ge [version]'2.8.5.201' } | Select-Object -First 1
            if ($null -eq $provider) {
                Write-Host 'Installing NuGet package provider (current user)...'
                Install-PackageProvider -Name NuGet -MinimumVersion '2.8.5.201' -Scope CurrentUser -Force -ErrorAction Stop | Out-Null
            }
            $gallery = Get-PSRepository -Name PSGallery -ErrorAction Stop
            if ($gallery.SourceLocation.TrimEnd('/') -notin @('https://www.powershellgallery.com/api/v2','https://powershellgallery.com/api/v2')) {
                throw "PSGallery does not point to the official PowerShell Gallery: $($gallery.SourceLocation)"
            }
            Write-Host 'Installing Microsoft.WinGet.Client from PSGallery (current user)...'
            Install-Module -Name Microsoft.WinGet.Client -Repository PSGallery -Scope CurrentUser -Force -Confirm:$false -ErrorAction Stop
            $module = Get-Module -ListAvailable -Name 'Microsoft.WinGet.Client' | Sort-Object Version -Descending | Select-Object -First 1
        }
        if ($null -eq $module) { throw 'Microsoft.WinGet.Client could not be located after installation.' }
        Import-Module -Name $module.Path -ErrorAction Stop
        $repair = Get-Command 'Microsoft.WinGet.Client\Repair-WinGetPackageManager' -ErrorAction Stop
        if (-not $repair.Parameters.ContainsKey('Latest')) { throw 'The installed Microsoft.WinGet.Client module does not support -Latest. Update the module before retrying.' }
        Write-Host 'Installing or repairing the stable WinGet client for the current user...'
        # Do not use -Force: it can terminate a running WinGet client.
        & $repair -Latest -ErrorAction Stop | Out-Host
    } catch {
        throw "WinGet bootstrap failed: $($_.Exception.Message). AppX deployment, PowerShell Gallery and GitHub release downloads must be available. See https://learn.microsoft.com/windows/package-manager/winget/ for supported setup methods."
    }
}

function Ensure-WinGet {
    $ProgressPreference = 'SilentlyContinue'
    Refresh-FallbackPath
    $winget = Find-WorkingWinGet
    if ($winget) { return $winget }
    if ($NoInstall) { throw 'WinGet is unavailable; installation disabled by -NoInstall.' }

    Step 'Checking App Installer registration'
    Register-ExistingAppInstaller
    Refresh-FallbackPath
    $winget = Find-WorkingWinGet
    if ($winget) { return $winget }

    Install-WinGetClient

    Refresh-FallbackPath
    $winget = Find-WorkingWinGet
    if (-not $winget) {
        Register-ExistingAppInstaller
        Refresh-FallbackPath
        $winget = Find-WorkingWinGet
    }
    if (-not $winget) {
        throw 'WinGet bootstrap completed but winget.exe is still unavailable or cannot run. Check the App Installer execution alias, AppX deployment logs and applicable Windows policies, then rerun the script.'
    }
    Write-Host "WinGet available: $winget" -ForegroundColor Green
    return $winget
}

function Install-FallbackPackage([string] $Id, [string] $Version = '', [switch] $AutoArchitecture) {
    if ($NoInstall) { throw "Missing prerequisite: $Id. Installation disabled by -NoInstall." }
    $winget = Ensure-WinGet
    Step "Installing $Id"
    $arguments = @('install','--id',$Id,'--exact','--source','winget','--silent','--disable-interactivity','--accept-package-agreements','--accept-source-agreements')
    if (-not $AutoArchitecture) { $arguments += @('--architecture','x64') }
    if ($Version) { $arguments += @('--version',$Version) }
    # Never force an upgrade or downgrade of a developer's existing tools.
    $arguments += '--no-upgrade'
    # PACKAGE_ALREADY_INSTALLED is acceptable only if the subsequent tool check succeeds.
    # WinGet emits UTF-8 and redraws its progress in the native console.
    # Do not route its stdout through the PowerShell object pipeline.
    $previousEncoding = [Console]::OutputEncoding
    try {
        [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
        Write-Host "> $winget $($arguments -join ' ')" -ForegroundColor DarkGray
        # The arguments above are whitespace-free switches, package IDs and versions.
        $process = Start-Process -FilePath $winget -ArgumentList $arguments -NoNewWindow -Wait -PassThru
        $code = $process.ExitCode
        if (@(0,-1978335135) -notcontains $code) {
            throw "$winget failed with exit code $code (0x$('{0:X8}' -f $code))."
        }
    } finally {
        [Console]::OutputEncoding = $previousEncoding
    }
    Refresh-FallbackPath
}

function Test-ToolUnavailable([Exception] $Failure) {
    # Only availability failures may switch providers or start an installer.
    while ($null -ne $Failure) {
        if ($Failure -is [OperationCanceledException] -or $Failure -is [System.Management.Automation.PipelineStoppedException]) { return $false }
        if ($Failure -is [Net.WebException]) {
            return ($Failure.Status.ToString() -in @('NameResolutionFailure','ProxyNameResolutionFailure','ConnectFailure','ConnectionClosed','ProtocolError','Timeout','ReceiveFailure','SendFailure','KeepAliveFailure'))
        }
        if ($Failure -is [TimeoutException] -or $Failure -is [Net.Sockets.SocketException] -or
            $Failure.GetType().Name -eq 'HttpResponseException' -or $Failure.Data['MissingReleaseAsset']) { return $true }
        $Failure = $Failure.InnerException
    }
    return $false
}

function Stop-MissingAsset([string] $Name) {
    $failure = [InvalidOperationException]::new("No compatible portable release for $Name.")
    $failure.Data['MissingReleaseAsset'] = $true
    throw $failure
}

function Get-PortableTool([string] $Root, [string] $Name, [string] $Repository,
                          [string] $AssetPattern, [string] $RelativeExe, [string] $VersionPattern) {
    $destination = Join-Path $Root $Name
    $exe = Join-Path $destination $RelativeExe
    Assert-PortableDirectory $destination
    if (Test-Path -LiteralPath $destination) {
        if (Test-PortableTool $exe $VersionPattern) { return $exe }
        throw "Incomplete $Name cache. Inspect or move it aside: $destination"
    }
    if ($NoInstall) { throw "$Name unavailable (-NoInstall)." }
    Step "Resolving portable $Name for Windows x64"
    $ProgressPreference = 'SilentlyContinue'
    try { $release = Invoke-RestMethod -Uri "https://api.github.com/repos/$Repository/releases/latest" -UseBasicParsing -TimeoutSec 60 -Headers @{ 'User-Agent' = 'Windows-Build-Bootstrapper' } }
    catch {
        if ($Name -ne 'MinGit' -or -not (Test-ToolUnavailable $_.Exception)) { throw }
        Write-Warning 'GitHub release API unavailable. Checking MinGit metadata from Scoop Main.'
        $manifest = Invoke-RestMethod -Uri 'https://raw.githubusercontent.com/ScoopInstaller/Main/master/bucket/mingit.json' -UseBasicParsing -TimeoutSec 60
        $entry = $manifest.architecture.'64bit'
        if ($entry.url -cnotmatch '^https://github\.com/git-for-windows/git/releases/download/(v[0-9.]+windows\.[0-9]+)/(MinGit-[0-9.]+-64-bit\.zip)$') { throw 'Unexpected MinGit manifest URL.' }
        $release = [pscustomobject]@{tag_name=$Matches[1];draft=$false;prerelease=$false;assets=@(
            [pscustomobject]@{name=$Matches[2];browser_download_url=$entry.url;digest="sha256:$($entry.hash)"}
        )}
    }
    $assets = @($release.assets | Where-Object { $_.name -cmatch $AssetPattern })
    if (-not $release.draft -and -not $release.prerelease -and $assets.Count -eq 0) { Stop-MissingAsset $Name }
    if ($release.draft -or $release.prerelease -or $assets.Count -ne 1) { throw "Expected one stable $Name x64 ZIP." }
    $asset = $assets[0]
    $tag = $release.tag_name
    $url = "https://github.com/$Repository/releases/download/$tag/$($asset.name)"
    if ($tag -cnotmatch '^v?[0-9][0-9A-Za-z.-]*$' -or $asset.browser_download_url -cne $url -or
        -not $asset.PSObject.Properties['digest'] -or $asset.digest -notmatch '^sha256:([a-f0-9]{64})$') {
        throw "Missing or invalid official $Name release URL or SHA-256."
    }
    $hash = $Matches[1]
    $downloads = Join-Path $Root 'downloads'
    Assert-PortableDirectory $downloads
    $archive = Get-CompactCacheFile $downloads $hash '.zip' "$Name-"
    Assert-WindowsFilePath $archive
    [void][IO.Directory]::CreateDirectory($downloads)
    if (-not (Test-Path -LiteralPath $archive)) {
        $partial = New-DownloadStagingPath $archive
        try {
            Write-Host "Downloading: $url"
            Receive-DownloadFile -Uri $url -Path $partial
            if ((Get-FileHash -LiteralPath $partial -Algorithm SHA256).Hash -ine $hash) { throw "$Name SHA-256 mismatch." }
            [IO.File]::Move($partial,$archive)
        } finally {
            if ([IO.File]::Exists($partial)) { [IO.File]::Delete($partial) }
        }
    } elseif (([IO.File]::GetAttributes($archive) -band [IO.FileAttributes]::ReparsePoint) -or
              (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ine $hash) {
        throw "Unsafe or corrupt cached ZIP: $archive"
    }
    $stage = New-StagingPath $Root '.kit-'
    try {
        Expand-ToolZip $archive $stage -FinalRoot $destination
        if (-not (Test-PortableTool (Join-Path $stage $RelativeExe) $VersionPattern)) { throw "Invalid portable $Name executable." }
        [IO.Directory]::Move($stage,$destination)
    } finally {
        Clear-BuildTemporaryPath $stage
    }
    if (-not (Test-PortableTool $exe $VersionPattern)) { throw "$Name failed validation at $exe" }
    return $exe
}

function Find-Git {
    $candidates = @(Get-Command 'git.exe' -CommandType Application -All -ErrorAction SilentlyContinue | ForEach-Object { $_.Source })
    foreach ($root in @($env:ProgramFiles,$env:LOCALAPPDATA)) {
        if ($root) { $candidates += Join-Path $root 'Git/cmd/git.exe'; $candidates += Join-Path $root 'Programs/Git/cmd/git.exe' }
    }
    foreach ($candidate in ($candidates | Select-Object -Unique)) {
        if ([IO.File]::Exists($candidate)) {
            try { if ((Capture $candidate @('--version')) -match '^git version \d+\.') { return $candidate } }
            catch { Write-Verbose $_.Exception.Message }
        }
    }
    return ''
}

function Ensure-Git([string] $Root) {
    $exe = Find-Git
    if (-not $exe) {
        try { $exe = Get-PortableTool $Root 'MinGit' 'git-for-windows/git' '^MinGit-[0-9]+(?:\.[0-9]+)+-64-bit\.zip$' 'cmd/git.exe' '^git version \d+\.' }
        catch {
            if ($NoInstall -or -not (Test-ToolUnavailable $_.Exception)) { throw }
            Write-Warning $_.Exception.Message
            Install-FallbackPackage 'Git.Git'
            $exe = Find-Git
            if (-not $exe) { throw 'Git unavailable after WinGet installation.' }
        }
    }
    # Expose Git to subprocesses only. The outer finally restores PATH.
    $env:Path = [IO.Path]::GetDirectoryName($exe) + [IO.Path]::PathSeparator + $env:Path
    Write-Host "Git: $exe"
    return $exe
}

function Test-Source([string] $Path) {
    foreach ($relative in @('pubspec.yaml','pubspec.lock','BUILDING.md','lib\main.dart','windows\CMakeLists.txt','.github\workflows\build-windows.yml','assets\lib\windows\NativeLibrary.dll')) {
        if (-not (Test-Path -LiteralPath (Join-Path $Path $relative) -PathType Leaf)) { return $false }
    }
    return ((Get-Content -LiteralPath (Join-Path $Path 'pubspec.yaml') -Raw) -match '(?m)^name:\s*nyrna\s*$')
}
function Find-SourceRoot([string] $Start) {
    $current = Get-FullPath $Start
    while ($current) {
        if (Test-Source $current) { return $current }
        if ((Test-Path -LiteralPath (Join-Path $current 'pubspec.yaml')) -and (Get-Content -LiteralPath (Join-Path $current 'pubspec.yaml') -Raw) -match '(?m)^name:\s*nyrna\s*$') { throw "Incomplete Nyrna source: $current" }
        # Do not escape a different repository into an unrelated ancestor.
        if (Test-Path -LiteralPath (Join-Path $current '.git')) { break }
        $current = [IO.Path]::GetDirectoryName($current)
    }
}
function Assert-Standalone([string] $Git, [string] $Path) {
    if (-not (Test-Source $Path)) { throw "Incomplete or unrelated source directory: $Path" }
    $root = Capture $Git @('-C',$Path,'rev-parse','--show-toplevel')
    if ((Get-FullPath $root) -ne (Get-FullPath $Path)) { throw "Not the root of a Git checkout: $Path" }
    $origin = Capture $Git @('-C',$Path,'remote','get-url','origin')
    if ($origin.TrimEnd('/') -notin @($sourceUrl,$sourceUrl.Substring(0,$sourceUrl.Length-4))) { throw "Unexpected standalone origin: $origin" }
    $branch = Capture $Git @('-C',$Path,'rev-parse','--abbrev-ref','HEAD')
    if ($branch -cne $upstreamBranch) { throw "Standalone checkout must be on $upstreamBranch, not $branch." }
}
function Select-Target {
    if ($Target) { return $Target }
    if ([Console]::IsInputRedirected) { throw 'Specify -Target for noninteractive input.' }
    $choice = Read-BuildSelection @('Portable ZIP','Windows installer (EXE)','Both','Unpacked release')
    return @('','Portable','Installer','Both','Unpacked')[[int]$choice]
}
function Confirm-Build([bool] $SeparateDart = $false) {
    if ($AssumeYes) { return $true }
    if ([Console]::IsInputRedirected) { throw 'Specify -Target and -AssumeYes for noninteractive input.' }
    if ($SeparateDart) { Write-Host 'Continuing also approves the Dart workspace shown above.' }
    return ((Read-MenuChoice 'Continue? [Y/N]' @('Y','N')) -ieq 'Y')
}

# Supported upstream declarations are parsed as data, never executed.
function Get-UniqueValue([string] $Content, [string] $Pattern, [string] $Description) {
    $values = @([regex]::Matches($Content,$Pattern) | ForEach-Object { $_.Groups['value'].Value } | Select-Object -Unique)
    if ($values.Count -ne 1 -or -not $values[0]) { throw "Missing or ambiguous $Description. Review the selected upstream revision." }
    return $values[0]
}
function Read-SdkRange([string] $Value, [string] $Description) {
    # The current upstream uses lower-inclusive and optional upper-exclusive stable versions.
    if ($Value.Trim() -notmatch '^>=(?<min>\d+\.\d+\.\d+)(?:\s+<(?<max>\d+\.\d+\.\d+))?$') { throw "Unsupported SDK constraint ($Description): $Value" }
    $min = [version]$Matches['min']; $max = $null
    if ($Matches.ContainsKey('max') -and $Matches['max']) { $max = [version]$Matches['max'] }
    if ($null -ne $max -and $min -ge $max) { throw "Empty SDK constraint: $Description" }
    return [pscustomobject]@{ Min=$min; Max=$max }
}
function Get-YamlSection([string] $Content, [string] $Name) {
    $pattern = '(?m)^' + [regex]::Escape($Name) + ':[ \t]*(?:#[^\r\n]*)?\r?\n(?<value>(?:(?:[ \t]+[^\r\n]*|[ \t]*)\r?\n)*)'
    # Append newline for files without one. A top-level key terminates the block.
    return (Get-UniqueValue ($Content + "`n") $pattern "$Name section")
}
function Get-YamlScalar([string] $Content, [string] $Name, [string] $Description, [switch] $Optional) {
    $pattern = '(?m)^  ' + [regex]::Escape($Name) + ':[ \t]*(?<value>[^\r\n#]+?)[ \t]*(?:#[^\r\n]*)?\r?$'
    $entries = @([regex]::Matches($Content,$pattern))
    if ($Optional -and $entries.Count -eq 0) { return '' }
    if ($entries.Count -ne 1) { throw "Missing or ambiguous $Description" }
    return $entries[0].Groups['value'].Value.Trim().Trim('"',"'")
}
function Read-RepositoryRequirements([string] $Root) {
    $manifest = Get-Content -LiteralPath (Join-Path $Root 'pubspec.yaml') -Raw
    $lock = Get-Content -LiteralPath (Join-Path $Root 'pubspec.lock') -Raw
    $ci = Get-Content -LiteralPath (Join-Path $Root '.github\workflows\build-windows.yml') -Raw
    $cmake = Get-Content -LiteralPath (Join-Path $Root 'windows\CMakeLists.txt') -Raw
    $version = Get-UniqueValue $manifest '(?m)^version:[ \t]*["'']?(?<value>\d+\.\d+\.\d+)(?:\+\d+)?["'']?[ \t]*\r?$' 'application version in pubspec.yaml'
    $environment = Get-YamlSection $manifest 'environment'
    $sdks = Get-YamlSection $lock 'sdks'
    $dart = @((Read-SdkRange (Get-YamlScalar $environment 'sdk' 'manifest Dart SDK') 'pubspec.yaml'),(Read-SdkRange (Get-YamlScalar $sdks 'dart' 'locked Dart SDK') 'pubspec.lock'))
    $flutter = @((Read-SdkRange (Get-YamlScalar $sdks 'flutter' 'locked Flutter SDK') 'pubspec.lock'))
    $manifestFlutter = Get-YamlScalar $environment 'flutter' 'manifest Flutter SDK' -Optional
    if ($manifestFlutter) { $flutter += (Read-SdkRange $manifestFlutter 'pubspec.yaml Flutter') }
    if ($ci -notmatch '(?m)^\s*uses:\s*subosito/flutter-action@v\d+\s*$') { throw 'Unsupported Flutter setup action in the Windows workflow.' }
    # The supported workflow uses the action default stable channel or literal stable and an optional exact version.
    $selectors = @([regex]::Matches($ci,'(?m)^\s*flutter-version:\s*(?<value>[^\r\n#]+)') | ForEach-Object { $_.Groups['value'].Value.Trim().Trim('"',"'") })
    if ($ci -match '(?m)^\s*flutter-version-file\s*:') { throw 'Unsupported Flutter version-file selector; inspect the upstream workflow.' }
    $channels = @([regex]::Matches($ci,'(?m)^\s*channel:\s*(?<value>[^\r\n#]+)') | ForEach-Object { $_.Groups['value'].Value.Trim().Trim('"',"'") })
    if (@($channels | Where-Object { $_ -cne 'stable' }).Count -gt 0 -or $selectors.Count -gt 1 -or ($selectors.Count -eq 1 -and $selectors[0] -notmatch '^\d+\.\d+\.\d+$')) { throw 'Unsupported Flutter CI channel/version selector.' }
    $pin = if ($selectors.Count -eq 1) { $selectors[0] } else { '' }
    if ($FlutterVersion) {
        if ($FlutterVersion -notmatch '^\d+\.\d+\.\d+$' -or ($pin -and $pin -ne $FlutterVersion)) { throw 'Requested Flutter version is invalid or conflicts with the upstream CI pin.' }
        $pin = $FlutterVersion
    }
    $cmakeMin = [version](Get-UniqueValue $cmake '(?im)^\s*cmake_minimum_required\s*\(\s*VERSION\s+(?<value>\d+\.\d+(?:\.\d+)?)(?=\s|\)|\.\.\.)' 'Windows CMake minimum')
    $build = Get-Content -LiteralPath (Join-Path $Root 'BUILDING.md') -Raw
    if ($build -notmatch 'flutter pub get' -or $build -notmatch 'dart run build_runner build --delete-conflicting-outputs' -or $build -notmatch 'flutter build windows' -or $manifest -notmatch '(?m)^  build_runner:') { throw 'Upstream build steps changed; review BUILDING.md and pubspec.yaml.' }
    if ($script:SelectedTarget -in @('Installer','Both')) {
        $iss = Join-Path $Root 'packaging\windows\inno_setup.iss'
        if (-not (Test-Path -LiteralPath $iss -PathType Leaf)) { throw 'Missing official Inno Setup script.' }
        $text = Get-Content -LiteralPath $iss -Raw
        if ($text -notmatch '(?im)^\s*Source:\s*"build\\windows\\x64\\runner\\Release\\\*"' -or $text -notmatch '(?m)^AppVersion=\{#AppVersion\}\s*$') { throw 'Unsupported upstream Inno Setup layout; review before packaging.' }
    }
    foreach ($ranges in @(@($dart),@($flutter))) {
        $minimumRange = $ranges | Sort-Object Min -Descending | Select-Object -First 1
        $upper = @($ranges | Where-Object { $null -ne $_.Max } | Sort-Object Max)
        if ($upper.Count -gt 0 -and $minimumRange.Min -ge $upper[0].Max) { throw 'Upstream SDK constraints have no compatible version.' }
    }
    if ($pin -and -not (Test-SdkVersion ([version]$pin) $flutter)) { throw 'The exact Flutter selector conflicts with the declared Flutter SDK range.' }
    $effectiveCMake = if ($cmakeMin -lt [version]'3.21') { [version]'3.21' } else { $cmakeMin }
    return [pscustomobject]@{ Version=$version; Dart=$dart; Flutter=$flutter; Pin=$pin; CMake=$effectiveCMake; UpstreamCMake=$cmakeMin; LockedPackages=(Read-LockedSdkPackages (Join-Path $Root 'pubspec.lock')) }
}
# Read the supported Pub lockfile Git records as data. Recovery only applies to
# full immutable refs, with a matching resolved-ref and an unambiguous HTTPS URL.
function Get-LockedGitDependencies([string] $Lockfile) {
    $content = Get-Content -LiteralPath $Lockfile -Raw
    $packages = Get-YamlSection $content 'packages'
    $blocks = @([regex]::Matches($packages + "`n", '(?m)^  (?<name>[a-zA-Z0-9_]+):[ \t]*\r?\n(?<body>(?:^ {4}[^\r\n]*\r?\n|^[ \t]*\r?\n)*)'))
    foreach ($block in $blocks) {
        $body = $block.Groups['body'].Value
        if ($body -notmatch '(?m)^    source:[ \t]*git[ \t]*\r?$') { continue }
        $ref = Get-UniqueValue $body '(?m)^      ref:[ \t]*["'']?(?<value>[^\s"'']+)["'']?[ \t]*\r?$' 'Git ref in pubspec.lock'
        $resolved = Get-UniqueValue $body '(?m)^      resolved-ref:[ \t]*["'']?(?<value>[0-9a-fA-F]{40})["'']?[ \t]*\r?$' 'resolved Git ref in pubspec.lock'
        $url = Get-UniqueValue $body '(?m)^      url:[ \t]*["'']?(?<value>[^\s"'']+)["'']?[ \t]*\r?$' 'Git URL in pubspec.lock'
        if ($ref -notmatch '^[0-9a-fA-F]{40}$' -or $ref -ne $resolved) { continue }
        # Only the reviewed public GitHub URL shape is eligible for this fallback.
        if ($url -notmatch '^https://github\.com/[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+(?:\.git)?$') { continue }
        $path = Get-UniqueValue $body '(?m)^      path:[ \t]*["'']?(?<value>[^\s"'']+)["'']?[ \t]*\r?$' 'Git package path in pubspec.lock'
        # Git tree paths are relative and use forward slashes even on Windows.
        if ($path -ne '.' -and ($path -notmatch '^[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*$' -or @($path -split '/' | Where-Object { $_ -in @('.','..') }).Count -gt 0)) { continue }
        $manifestPath = if ($path -ceq '.') { 'pubspec.yaml' } else { "$path/pubspec.yaml" }
        [pscustomobject]@{ Name=$block.Groups['name'].Value; Ref=$resolved.ToLowerInvariant(); Url=$url; ManifestPath=$manifestPath }
    }
}

# Pub uses a bare canonical clone keyed by the SHA-1 of the original URL.
# Verify the real clone and its origin before writing anything to the cache.
function Get-PubGitCachePath([string] $CacheRoot, [string] $Url) {
    $name = ([uri]$Url).Segments[-1]
    if ($name.EndsWith('.git',[StringComparison]::Ordinal)) { $name = $name.Substring(0,$name.Length - 4) }
    $name = [regex]::Replace($name,'[^a-zA-Z0-9._-]','_')
    if ($name.Length -gt 50) { $name = $name.Substring(0,50) }
    $sha1 = [Security.Cryptography.SHA1]::Create()
    try { $hash = [BitConverter]::ToString($sha1.ComputeHash([Text.Encoding]::UTF8.GetBytes($Url))).Replace('-','').ToLowerInvariant() }
    finally { $sha1.Dispose() }
    return (Join-Path (Join-Path $CacheRoot 'git\cache') "$name-$hash")
}
function Repair-LockedGitRef([string] $Git, [string] $CacheRoot, $Dependency) {
    if ($NoInstall) { throw 'Git dependency recovery is disabled by -NoInstall.' }
    $cache = Get-PubGitCachePath $CacheRoot $Dependency.Url
    if (-not (Test-Path -LiteralPath $cache -PathType Container)) { throw "Pub's expected Git cache is missing: $cache. No repository was modified." }
    Assert-SafeDirectory $cache
    if ((Capture $Git @('-C',$cache,'rev-parse','--is-bare-repository')) -cne 'true' -or (Capture $Git @('-C',$cache,'remote','get-url','origin')) -cne $Dependency.Url) { throw "Pub Git cache does not match the locked origin: $cache" }
    Write-Host "Package: $($Dependency.Name)"
    Write-Host "Origin:  $($Dependency.Url)"
    Write-Host "Commit:  $($Dependency.Ref)"
    Write-Host "Manifest: $($Dependency.ManifestPath)"
    $actual = Capture $Git @('-C',$cache,'rev-parse','--verify',($Dependency.Ref + '^{commit}')) @(0,128)
    if (-not $actual) {
        Write-Host 'Fetching the exact locked commit directly; no dependency version will change.'
        Run $Git @('-C',$cache,'fetch','--no-tags','--no-recurse-submodules','origin',$Dependency.Ref)
        $actual = Capture $Git @('-C',$cache,'rev-parse','--verify',($Dependency.Ref + '^{commit}'))
    } else {
        Write-Host 'The exact Git commit is already present; checking its package manifest.'
    }
    if ($actual -cne $Dependency.Ref) { throw 'Git object does not match the locked commit.' }
    $objectPath = $Dependency.Ref + ':' + $Dependency.ManifestPath
    # Pub can report any git show failure as a missing file. Prove the exact
    # locked tree contains a regular Git blob before retrying the resolver.
    $kind = Capture $Git @('-C',$cache,'cat-file','-t',$objectPath) @(0,128)
    if ($kind -cne 'blob') { throw "The exact commit does not contain a readable package manifest at $($Dependency.ManifestPath). Review the locked upstream URL, ref and path; no alternate dependency will be used." }
    Write-Host 'Exact locked package manifest verified.' -ForegroundColor Green
    # Retain this exact object locally even when it is no longer on a branch.
    # This never creates a remote ref or changes a source checkout.
    Run $Git @('-C',$cache,'update-ref',('refs/nyrna-bootstrapper/' + $Dependency.Ref),$Dependency.Ref)
    Write-Host 'Exact locked Git commit verified and retained in the Pub cache.' -ForegroundColor Green
}
function Get-MissingLockedGitRef([string] $Output) {
    $failure = [regex]::Match($Output,"(?i)Could not find git ref '([0-9a-f]{40})'\s*\(fatal:\s*bad object\s+\1\b")
    if ($failure.Success) { return $failure.Groups[1].Value.ToLowerInvariant() }
    return ''
}
# Match only reviewed Pub diagnostics to immutable records in the selected lockfile.
# A missing-file diagnostic can mask a missing Git object on a fresh Pub cache.
function Get-LockedGitRecoveryCandidate([string] $Output, [string] $Lockfile) {
    $ref = Get-MissingLockedGitRef $Output
    if ($ref) {
        $records = @(Get-LockedGitDependencies $Lockfile | Where-Object { $_.Ref -ceq $ref })
        if ($records.Count -gt 0 -and @($records | Select-Object -ExpandProperty Url -Unique).Count -eq 1) { return $records[0] }
        return
    }
    $failures = @([regex]::Matches($Output,'(?m)^[ \t]*Could not find a file named "(?<path>[^"\r\n]+)" in (?<url>https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+) (?<ref>[0-9a-fA-F]{40})\.[ \t]*\r?$'))
    if ($failures.Count -ne 1) { return }
    $failure = $failures[0]
    $ref = $failure.Groups['ref'].Value.ToLowerInvariant()
    $url = $failure.Groups['url'].Value
    $path = $failure.Groups['path'].Value
    $records = @(Get-LockedGitDependencies $Lockfile | Where-Object { $_.Ref -ceq $ref -and $_.Url -ceq $url -and $_.ManifestPath -ceq $path })
    if ($records.Count -eq 1) { return $records[0] }
}
function Restore-LockedPubPackages([string] $Flutter, [string] $Git, [string] $Lockfile, [string] $CacheRoot) {
    $arguments = @('pub','get','--enforce-lockfile')
    if ($NoInstall) { Run $Flutter ($arguments + '--offline'); return }
    $lockHash = (Get-FileHash -LiteralPath $Lockfile -Algorithm SHA256).Hash
    $recovered = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    while ($true) {
        $lines = [Collections.Generic.List[string]]::new()
        $previous = $ErrorActionPreference
        try {
            $ErrorActionPreference = 'Continue'
            Write-Host "> $Flutter $($arguments -join ' ')" -ForegroundColor DarkGray
            & $Flutter @arguments 2>&1 | ForEach-Object {
                $line = if ($_ -is [Management.Automation.ErrorRecord]) { $_.Exception.Message } else { [string]$_ }
                # Windows PowerShell wraps native stderr; blank native lines can
                # become a bare RemoteException type name, not a useful diagnostic.
                if ($line -eq 'System.Management.Automation.RemoteException') { $line = '' }
                $lines.Add($line); Write-Host $line
            }
            $code = $LASTEXITCODE
        } finally { $ErrorActionPreference = $previous }
        if ((Get-FileHash -LiteralPath $Lockfile -Algorithm SHA256).Hash -ne $lockHash) { throw 'Pub changed the upstream lockfile; refusing an unlocked build.' }
        if ($code -eq 0) { return }
        $output = $lines -join "`n"
        # Do not retry arbitrary network, resolver, compiler or checksum failures.
        $dependency = Get-LockedGitRecoveryCandidate $output $Lockfile
        if ($null -eq $dependency) { throw "Locked Pub dependency restoration failed ($code). Review the resolver diagnostics above. No dependency was upgraded or substituted. SDK pin checks are a preflight, not a substitute for Pub's full dependency solver." }
        $key = $dependency.Url + ' ' + $dependency.Ref
        if (-not $recovered.Add($key)) { throw "Pub still cannot read locked Git commit $($dependency.Ref) from $($dependency.Url) after one verified recovery. Review the resolver diagnostics; no further retry or substitution is permitted." }
        Step 'Recovering a locked Git dependency'
        try { Repair-LockedGitRef $Git $CacheRoot $dependency }
        catch { throw "Unable to recover exact locked commit $($dependency.Ref) from $($dependency.Url): $($_.Exception.Message). No dependency was substituted. Review the Git cache and upstream reference." }
        Step 'Retrying locked Dart dependency restoration'
    }
}

# Read locked package versions and identify SDK-provided packages without evaluating YAML.
# Runtime dependencies of these SDK packages can pin hosted packages independently
# of the SDK minimums. A newer SDK is not necessarily lockfile-compatible.
function Read-LockedSdkPackages([string] $Lockfile) {
    $packages = Get-YamlSection (Get-Content -LiteralPath $Lockfile -Raw) 'packages'
    $versions = @{}
    $sdk = [Collections.Generic.List[string]]::new()
    $blocks = @([regex]::Matches($packages + "`n", '(?m)^  (?<name>[a-zA-Z0-9_]+):[ \t]*\r?\n(?<body>(?:^ {4}[^\r\n]*\r?\n|^[ \t]*\r?\n)*)'))
    if ($blocks.Count -eq 0) { throw 'No package records found in pubspec.lock.' }
    foreach ($block in $blocks) {
        $name = $block.Groups['name'].Value
        $body = $block.Groups['body'].Value
        if ($versions.ContainsKey($name)) { throw "Duplicate locked package: $name" }
        $versions[$name] = Get-UniqueValue $body '(?m)^    version:[ \t]*["'']?(?<value>\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.+-]+)?)["'']?[ \t]*\r?$' "version of locked package $name"
        $kind = Get-UniqueValue $body '(?m)^    source:[ \t]*(?<value>[a-z]+)[ \t]*\r?$' "source of locked package $name"
        if ($kind -eq 'sdk') {
            $provider = Get-UniqueValue $body '(?m)^    description:[ \t]*["'']?(?<value>[a-z]+)["'']?[ \t]*\r?$' "SDK provider of $name"
            if ($provider -cne 'flutter') { throw "Unsupported locked SDK package provider: $name ($provider)" }
            $sdk.Add($name)
        }
    }
    if ($sdk.Count -eq 0) { throw 'No Flutter SDK packages found in pubspec.lock.' }
    # Check direct Flutter packages first; transitive SDK packages are checked too.
    return [pscustomobject]@{ Versions=$versions; SdkPackages=@($sdk | Sort-Object -Property @{Expression={if ($_ -eq 'flutter') { 0 } elseif ($_ -eq 'flutter_test') { 1 } else { 2 }}},@{Expression={$_}}) }
}

# Check exact dependency constraints, not dev_dependencies of the SDK packages.
# Nonliteral ranges are left to Pub's authoritative locked resolution.
function Get-SdkPinConflicts([string] $Manifest, [string] $Package, $LockedPackages) {
    if ($Manifest -notmatch ('(?m)^name:[ \t]*["'']?' + [regex]::Escape($Package) + '["'']?[ \t]*\r?$')) { throw "Unexpected Flutter SDK manifest identity: $Package" }
    if ($Manifest -notmatch '(?m)^dependencies:[ \t]*(?:#[^\r\n]*)?\r?$') {
        if ($Manifest -match '(?m)^dependencies:') { throw "Unsupported Flutter SDK dependencies section: $Package" }
        return
    }
    $dependencies = Get-YamlSection $Manifest 'dependencies'
    $pins = @([regex]::Matches($dependencies,'(?m)^  (?<name>[a-zA-Z0-9_]+):[ \t]*["'']?(?<version>\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.+-]+)?)["'']?[ \t]*(?:#[^\r\n]*)?\r?$'))
    foreach ($pin in $pins) {
        $name = $pin.Groups['name'].Value; $version = $pin.Groups['version'].Value
        if (-not $LockedPackages.Versions.ContainsKey($name)) { "$Package requires $name $version, but it is absent from pubspec.lock." }
        elseif ($LockedPackages.Versions[$name] -cne $version) { "$Package requires $name $version; pubspec.lock requires $($LockedPackages.Versions[$name])." }
    }
}

# Flutter framework packages live in packages/. The generated sky_engine package
# is stored in the installed engine cache; its source lives in the engine tree.
function Test-FlutterSdkPins($Requirements, [string] $Root = '', [string] $Release = '') {
    $ProgressPreference = 'SilentlyContinue'
    if ([bool]$Root -eq [bool]$Release) { throw 'Specify exactly one local SDK root or official Flutter release.' }
    if ($Release -and $Release -notmatch '^\d+\.\d+\.\d+$') { throw 'Invalid official Flutter release selector.' }
    foreach ($package in $Requirements.LockedPackages.SdkPackages) {
        if ($Root) {
            $relative = if ($package -eq 'sky_engine') { 'bin\cache\pkg\sky_engine\pubspec.yaml' } else { "packages\$package\pubspec.yaml" }
            $path = Join-Path $Root $relative
            if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
                Write-Host "SDK package manifest is missing: $relative" -ForegroundColor Yellow
                return $false
            }
            $manifest = Get-Content -LiteralPath $path -Raw
        } else {
            $relative = if ($package -eq 'sky_engine') { 'engine/src/flutter/sky/packages/sky_engine/pubspec.yaml' } else { "packages/$package/pubspec.yaml" }
            $url = "https://raw.githubusercontent.com/flutter/flutter/$Release/$relative"
            try { $manifest = (Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 30).Content }
            catch { throw "Unable to read official Flutter $Release SDK manifest ($package): $($_.Exception.Message). No unchecked SDK will be downloaded." }
        }
        $conflicts = @(Get-SdkPinConflicts $manifest $package $Requirements.LockedPackages)
        if ($conflicts.Count -gt 0) {
            foreach ($conflict in $conflicts) { Write-Host "  $conflict" -ForegroundColor Yellow }
            return $false
        }
    }
    return $true
}

function Test-SdkVersion([version] $Version, $Ranges) {
    foreach ($range in $Ranges) { if ($Version -lt $range.Min -or ($null -ne $range.Max -and $Version -ge $range.Max)) { return $false } }
    return $true
}
function Test-FlutterVersion([string] $Flutter, [string] $Dart, $Requirements) {
    if ($Flutter -notmatch '^\d+\.\d+\.\d+$' -or $Dart -notmatch '^\d+\.\d+\.\d+$') { return $false }
    return ((-not $Requirements.Pin -or $Flutter -eq $Requirements.Pin) -and (Test-SdkVersion ([version]$Flutter) $Requirements.Flutter) -and (Test-SdkVersion ([version]$Dart) $Requirements.Dart))
}
function Test-PeX64([string] $Path, [switch] $AllowX86) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    $stream = [IO.File]::OpenRead($Path)
    $reader = [IO.BinaryReader]::new($stream)
    try {
        if ($stream.Length -lt 64 -or $reader.ReadUInt16() -ne 0x5A4D) { return $false }
        $stream.Position = 60; $offset = $reader.ReadUInt32()
        if ([long]$offset + 6 -gt $stream.Length) { return $false }
        $stream.Position = $offset
        if ($reader.ReadUInt32() -ne 0x4550) { return $false }
        $machine = $reader.ReadUInt16()
        return ($machine -eq 0x8664 -or ($AllowX86 -and $machine -eq 0x014C))
    } finally { $reader.Dispose() }
}
function Assert-DartPath([string] $Path, [string] $Label) {
    Assert-BuildPathWhitespaceFree $Path $Label
    if ($Path -match '[()]') {
        throw "$Label contains parentheses: $Path. Dart native hooks can truncate this path. Select a directory without spaces or parentheses."
    }
}

function Resolve-DartWorkspace([string] $Base, [string] $LocalRoot, [bool] $Explicit, [bool] $Unattended) {
    if ($Base -notmatch '[()]') { return $Base }
    if ($Explicit -or $Unattended -or -not $LocalRoot -or $LocalRoot -match '[\s()]') {
        throw "Dart hooks cannot use $Base. Specify -BaseDir with a local path without spaces or parentheses."
    }
    # Isolate each toolchain without changing any existing user directories.
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $key = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Base.ToUpperInvariant()))).Replace('-','').Substring(0,16)
    } finally { $sha.Dispose() }
    return (Join-Path $LocalRoot "Nyrna\$key")
}

function Read-FlutterMachineVersion([string] $Launcher) {
    $previous = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $lines = @(& $Launcher --version --machine 2>&1)
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = $previous }
    $details = ($lines | ForEach-Object { $_.ToString() }) -join "`n"
    if ($code -ne 0) { throw "Flutter startup failed (exit $code): $Launcher --version --machine`n$details" }
    $stdout = @($lines | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
    $text = ($stdout -join "`n").Trim()
    if (-not $text) { throw "Flutter returned no machine version: $Launcher`n$details" }
    return $text
}

function Get-FlutterInfo([string] $Root, $Requirements, [switch] $Required) {
    $flutter = Join-Path $Root 'bin\flutter.bat'; $dart = Join-Path $Root 'bin\dart.bat'
    if (-not (Test-Path -LiteralPath $flutter -PathType Leaf) -or -not (Test-Path -LiteralPath $dart -PathType Leaf)) { return }
    # Do not initialize a missing embedded SDK during discovery (especially -NoInstall).
    if (-not (Test-PeX64 (Join-Path $Root 'bin\cache\dart-sdk\bin\dart.exe'))) { return }
    try {
        $raw = Read-FlutterMachineVersion $flutter
        if (-not $raw.StartsWith('{')) {
            $raw = Get-UniqueValue $raw '(?s)(?<value>\{\s*"frameworkVersion".*\})\s*$' 'Flutter machine-version JSON'
        }
        $json = $raw | ConvertFrom-Json
        $fv = [string](Get-Property $json 'frameworkVersion'); $dv = [string](Get-Property $json 'dartSdkVersion')
        if ((Get-Property $json 'channel') -cne 'stable' -or -not (Test-FlutterVersion $fv $dv $Requirements)) { return }
        if (-not (Test-FlutterSdkPins $Requirements -Root $Root)) {
            Write-Host "Flutter $fv does not match the locked SDK package pins; preserving this installation." -ForegroundColor Yellow
            return
        }
        return [pscustomobject]@{ Root=$Root; Flutter=$flutter; Dart=$dart; Version=$fv; DartVersion=$dv }
    } catch { if ($Required) { throw }; Write-Warning "Flutter probe failed at ${Root}: $($_.Exception.Message)" }
}
function Download-Verified([string] $URL, [string] $Archive, [string] $SHA256) {
    if ($SHA256 -notmatch '^[0-9a-fA-F]{64}$' -or $URL -notmatch '^https://storage\.googleapis\.com/flutter_infra_release/releases/stable/windows/') { throw 'Invalid official Flutter archive metadata.' }
    if (Test-Path -LiteralPath $Archive) {
        if ((Get-Item -LiteralPath $Archive -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Unsafe archive: $Archive" }
        Write-Host "Verifying cached archive SHA-256: $Archive"
        if ((Get-FileHash -LiteralPath $Archive -Algorithm SHA256).Hash -ne $SHA256) { throw "Cached archive hash mismatch: $Archive. Move it aside manually." }
        Write-Host 'Cached Flutter archive SHA-256 verified.' -ForegroundColor Green
        return
    }
    $partial = New-DownloadStagingPath $Archive
    $partialOwned = $false
    try {
        Write-Host "Downloading Flutter SDK archive: $URL"
        Write-Host "Destination: $Archive"
        $partialOwned = $true
        Receive-DownloadFile -Uri $URL -Path $partial -TimeoutSec 120 -NoRedirect
        Write-Host ('  Download complete: {0:N1} MiB.' -f ([IO.FileInfo]::new($partial).Length / 1MB))
        Write-Host 'Verifying downloaded archive SHA-256...'
        if ((Get-FileHash -LiteralPath $partial -Algorithm SHA256).Hash -ne $SHA256) { throw "SHA-256 mismatch: $URL" }
        [IO.File]::Move($partial,$Archive)
        Write-Host 'Flutter archive SHA-256 verified.' -ForegroundColor Green
    } finally { if ($partialOwned -and (Test-Path -LiteralPath $partial)) { Remove-Item -LiteralPath $partial -Force } }
}
# Legacy Windows PowerShell may reject long paths even with a modern OS.
# Use Unicode file APIs only for validated, local entries inside our new SDK stage.
function Initialize-NyrnaZipIO {
    if ('NyrnaSdk.ZipIO' -as [type]) { return }
    Add-Type -ErrorAction Stop -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace NyrnaSdk {
    public static class ZipIO {
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, ExactSpelling=true, SetLastError=true)]
        static extern bool CreateDirectoryW(string path, IntPtr security);
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, ExactSpelling=true, SetLastError=true)]
        static extern uint GetFileAttributesW(string path);
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, ExactSpelling=true, SetLastError=true)]
        static extern SafeFileHandle CreateFileW(string path, uint access, uint share, IntPtr sa, uint create, uint flags, IntPtr template);
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, ExactSpelling=true, SetLastError=true)]
        static extern bool DeleteFileW(string path);
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, ExactSpelling=true, SetLastError=true)]
        static extern bool RemoveDirectoryW(string path);

        public static void Write(string root, string file, Stream data, Stack<string> owned) {
            if (root.Length < 3 || root[1] != ':' || root[2] != '\\' || !file.StartsWith(root, StringComparison.OrdinalIgnoreCase))
                throw new IOException("Expected a local SDK entry");
            string prefix = @"\\?\" + root;
            string dest = @"\\?\" + file;
            for (int i = prefix.Length; i < dest.Length; i++) {
                if (dest[i] != '\\') continue;
                string dir = dest.Substring(0,i);
                if (CreateDirectoryW(dir,IntPtr.Zero)) owned.Push(dir + "\\");
                else {
                    int error = Marshal.GetLastWin32Error();
                    if (error != 183) throw new Win32Exception(error,dir);
                    if ((GetFileAttributesW(dir) & 0x410) != 0x10) throw new IOException("Unsafe directory: " + dir);
                }
            }
            if (data == null) return;
            using (SafeFileHandle h = CreateFileW(dest,0x40000000,0,IntPtr.Zero,1,128,IntPtr.Zero)) {
                if (h.IsInvalid) throw new Win32Exception(Marshal.GetLastWin32Error(),dest);
                owned.Push(dest);
                using (FileStream output = new FileStream(h,FileAccess.Write)) data.CopyTo(output);
            }
        }
        public static void Rollback(Stack<string> owned) {
            while (owned.Count != 0) {
                string key = owned.Pop();
                bool ok = key.EndsWith("\\",StringComparison.Ordinal) ? RemoveDirectoryW(key.TrimEnd('\\')) : DeleteFileW(key);
                if (!ok) throw new Win32Exception(Marshal.GetLastWin32Error(),key);
            }
        }
    }
}
'@
}

function Expand-ToolZip([string] $Archive, [string] $Stage, [string] $RequiredRoot = '', [string] $FinalRoot = '', [Collections.Generic.Stack[string]] $Owned = [Collections.Generic.Stack[string]]::new()) {
    $ProgressPreference = 'Continue'
    $activity = 'Extracting ' + [IO.Path]::GetFileName($Archive)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    Add-Type -AssemblyName System.IO.Compression -ErrorAction Stop
    $stream = [IO.File]::OpenRead($Archive)
    $zip = $null
    try {
        $zip = [IO.Compression.ZipArchive]::new($stream,[IO.Compression.ZipArchiveMode]::Read,$true)
        $total = $zip.Entries.Count
        if (-not $total) { throw "Empty ZIP: $Archive" }
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $flutterKit = $RequiredRoot -ceq 'flutter'
        $deep = [Collections.Generic.List[object]]::new()
        $kept = [Collections.Generic.List[object]]::new($total)
        $paths = [Collections.Generic.List[string]]::new($total)
        $separator = [IO.Path]::DirectorySeparatorChar
        $prefix = [IO.Path]::GetFullPath($Stage) + $separator
        $longestPrefix = $prefix
        if ($FinalRoot) {
            $published = [IO.Path]::GetFullPath($FinalRoot) + $separator
            if ($published.Length -gt $prefix.Length) { $longestPrefix = $published }
        }
        $attributesAvailable = $null -ne $zip.Entries[0].PSObject.Properties['ExternalAttributes']
        Write-Progress -Id 31 -Activity $activity -Status ('Checking {0:N0} entries' -f $total) -PercentComplete 0
        foreach ($entry in $zip.Entries) {
            $name = $entry.FullName.Replace('\','/')
            $directory = $name.EndsWith('/')
            if (($RequiredRoot -and -not $name.StartsWith($RequiredRoot + '/',[StringComparison]::OrdinalIgnoreCase)) -or $name -match '(^/|//|[\x00-\x1f:<>|?*"]|[ .](/|$)|(^|/)(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|/|$))' -or
                -not $name -or ($directory -and $entry.Length) -or
                ($attributesAvailable -and (($entry.ExternalAttributes -band 0x400) -or
                    (($entry.ExternalAttributes -shr 16) -band 0xF000) -eq 0xA000))) {
                throw "Unsafe ZIP entry: $name"
            }
            if ($flutterKit) {
                # Reject traversal before stripping the SDK's single wrapper.
                $name = $name.Substring(8)
                if (-not $name) { continue }
                if ($name -match '(^|/)\.{1,2}(/|$)|(^|/)[^/]{256,}(/|$)') { throw "Unsafe SDK entry: $name" }
            }
            # The root is canonical. Every component has been validated above.
            $path = $prefix + $name.Replace([char]'/',$separator)
            if (-not $flutterKit) { $path = [IO.Path]::GetFullPath($path) }
            if (-not $path.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase) -or
                -not $seen.Add($path.TrimEnd($separator))) { throw "Unsafe or duplicate ZIP entry: $name" }
            if ($longestPrefix.Length + $name.Length -ge 248) {
                if ($flutterKit) {
                    if ($longestPrefix.Length + $name.Length -gt 32760) { throw "SDK entry exceeds Windows extended path limit: $name" }
                    $deep.Add([pscustomobject]@{Entry=$entry; Path=$path; Directory=$directory})
                    continue
                }
                Assert-WindowsFilePath ($longestPrefix + $name) -Directory:$directory
            }
            $kept.Add($entry)
            $paths.Add($path)
        }
        $total = $kept.Count
        if (-not $total -and -not $deep.Count) { throw 'No usable entries in SDK archive.' }
        $native = $deep.Count -and $env:OS -eq 'Windows_NT'
        if ($native) { Initialize-NyrnaZipIO }
        $selection = [pscustomobject]@{ Entries = $kept }
        New-Item -ItemType Directory -Path $Stage -ErrorAction Stop | Out-Null
        try {
            Expand-ZipEntries $selection $paths $activity
        } catch {
            $cause = $_.Exception.GetBaseException()
            if ($cause -is [OperationCanceledException] -or $cause -is [Management.Automation.PipelineStoppedException] -or
                $cause -is [IO.InvalidDataException] -or $cause -is [UnauthorizedAccessException] -or
                $cause -is [Security.SecurityException] -or $cause -is [IO.PathTooLongException] -or
                ($cause.HResult -band 65535) -in @(39,112)) { throw }
            Write-Warning ".NET extraction failed: $($cause.Message). Retrying with Expand-Archive."
            [IO.Directory]::Delete($Stage,$true)
            New-Item -ItemType Directory -Path $Stage -ErrorAction Stop | Out-Null
            Write-Progress -Id 31 -Activity $activity -Status 'Retrying with Expand-Archive' -PercentComplete -1
            $retryZip = $null
            try {
                $inputZip = $Archive
                if ($flutterKit) {
                    # Mirror the exact selection for Expand-Archive, keeping the verified original intact.
                    $candidate = $Stage + '.zip'
                    $writer = [IO.File]::Open($candidate,'CreateNew','Write','None')
                    $retryZip = $candidate
                    try {
                        $copy = [IO.Compression.ZipArchive]::new($writer,[IO.Compression.ZipArchiveMode]::Create,$true)
                        try {
                            foreach ($item in $kept) {
                                $target = $copy.CreateEntry($item.FullName.Substring(8).Replace('\','/'),[IO.Compression.CompressionLevel]::NoCompression)
                                $sourceStream = $item.Open()
                                try {
                                    $sink = $target.Open()
                                    try { $sourceStream.CopyTo($sink) } finally { $sink.Dispose() }
                                } finally { $sourceStream.Dispose() }
                            }
                        } finally { $copy.Dispose() }
                    } finally { $writer.Dispose() }
                    $inputZip = $retryZip
                }
                & {
                    $ProgressPreference = 'SilentlyContinue'
                    Expand-Archive -LiteralPath $inputZip -DestinationPath $Stage -ErrorAction Stop
                }
            } finally { if ($retryZip) { [IO.File]::Delete($retryZip) } }
            # Older module versions can skip entries. Check the complete retry.
            for ($i = 0; $i -lt $total; $i++) {
                $path = $paths[$i]
                if ($path.EndsWith([string]$separator)) {
                    [void][IO.Directory]::CreateDirectory($path)
                } elseif (-not [IO.File]::Exists($path) -or [IO.FileInfo]::new($path).Length -ne $kept[$i].Length) {
                    throw "Incomplete Expand-Archive output: $path"
                }
            }
        }
        if ($deep.Count) {
            Write-Progress -Id 31 -Activity $activity -Status ('Writing {0:N0} long paths' -f $deep.Count) -PercentComplete -1
            foreach ($item in $deep) {
                if ($native) {
                    $data = $null
                    try {
                        if (-not $item.Directory) { $data = $item.Entry.Open() }
                        [NyrnaSdk.ZipIO]::Write($prefix,$item.Path,$data,$Owned)
                    } finally { if ($null -ne $data) { $data.Dispose() } }
                } elseif ($item.Directory) {
                    [void][IO.Directory]::CreateDirectory($item.Path)
                } else {
                    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($item.Path))
                    [IO.Compression.ZipFileExtensions]::ExtractToFile($item.Entry,$item.Path,$false)
                }
            }
        }
        Write-Host ('Extracted {0:N0} entries in {1:N1} s.' -f ($total + $deep.Count),$clock.Elapsed.TotalSeconds)
    } finally {
        if ($null -ne $zip) { $zip.Dispose() }
        $stream.Dispose()
        Write-Progress -Id 31 -Activity $activity -Completed
    }
}

function Expand-ZipEntries($Zip, $Paths, [string] $Activity) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop
    $total = $Zip.Entries.Count
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $parents = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $done = 0
    foreach ($entry in $Zip.Entries) {
        $path = $Paths[$done]
        if ($path.EndsWith([string][IO.Path]::DirectorySeparatorChar)) {
            [void][IO.Directory]::CreateDirectory($path)
        } else {
            $parent = [IO.Path]::GetDirectoryName($path)
            if ($parents.Add($parent)) { [void][IO.Directory]::CreateDirectory($parent) }
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry,$path,$false)
        }
        $done++
        if ($timer.ElapsedMilliseconds -ge 500 -or $done -eq $total) {
            $percent = [Math]::Floor(100.0 * $done / $total)
            Write-Progress -Id 31 -Activity $Activity -Status ('{0}% ({1:N0} / {2:N0} entries)' -f $percent,$done,$total) -PercentComplete $percent
            $timer.Restart()
        }
    }
}

function Extract-VerifiedZip([string] $Archive, [string] $Destination, [string] $RequiredRoot = 'flutter', [string] $Label = 'Flutter SDK', [string] $FinalRoot = '', [Collections.Generic.Stack[string]] $Owned = [Collections.Generic.Stack[string]]::new()) {
    Assert-SafeDirectory $Destination
    Write-Host "Extracting $Label to $Destination"
    Expand-ToolZip $Archive $Destination $RequiredRoot -FinalRoot $FinalRoot -Owned $Owned
}

# The release catalog includes historical records with different schemas.
# Normalize only supported candidates; never infer missing SDK versions or hashes.
function Select-FlutterRelease($Catalog, $Requirements, [scriptblock] $CheckPins) {
    $baseUrl = Get-Property $Catalog 'base_url'
    if ($baseUrl -isnot [string] -or $baseUrl -cne 'https://storage.googleapis.com/flutter_infra_release/releases') { throw 'Unexpected Flutter release catalog base URL.' }
    if ($null -eq $Catalog -or -not $Catalog.PSObject.Properties['releases'] -or $Catalog.releases -isnot [array] -or $Catalog.releases.Count -eq 0) { throw 'Missing or invalid Flutter release catalog entries.' }
    $compatibleReleases = @(foreach ($release in $Catalog.releases) {
        $channel = Get-Property $release 'channel'
        if ($channel -isnot [string] -or $channel -cne 'stable') { continue }
        $version = Get-Property $release 'version'
        if ($version -isnot [string] -or $version -notmatch '^\d+\.\d+\.\d+$') { continue }
        if ($Requirements.Pin -and $version -ne $Requirements.Pin) { continue }
        if (-not (Test-SdkVersion ([version]$version) $Requirements.Flutter)) { continue }
        $arch = Get-Property $release 'dart_sdk_arch'
        if ($null -ne $arch -and ($arch -isnot [string] -or $arch -cne 'x64')) { continue }
        $archive = Get-Property $release 'archive'
        if ($archive -isnot [string] -or $archive -cne "stable/windows/flutter_windows_${version}-stable.zip") { continue }
        $digest = Get-Property $release 'sha256'
        if ($digest -isnot [string] -or $digest -notmatch '^[a-fA-F0-9]{64}$') { continue }
        $dart = Get-Property $release 'dart_sdk_version'
        if ($dart -isnot [string] -or -not (Test-FlutterVersion $version $dart $Requirements)) { continue }
        [pscustomobject]@{ Version=$version; DartVersion=$dart; Archive=$archive; SHA256=$digest.ToLowerInvariant(); URL=($baseUrl + '/' + $archive) }
    })
    if ($compatibleReleases.Count -eq 0) { throw 'No official stable x64 Flutter archive satisfies all SDK constraints and required release metadata.' }
    # Resolve duplicate metadata before selecting any candidate. Prefer the lowest
    # stable release satisfying the SDK ranges AND exact locked SDK package pins.
    $ordered = @($compatibleReleases | Sort-Object -Property @{Expression={[version]$_.Version}})
    foreach ($group in @($ordered | Group-Object Version)) {
        if (@($group.Group | Select-Object -ExpandProperty SHA256 -Unique).Count -ne 1 -or @($group.Group | Select-Object -ExpandProperty DartVersion -Unique).Count -ne 1) { throw 'Conflicting Flutter archive digests or Dart versions for the selected release.' }
    }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($candidate in $ordered) {
        if (-not $seen.Add($candidate.Version)) { continue }
        if ($null -ne $CheckPins) {
            Write-Host "Checking Flutter $($candidate.Version) (Dart $($candidate.DartVersion)) against locked SDK package pins..."
            if (-not (& $CheckPins $candidate.Version $Requirements)) { continue }
        }
        return $candidate
    }
    throw 'No official stable x64 Flutter release matches the locked SDK package pins. Review the upstream lockfile or choose an explicitly compatible SDK; no dependencies were upgraded.'
}
function Ensure-Flutter($Requirements, [string] $CacheRoot, [string] $ArchiveRoot = $CacheRoot) {
    Assert-DartPath $CacheRoot 'Flutter cache'
    $ProgressPreference = 'SilentlyContinue'
    Step 'Checking Flutter SDK installations'
    $candidates = @()
    if ($FlutterDir) { $candidates += (Get-FullPath $FlutterDir) }
    else {
        foreach ($command in @(Get-Command flutter.bat -CommandType Application -All -ErrorAction SilentlyContinue)) { $candidates += (Split-Path -Parent (Split-Path -Parent $command.Source)) }
        if ($env:FLUTTER_ROOT) { $candidates += $env:FLUTTER_ROOT }
        $candidates += @(Join-Path $env:LOCALAPPDATA 'flutter'; Join-Path $env:USERPROFILE 'development\flutter'; 'C:\src\flutter'; 'C:\flutter')
        $candidates += @(Get-ChildItem -LiteralPath $CacheRoot -Directory -Filter 'f*' | Where-Object { $_.Name -match '^f\d+\.\d+\.\d+$' -and -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) } | Sort-Object -Property @{Expression={[version]$_.Name.Substring(1)};Descending=$true} | ForEach-Object { $_.FullName; Join-Path $_.FullName 'flutter' })
        $candidates += @(Get-ChildItem -LiteralPath $CacheRoot -Directory -Filter 'flutter-*-windows-x64' | Where-Object { -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) } | Sort-Object -Property @{Expression={if ($_.Name -match '^flutter-(\d+\.\d+\.\d+)-windows-x64$') {[version]$Matches[1]} else {[version]'0.0'}};Descending=$true} | ForEach-Object { Join-Path $_.FullName 'flutter' })
    }
    foreach ($candidate in ($candidates | Select-Object -Unique)) {
        if (-not $candidate -or -not (Test-Path -LiteralPath $candidate -PathType Container)) { continue }
        $candidate = Get-FullPath $candidate
        if ($candidate -match '[\s()]') {
            Write-Host "Skipping Flutter SDK with whitespace or parentheses in its path: $candidate" -ForegroundColor Yellow
            continue
        }
        Assert-SafeDirectory $candidate
        if ((Test-Within $candidate $source) -or (Test-Within $candidate $dist)) { throw 'Flutter SDK must be outside source and distribution directories.' }

        Write-Host "Probing Flutter SDK: $candidate"
        $info = Get-FlutterInfo $candidate $Requirements -Required:([bool]$FlutterDir)
        if ($null -ne $info) { Write-Host 'Reusing compatible Flutter SDK.' -ForegroundColor Green; return $info }
    }
    if ($FlutterDir) { throw "The selected Flutter SDK is missing or incompatible: $FlutterDir" }
    if ($NoInstall) { throw 'No compatible initialized Flutter SDK; installation disabled by -NoInstall.' }
    Step 'Resolving Flutter SDK from the official release catalog'
    Write-Host 'Downloading official Flutter release metadata...'
    $catalog = Invoke-RestMethod -Uri 'https://storage.googleapis.com/flutter_infra_release/releases/releases_windows.json' -UseBasicParsing
    Write-Host 'Selecting a compatible stable Windows x64 release...'
    $selected = Select-FlutterRelease $catalog $Requirements { param($Version,$Required) Test-FlutterSdkPins $Required -Release $Version }
    Write-Host "Selected Flutter $($selected.Version), Dart $($selected.DartVersion)."
    $destination = Join-Path $CacheRoot "f$($selected.Version)"
    if (Test-Path -LiteralPath $destination) { throw "Existing incompatible Flutter cache: $destination. Move it aside manually." }
    $downloads = Join-Path $ArchiveRoot 'downloads'; Ensure-Directory $downloads
    $legacy = [IO.Path]::Combine($downloads,([IO.Path]::GetFileNameWithoutExtension($selected.Archive) + '-' + $selected.SHA256 + '.zip'))
    $archive = Get-CompactCacheFile $downloads $selected.SHA256 '.zip'
    if ($legacy.Length -lt 260 -and [IO.File]::Exists($legacy)) { $archive = $legacy }
    Download-Verified $selected.URL $archive $selected.SHA256
    $stage = New-StagingPath $CacheRoot '.f' 8
    if (Test-Path -LiteralPath $stage) { throw 'Unexpected SDK staging directory collision.' }
    $ownedSdkPaths = [Collections.Generic.Stack[string]]::new()
    try {
        Extract-VerifiedZip $archive $stage -FinalRoot $destination -Owned $ownedSdkPaths
        Write-Host 'Validating and initializing the extracted Flutter SDK...'

        $info = Get-FlutterInfo $stage $Requirements -Required
        if ($null -eq $info) { throw 'Extracted Flutter SDK is incomplete or incompatible with the required channel, versions or package pins.' }
        if ($info.Version -ne $selected.Version -or $info.DartVersion -ne $selected.DartVersion) {
            throw "Expected Flutter $($selected.Version) / Dart $($selected.DartVersion), got Flutter $($info.Version) / Dart $($info.DartVersion)."
        }
        if ($ArchiveRoot -ne $CacheRoot) {
            Write-Host 'Checking Flutter warm startup before publishing the SDK...'
            $warm = Get-FlutterInfo $stage $Requirements -Required
            if ($null -eq $warm -or $warm.Version -ne $selected.Version -or $warm.DartVersion -ne $selected.DartVersion) {
                throw 'Flutter failed the second startup check. The SDK has not been published.'
            }
        }
        Write-Host "Publishing verified Flutter SDK: $destination"
        [IO.Directory]::Move($stage,$destination)
        $ownedSdkPaths.Clear()
    } finally {
        if (Test-Path -LiteralPath $stage) {
            try {
                if ($ownedSdkPaths.Count) { [NyrnaSdk.ZipIO]::Rollback($ownedSdkPaths) }
                Remove-OwnedTree $stage
            } catch { Write-Warning "Could not clean SDK staging directory $stage. $($_.Exception.Message)" }
        }
    }
    Write-Host 'Checking the installed Flutter SDK...'
    $info = Get-FlutterInfo $destination $Requirements -Required
    if ($null -eq $info) { throw 'Flutter SDK is not usable after provisioning.' }
    return $info
}

# Adapted from OpenHashTab-Build-Bootstrapper: inspect real files across all
# registered instances before modifying anything. Flutter also requires workload
# registration, so a physically complete but unregistered kit is not sufficient.
function Write-VsInstallerDiagnostics([datetime] $Started) {
    try {
        $tempRoot = [IO.Path]::GetTempPath()
        $logs = @(Get-ChildItem -LiteralPath $tempRoot -Filter 'dd_*.log' -File | Where-Object { $_.LastWriteTime -ge $Started.AddMinutes(-1) } | Sort-Object LastWriteTime -Descending)
        if ($logs.Count -eq 0) { Write-Warning "No recent Visual Studio setup logs found in $tempRoot."; return }
        Write-Host 'Visual Studio setup logs from this attempt:' -ForegroundColor Yellow
        foreach ($log in $logs) { Write-Host "  $($log.FullName)" }
        $archive = Join-Path $tempRoot ('Nyrna-VSSetup-' + [guid]::NewGuid().ToString('N') + '.zip')
        Compress-Archive -LiteralPath @($logs | ForEach-Object { $_.FullName }) -DestinationPath $archive
        Write-Host "Diagnostic archive: $archive" -ForegroundColor Yellow
        Write-Host 'Review the archive for personal information before sharing it.'
    } catch { Write-Warning "Unable to collect setup logs automatically: $($_.Exception.Message)" }
}
function Get-VcRuntimeVersion([string] $Arch) {
    $view = if ($Arch -eq 'x86') { 'Registry32' } else { 'Registry64' }
    $hive = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine',$view)
    try {
        $key = $hive.OpenSubKey("SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\$Arch")
        if ($null -eq $key) { return }
        try {
            if ($key.GetValue('Installed',0) -eq 1) {
                return [version]::new([int]$key.GetValue('Major'),[int]$key.GetValue('Minor'),[int]$key.GetValue('Bld'))
            }
        } finally { $key.Dispose() }
    } finally { $hive.Dispose() }
}

function Test-MissingX86PowerShell {
    return -not [IO.File]::Exists((Join-Path $env:SystemRoot 'SysWOW64\WindowsPowerShell\v1.0\powershell.exe'))
}

function Get-SetupRuntimePlan($Manifest,[string[]] $Architectures) {
    $id = 'Microsoft.VisualCpp.Redist.14.Latest'
    $packages = @($Manifest.packages | Where-Object { $_.id -eq $id })
    foreach ($arch in $Architectures) {
        $items = @($packages | Where-Object { $_.chip -eq $arch })
        if ($items.Count -ne 1 -or $items[0].version -notmatch '^14\.\d+\.\d+(?:\.\d+)?$') {
            throw "Ambiguous Visual C++ runtime metadata for $arch."
        }
        $package = $items[0]
        $version = [version]$package.version
        $target = [version]::new($version.Major,$version.Minor,$version.Build)
        $current = Get-VcRuntimeVersion $arch
        Write-Host "VC++ $arch runtime: installed [$current], setup requires $target"
        if ($current -and $current -ge $target) { continue }
        $name = "VC_redist.$arch.exe"
        $files = @($package.payloads | Where-Object { $_.fileName -ieq $name })
        if ($files.Count -ne 1 -or $files[0].sha256 -notmatch '^[a-f0-9]{64}$') {
            throw "Missing or ambiguous SHA-256 for $name in Visual Studio catalog."
        }
        $url = if ($files[0].PSObject.Properties['url']) { [string]$files[0].url } else { '' }
        [pscustomobject]@{
            Arch=$arch; Target=$target; Name=$name; Url=$url; Hash=$files[0].sha256
            Relative="$id,version=$version,chip=$arch\$name"
        }
    }
}

function Get-SetupRuntimeFile($Package,[string] $Stage) {
    $file = Join-Path $Stage $Package.Name
    $cache = Join-Path $env:ProgramData 'Microsoft\VisualStudio\Packages'
    $layout = Join-Path $Stage 'layout'
    foreach ($dir in @($cache,$layout)) {
        $source = Join-Path $dir $Package.Relative
        if ([IO.File]::Exists($source)) {
            Write-Host "Reusing $source"
            [IO.File]::Copy($source,$file,$false)
            break
        }
    }
    if (-not [IO.File]::Exists($file)) {
        if ($Package.Url -notmatch ('^https://download\.visualstudio\.microsoft\.com/download/pr/[-a-z0-9/]+/' + [regex]::Escape($Package.Name) + '$')) {
            throw "No official download URL for $($Package.Name)."
        }
        Receive-DownloadFile -Uri $Package.Url -Path $file
    }
    if ((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ine $Package.Hash) { throw "Runtime SHA-256 mismatch: $file" }
    $signature = Get-AuthenticodeSignature -LiteralPath $file
    if ($signature.Status -ne 'Valid' -or $null -eq $signature.SignerCertificate -or
        $signature.SignerCertificate.Subject -notmatch '(^|,\s*)O=Microsoft Corporation(,|$)') { throw "Invalid Microsoft signature for $file." }
    return $file
}

function Install-SetupRuntime($Package,[string] $File) {
    $arch = $Package.Arch
    $current = Get-VcRuntimeVersion $arch
    if ($current -and $current -ge $Package.Target) { return }
    Write-Host "Installing Visual C++ $arch runtime $($Package.Target) directly."
    $process = Start-Process -FilePath $File -ArgumentList '/install /passive /norestart' -WorkingDirectory (Split-Path -Parent $File) -Wait -PassThru
    if ($process.ExitCode -in @(1641,3010)) { throw "Visual C++ $arch requires a restart. Restart Windows and rerun." }
    if ($process.ExitCode -notin @(0,1638)) { throw "Visual C++ $arch setup failed ($($process.ExitCode))." }
    $installed = Get-VcRuntimeVersion $arch
    if (-not $installed -or $installed -lt $Package.Target) { throw "Visual C++ $arch failed post-install verification." }
    Write-Host "Verified Visual C++ $arch runtime $installed."
}

function Get-SetupRuntimeArchitectures($Manifest,[string[]] $SetupArgs) {
    # Walk required edges only. An unqualified runtime targets the x64 host.
    $queue = [Collections.Generic.Queue[string]]::new()
    for ($i=0; $i -lt $SetupArgs.Count-1; $i++) {
        if ($SetupArgs[$i] -eq '--add') { $queue.Enqueue($SetupArgs[$i+1]) }
    }
    $seen = @{}
    $index = @{}
    $redist = 'Microsoft.VisualCpp.Redist.14.Latest'
    foreach ($pkg in $Manifest.packages) {
        $key = $pkg.id
        if ($key -eq $redist) { $key += '/' + $pkg.chip }
        if ($pkg.PSObject.Properties['dependencies']) { $index[$key] += @($pkg.dependencies) }
    }
    while ($queue.Count) {
        $id = $queue.Dequeue()
        if ($seen[$id]) { continue }
        $seen[$id] = $true
        foreach ($deps in $index[$id]) {
            if ($null -eq $deps) { continue }
            foreach ($entry in $deps.PSObject.Properties) {
                $rule = $entry.Value
                if ($null -ne $rule -and $rule.PSObject.Properties['type'] -and $rule.type -in @('Optional','Recommended')) { continue }
                $next = $entry.Name
                if ($next -eq $redist) {
                    $chip = if ($null -ne $rule -and $rule.PSObject.Properties['chip']) { $rule.chip } else { 'x64' }
                    $next += '/' + $chip
                }
                $queue.Enqueue($next)
            }
        }
    }
    foreach ($arch in 'x86','x64') { if ($seen["$redist/$arch"]) { $arch } }
}

function Initialize-VcRuntimes([string] $Bootstrapper,[string] $InstanceRoot,[string[]] $SetupArgs) {
    if ($NoInstall -or $NoVisualStudioChanges -or -not (Test-MissingX86PowerShell)) { return }
    Step 'Windows PowerShell x86 missing - checking Visual C++ runtimes before VS setup'
    $stage = New-StagingPath ([IO.Path]::GetTempPath()) '.kit-'
    New-Item -ItemType Directory -Path $stage -ErrorAction Stop | Out-Null
    try {
        if ($InstanceRoot) {
            $manifest = Get-VsCatalog $InstanceRoot
        } else {
            # Ask the already authenticated bootstrapper to resolve its own channel.
            # Layout mode downloads files only. Do not execute VCRedistInstall.ps1.
            $layout = Join-Path $stage 'layout'
            $argsText = '--layout "' + $layout + '" --add Microsoft.VisualStudio.Component.VC.Redist.14.Latest --lang en-US --passive --wait --norestart'
            $proc = Start-Process -FilePath $Bootstrapper -ArgumentList $argsText -WorkingDirectory $stage -PassThru -Wait
            if ($proc.ExitCode -ne 0) { throw "Visual Studio runtime layout failed ($($proc.ExitCode))." }
            $manifest = [IO.File]::ReadAllText((Join-Path $layout 'Catalog.json')) | ConvertFrom-Json
        }
        $required = @(Get-SetupRuntimeArchitectures $manifest $SetupArgs)
        if (-not $required.Count) { return }
        $plan = @(Get-SetupRuntimePlan $manifest $required)
        $files = @{}
        foreach ($item in $plan) { $files[$item.Arch] = Get-SetupRuntimeFile $item $stage }
        foreach ($item in $plan) { Install-SetupRuntime $item $files[$item.Arch] }
    } finally { Clear-BuildTemporaryPath $stage }
}

function Run-VsInstaller([string] $Exe, [string[]] $Arguments, [string] $InstanceRoot = '') {
    if ($NoInstall -or $NoVisualStudioChanges) { throw 'Visual Studio installation or modification is disabled.' }
    $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Visual Studio setup requires elevation. Rerun from an administrator console or install the listed components manually.' }
    Initialize-VcRuntimes $Exe $InstanceRoot $Arguments
    Write-Host "> $Exe $($Arguments -join ' ')" -ForegroundColor DarkGray
    $started = Get-Date
    $process = Start-Process -FilePath $Exe -ArgumentList $Arguments -WorkingDirectory ([IO.Path]::GetTempPath()) -Wait -PassThru
    if ($process.ExitCode -ne 0) { Write-VsInstallerDiagnostics $started }
    if ($process.ExitCode -in @(1641,3010)) { throw 'Visual Studio requires a restart. Restart Windows and rerun.' }
    if ($process.ExitCode -eq 8006) { throw 'Visual Studio Installer detected blocking processes (8006). Close related applications or restart Windows. No process was forcibly terminated.' }
    if ($process.ExitCode -eq 1603) { throw 'Visual Studio Installer failed (1603). Inspect the setup logs; no automatic retry or repair was attempted.' }
    if ($process.ExitCode -ne 0) { throw "Visual Studio Installer failed: $($process.ExitCode). Check setup logs in TEMP." }
    Write-Host 'Visual Studio setup returned exit code 0. Required components will now be verified.' -ForegroundColor Green
}
function Get-VsInstances([string[]] $Extra = @()) {
    if (-not (Test-Path -LiteralPath $script:VsWhere -PathType Leaf)) { return }
    $previous = [Console]::OutputEncoding
    try {
        [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
        $json = Capture $script:VsWhere (@('-products','*','-format','json','-utf8') + $Extra)
        foreach ($instance in @($json | ConvertFrom-Json)) { if ($null -ne $instance) { $instance } }
    } finally { [Console]::OutputEncoding = $previous }
}
function Get-VisualStudioRoots([switch] $IncludePrerelease, [switch] $IncludeIncomplete, [string[]] $Requires = @()) {
    $argsList = @('-version',"[$($script:VsMinimum).0,)")
    if ($IncludePrerelease) { $argsList += '-prerelease' }
    if ($IncludeIncomplete) { $argsList += '-all' }
    if ($Requires.Count) { $argsList += @('-requires') + $Requires }
    foreach ($instance in @(Get-VsInstances $argsList)) {
        $path = [string](Get-Property $instance 'installationPath')
        if ($path -and (Test-Path -LiteralPath $path -PathType Container)) { Get-FullPath $path }
    }
}
function Get-ToolsetInventory([string] $Root) {
    $toolsetRoot = Join-Path $Root 'VC\Tools\MSVC'
    $toolsets = @()
    if (Test-Path -LiteralPath $toolsetRoot -PathType Container) { $toolsets = @(Get-ChildItem -LiteralPath $toolsetRoot -Directory | Where-Object { $_.Name -match '^\d+(\.\d+)+$' }) }
    if ($toolsets.Count -eq 0) { return [pscustomobject]@{ Root=$Root; Toolset=''; Version=[version]'0.0'; Missing=@($script:VcId); Score=1 } }
    foreach ($toolset in $toolsets) {
        $missing = @()
        foreach ($relative in @('include\vcruntime.h','include\vector','bin\Hostx64\x64\cl.exe','bin\Hostx64\x64\link.exe','lib\x64\msvcrtd.lib','lib\x64\oldnames.lib','lib\x64\libcmt.lib','lib\x64\libcmtd.lib','lib\x64\msvcprt.lib','lib\x64\libcpmt.lib')) {
            if (-not (Test-Path -LiteralPath (Join-Path $toolset.FullName $relative) -PathType Leaf)) { $missing = @($script:VcId); break }
        }
        [pscustomobject]@{ Root=$Root; Toolset=$toolset.FullName; Version=[version]$toolset.Name; Missing=$missing; Score=$missing.Count }
    }
}
function Get-BestToolset([string[]] $Roots) {
    @(foreach ($root in $Roots) { Get-ToolsetInventory $root }) | Sort-Object -Property @{Expression={$_.Score};Descending=$false},@{Expression={$_.Version};Descending=$true},Root | Select-Object -First 1
}
function Get-CompleteSdk {
    $root = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10'
    $registry = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows Kits\Installed Roots' -Name KitsRoot10 -ErrorAction SilentlyContinue
    if ($null -ne $registry -and $registry.PSObject.Properties['KitsRoot10'] -and $registry.KitsRoot10) { $root = $registry.KitsRoot10 }
    $libRoot = Join-Path $root 'Lib'
    if (-not (Test-Path -LiteralPath $libRoot -PathType Container)) { return }
    $versions = @(Get-ChildItem -LiteralPath $libRoot -Directory | Where-Object { $_.Name -match '^\d+(\.\d+)+$' } | Sort-Object -Property @{Expression={[version]$_.Name};Descending=$true})
    foreach ($version in $versions) {
        $complete = $true
        foreach ($relative in @('um\x64\kernel32.lib','um\x64\user32.lib','ucrt\x64\ucrt.lib','ucrt\x64\ucrtd.lib')) { if (-not (Test-Path -LiteralPath (Join-Path $version.FullName $relative) -PathType Leaf)) { $complete = $false } }
        foreach ($relative in @('um\Windows.h','ucrt\stdio.h','shared\sdkddkver.h')) { if (-not (Test-Path -LiteralPath (Join-Path $root "Include\$($version.Name)\$relative") -PathType Leaf)) { $complete = $false } }
        foreach ($relative in @('rc.exe','mt.exe')) { if (-not (Test-Path -LiteralPath (Join-Path $root "bin\$($version.Name)\x64\$relative") -PathType Leaf)) { $complete = $false } }
        if ($complete) { return [pscustomobject]@{ Root=$root; Version=$version.Name } }
    }
}
function Get-VsCatalog([string] $Root) {
    $matching = @(Get-VsInstances @('-all','-prerelease') | Where-Object { (Get-FullPath $_.installationPath) -eq (Get-FullPath $Root) })
    if ($matching.Count -ne 1 -or $matching[0].instanceId -notmatch '^[A-Za-z0-9_-]+$') { throw "Cannot locate selected Visual Studio catalog: $Root" }
    $catalog = Join-Path $env:ProgramData "Microsoft\VisualStudio\Packages\_Instances\$($matching[0].instanceId)\catalog.json"
    if (-not (Test-Path -LiteralPath $catalog -PathType Leaf)) { throw "Visual Studio catalog not found: $catalog. Use Visual Studio Installer manually." }
    return (Get-Content -LiteralPath $catalog -Raw | ConvertFrom-Json)
}
function Resolve-SdkComponent([string] $Root) {
    $manifest = Get-VsCatalog $Root
    $choices = @(foreach ($package in $manifest.packages) {
        if ($package.id -match '^Microsoft\.VisualStudio\.Component\.Windows(?:10|11)SDK\.(?<build>\d+)$') { [pscustomobject]@{ Id=[string]$package.id; Build=[int]$Matches['build'] } }
    })
    if ($choices.Count -eq 0) { throw 'No versioned SDK component found in selected VS catalog. Install a complete SDK manually.' }
    $selected = $choices | Sort-Object -Property @{Expression={$_.Build};Descending=$true},Id | Select-Object -First 1
    Write-Host "SDK component resolved from selected catalog: $($selected.Id)"
    return $selected.Id
}
function Get-VcRuntime([string] $Root) {
    $redist = Join-Path $Root 'VC\Redist\MSVC'
    if (-not (Test-Path -LiteralPath $redist -PathType Container)) { return }
    foreach ($version in @(Get-ChildItem -LiteralPath $redist -Directory | Where-Object { $_.Name -match '^\d+(\.\d+)+$' } | Sort-Object -Property @{Expression={[version]$_.Name};Descending=$true})) {
        $arch = Join-Path $version.FullName 'x64'
        if (-not (Test-Path -LiteralPath $arch -PathType Container)) { continue }
        foreach ($crt in @(Get-ChildItem -LiteralPath $arch -Directory -Filter 'Microsoft.VC*.CRT' | Sort-Object Name)) {
            $complete = $true
            foreach ($file in $script:RuntimeFiles) { if (-not (Test-PeX64 (Join-Path $crt.FullName $file))) { $complete = $false } }
            if ($complete) { return [pscustomobject]@{ Path=$crt.FullName; Version=[version]$version.Name } }
        }
    }
}
function Find-VcRuntime([string] $PreferredRoot) {
    # Redist is reusable across VS instances if its major/minor is not older than the selected toolset.
    $best = Get-BestToolset @($PreferredRoot)
    $roots = @($PreferredRoot) + @(Get-VisualStudioRoots -IncludePrerelease -IncludeIncomplete)
    $runtimes = @(foreach ($root in ($roots | Select-Object -Unique)) { Get-VcRuntime $root })
    $minimum = [version]::new($best.Version.Major,$best.Version.Minor)
    return ($runtimes | Where-Object { $_.Version -ge $minimum } | Sort-Object -Property @{Expression={$_.Version};Descending=$true},Path | Select-Object -First 1)
}
function Read-FlutterVisualStudioRequirements([string] $FlutterRoot) {
    $file = Join-Path $FlutterRoot 'packages\flutter_tools\lib\src\windows\visual_studio.dart'
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { throw 'Flutter VS discovery source is unavailable.' }
    $text = Get-Content -LiteralPath $file -Raw
    $minimum = Get-UniqueValue $text '(?m)static const _minimumSupportedVersion\s*=\s*(?<value>\d+)\s*;' 'Flutter minimum VS version'
    # Preserve the reviewed 2022+ baseline from OpenHashTab; also honor newer Flutter minimums.
    $script:FlutterVsMinimum = [int]$minimum
    $script:VsMinimum = [Math]::Max(17,$script:FlutterVsMinimum)
    $script:Workloads = @('Microsoft.VisualStudio.Workload.NativeDesktop','Microsoft.VisualStudio.Workload.VCTools')
    $script:VcId = 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64'
    $script:CMakeId = 'Microsoft.VisualStudio.Component.VC.CMake.Project'
    $script:RuntimeFiles = @('msvcp140.dll','vcruntime140.dll','vcruntime140_1.dll')
    $workloads = Get-UniqueValue $text '(?s)_requiredWorkloads\s*=\s*<String>\[(?<value>.*?)\];' 'Flutter VS workloads'
    $actual = @([regex]::Matches($workloads,"'(?<id>Microsoft\.VisualStudio\.Workload\.[^']+)'") | ForEach-Object { $_.Groups['id'].Value })
    if ($actual.Count -ne 2 -or $actual[0] -ne $script:Workloads[0] -or $actual[1] -ne $script:Workloads[1]) { throw 'Flutter VS workload discovery changed; review the SDK before installing components.' }
    # Inspect the actual return map, not comments; reject added component requirements.
    $map = Get-UniqueValue $text '(?s)return\s*<String,\s*String>\{(?<value>[^}]*Microsoft\.VisualStudio\.Component\.VC\.CMake\.Project[^}]*?)\};' 'Flutter VS required component map'
    $ids = @([regex]::Matches($map,"'(?<id>Microsoft\.VisualStudio\.Component\.[^']+)'\s*:") | ForEach-Object { $_.Groups['id'].Value } | Select-Object -Unique)
    if ($ids.Count -ne 2 -or $ids -notcontains $script:VcId -or $ids -notcontains $script:CMakeId) { throw 'Flutter VS component discovery changed; review before provisioning.' }
    $script:VsGenerators = @{}
    foreach ($match in [regex]::Matches($text,"(?m)^\s*(?<major>\d+)\s*=>\s*'(?<generator>Visual Studio \d+ \d+)'")) {
        $major = [int]$match.Groups['major'].Value
        if ($script:VsGenerators.ContainsKey($major)) { throw 'Ambiguous Flutter CMake generator mapping.' }
        $script:VsGenerators[$major] = $match.Groups['generator'].Value
    }
    $script:SupportedVsMajors = @($script:VsGenerators.Keys)
    if ($script:SupportedVsMajors.Count -eq 0) { throw 'Unsupported Flutter CMake generator mapping.' }
}
function Get-VsCandidate([string] $Root, $Requirements, [string[]] $Stable, [string[]] $Normal) {
    $best = Get-BestToolset @($Root)
    $missing = @($best.Missing)
    $cmake = Join-Path $Root 'Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe'
    $cmakeOK = $false
    if (Test-Path -LiteralPath $cmake -PathType Leaf) {
        $version = Probe-Version $cmake
        if ($version -match '(?m)^cmake version (\d+\.\d+\.\d+)' -and [version]$Matches[1] -ge $Requirements.CMake) { $cmakeOK = $true }
    }
    if (-not $cmakeOK) { $missing += $script:CMakeId }
    $allRegistered = @(Get-VsInstances @('-all','-prerelease') | Where-Object { (Get-FullPath $_.installationPath) -eq $Root })
    if ($allRegistered.Count -ne 1) { throw "Ambiguous VS instance: $Root" }
    $instance = $allRegistered[0]
    $major = ([version]$instance.installationVersion).Major
    $workload = if ((Get-Property $instance 'productId') -eq 'Microsoft.VisualStudio.Product.BuildTools') { $script:Workloads[1] } else { $script:Workloads[0] }
    $workloadPresent = $false
    foreach ($id in $script:Workloads) { if (@(Get-VisualStudioRoots -IncludePrerelease -IncludeIncomplete -Requires @($id)) -contains $Root) { $workloadPresent = $true; break } }
    if (-not $workloadPresent) { $missing += $workload }
    foreach ($id in @($script:VcId,$script:CMakeId)) {
        if (@(Get-VisualStudioRoots -IncludePrerelease -IncludeIncomplete -Requires @($id)) -notcontains $Root) { $missing += $id }
    }
    if ($null -eq (Find-VcRuntime $Root)) { $missing += 'Microsoft.VisualStudio.Component.VC.Redist.14.Latest' }
    $missing = @($missing | Select-Object -Unique)
    return [pscustomobject]@{ Root=$Root; Stable=($Stable -contains $Root); Normal=($Normal -contains $Root); Supported=($script:SupportedVsMajors -contains $major); Major=$major; Version=[version]$instance.installationVersion; Toolset=$best.Toolset; Missing=$missing; Score=$missing.Count; CMake=$cmake }
}
function Get-FlutterSelectedVisualStudio {
    # Mirror the reviewed Flutter order: stable IDE, stable Build Tools, then prerelease.
    # Flutter's own minimum is read separately from our supported host baseline.
    foreach ($preview in @($false,$true)) {
        foreach ($workload in $script:Workloads) {
            $arguments = @('-latest','-version',"$script:FlutterVsMinimum",'-requires',$workload,$script:VcId,$script:CMakeId)
            if ($preview) { $arguments += '-prerelease' }
            $result = @(Get-VsInstances $arguments)
            if ($result.Count -gt 0) { return (Get-FullPath $result[0].installationPath) }
        }
    }
}
function Get-ExistingVisualStudio($Requirements) {
    $stable = @(Get-VisualStudioRoots -IncludeIncomplete)
    $all = @(Get-VisualStudioRoots -IncludePrerelease -IncludeIncomplete)
    $normal = @(Get-VisualStudioRoots -IncludePrerelease)
    if ($all.Count -eq 0) { if ($VisualStudioPath) { throw "Requested Visual Studio instance not found: $VisualStudioPath" }; return }
    $candidates = @(foreach ($root in $all) {
        $candidate = Get-VsCandidate $root $Requirements $stable $normal
        Write-Host "Instance: $root (stable=$($candidate.Stable); normal=$($candidate.Normal); supported=$($candidate.Supported))"
        Write-Host "  MSVC: $($candidate.Toolset)"
        if ($candidate.Score) { Write-Host "  Missing: $($candidate.Missing -join ', ')" -ForegroundColor Yellow } else { Write-Host '  Required tools and registration found.' -ForegroundColor Green }
        $candidate
    })
    if ($VisualStudioPath) {
        $match = @($candidates | Where-Object { $_.Root -eq (Get-FullPath $VisualStudioPath) })
        if ($match.Count -ne 1 -or -not $match[0].Supported) { throw "Requested VS instance is unregistered or unsupported by selected Flutter: $VisualStudioPath" }
        return $match[0]
    }
    $complete = @($candidates | Where-Object { $_.Supported -and $_.Normal -and $_.Score -eq 0 })
    if ($complete.Count -gt 0) {
        $flutterSelected = Get-FlutterSelectedVisualStudio
        $matching = @($complete | Where-Object Root -eq $flutterSelected)
        if ($matching.Count -eq 1) { return $matching[0] }
        # Do not modify a different instance merely to satisfy Flutter's preference.
        return ($complete | Sort-Object -Property @{Expression={$_.Stable};Descending=$true},@{Expression={$_.Version};Descending=$true},Root | Select-Object -First 1)
    }
    $eligible = @($candidates | Where-Object { $_.Supported -and ($_.Stable -or $AllowPrerelease) })
    if ($eligible.Count -eq 0) { throw 'No complete supported Visual Studio instance. Select a supported instance explicitly or authorize prerelease changes.' }
    return ($eligible | Sort-Object -Property @{Expression={$_.Stable};Descending=$true},@{Expression={$_.Score};Descending=$false},@{Expression={$_.Normal};Descending=$true},@{Expression={$_.Version};Descending=$true},Root | Select-Object -First 1)
}
function Ensure-ArchitectureDependencies([string] $Root, $Requirements) {
    Step 'Checking physical MSVC, CMake, redistributables and Windows SDK files'
    $requested = @()
    while ($true) {
        $candidate = Get-VsCandidate $Root $Requirements @(Get-VisualStudioRoots -IncludeIncomplete) @(Get-VisualStudioRoots -IncludePrerelease)
        $sdk = Get-CompleteSdk
        $missing = @($candidate.Missing)
        if ($null -eq $sdk) {
            if ($NoInstall -or $NoVisualStudioChanges) { throw 'No complete Windows SDK found; Visual Studio changes are disabled.' }
            $missing += (Resolve-SdkComponent $Root)
        }
        if ($missing.Count -eq 0) { break }
        $newMissing = @($missing | Where-Object { $requested -notcontains $_ })
        if ($newMissing.Count -eq 0) { throw "Required files/components still missing after installation: $($missing -join ', '). Check Visual Studio Installer." }
        if ($NoInstall -or $NoVisualStudioChanges) { throw "Visual Studio changes disabled; missing components in ${Root}: $($missing -join ', ')" }
        if (-not $candidate.Stable -and -not $VisualStudioPath -and -not $AllowPrerelease) { throw 'Prerelease modification is not authorized.' }
        if (-not $candidate.Normal) { Write-Warning 'Instance is reported only by vswhere -all. Setup will determine whether modification is possible.' }
        $setup = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\setup.exe'
        if (-not (Test-Path -LiteralPath $setup -PathType Leaf)) { throw "Visual Studio Installer not found: $setup" }
        Write-Host 'Missing components (only these will be requested):' -ForegroundColor Yellow
        foreach ($id in $newMissing) { Write-Host "  $id" }
        $arguments = @('modify','--installPath',('"' + $Root + '"'),'--passive','--norestart')
        foreach ($id in $newMissing) { $arguments += @('--add',$id) }
        Run-VsInstaller $setup $arguments -InstanceRoot $Root
        $requested += $newMissing
    }
    if (-not $candidate.Normal) { throw "Visual Studio instance still has incomplete registration: $Root. Check Visual Studio Installer; no forced repair was attempted." }
    $runtime = Find-VcRuntime $Root
    if ($null -eq $runtime) { throw 'Compatible x64 Visual C++ redistributable files were not found.' }
    $toolset = Get-BestToolset @($Root)
    Write-Host "MSVC toolset: $($toolset.Toolset)" -ForegroundColor Green
    Write-Host "Windows SDK: $($sdk.Root) ($($sdk.Version))" -ForegroundColor Green
    return [pscustomobject]@{ Root=$Root; Major=$candidate.Major; Toolset=$toolset.Toolset; Sdk=$sdk; Runtime=$runtime.Path }
}
function Ensure-VisualStudio($Requirements) {
    Step 'Checking existing Visual Studio installations'
    $script:VsWhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    $existing = Get-ExistingVisualStudio $Requirements
    if ($null -eq $existing) {
        if (-not (Test-Path -LiteralPath $script:VsWhere -PathType Leaf)) {
            $installerRoot = Split-Path -Parent $script:VsWhere
            $instancesRoot = Join-Path $env:ProgramData 'Microsoft\VisualStudio\Packages\_Instances'
            if ((Test-Path -LiteralPath (Join-Path $installerRoot 'setup.exe')) -or ((Test-Path -LiteralPath $instancesRoot -PathType Container) -and @(Get-ChildItem -LiteralPath $instancesRoot -Directory).Count -gt 0)) { throw 'Existing Visual Studio setup was found but vswhere.exe is missing. Restore the installer registration manually; no new instance will be installed.' }
        }
        if (@(Get-VsInstances @('-all','-prerelease')).Count -gt 0) { throw 'Visual Studio is registered but no supported instance was found. No additional instance will be installed.' }
        if ($NoInstall -or $NoVisualStudioChanges) { throw 'Visual Studio is missing; installation is disabled.' }
        $bootstrapper = Join-Path ([IO.Path]::GetTempPath()) ('vs_buildtools_' + [guid]::NewGuid().ToString('N') + '.exe')
        if (Test-Path -LiteralPath $bootstrapper) { throw 'Unexpected installer staging collision.' }
        try {
            Write-Host 'No registered compatible Visual Studio installation found. Installing required Build Tools.'
            Write-Host 'Downloading the official Microsoft Build Tools bootstrapper...'
            Receive-DownloadFile -Uri 'https://aka.ms/vs/stable/vs_buildtools.exe' -Path $bootstrapper
            Write-Host 'Verifying Microsoft Authenticode signature...'
            $signature = Get-AuthenticodeSignature -LiteralPath $bootstrapper
            $signer = if ($null -ne $signature.SignerCertificate) { $signature.SignerCertificate.Subject } else { '<none>' }
            if ($signature.Status -ne 'Valid' -or $signer -notmatch '(^|,\s*)O=Microsoft Corporation(,|$)') { throw "Visual Studio bootstrapper signature verification failed: $($signature.Status); signer: $signer" }
            $arguments = @('--passive','--wait','--norestart','--add',$script:Workloads[1],'--add',$script:VcId,'--add',$script:CMakeId)
            if ($null -eq (Get-CompleteSdk)) {
                Write-Host 'No complete Windows SDK is installed. This is expected on a clean system.'
                Write-Host 'After Build Tools setup, a compatible SDK will be selected from its component catalog and installed if still missing.'
            }
            Run-VsInstaller $bootstrapper $arguments
        } finally { if (Test-Path -LiteralPath $bootstrapper) { Remove-Item -LiteralPath $bootstrapper -Force } }
        $existing = Get-ExistingVisualStudio $Requirements
        if ($null -eq $existing) { throw 'Visual Studio Build Tools were not detected after installation.' }
    }
    Write-Host "Selected instance: $($existing.Root)"
    $vs = Ensure-ArchitectureDependencies $existing.Root $Requirements
    $flutterSelection = Get-FlutterSelectedVisualStudio
    if (-not $flutterSelection) { throw 'Flutter cannot locate a registered Visual Studio instance with the required workload and components.' }
    if ($flutterSelection -ne $vs.Root) {
        $instance = @(Get-VsInstances @('-all','-prerelease') | Where-Object { (Get-FullPath $_.installationPath) -eq $flutterSelection })
        if ($instance.Count -ne 1 -or ([version]$instance[0].installationVersion).Major -ne $vs.Major) { throw "Flutter selects $flutterSelection, which is not the selected VS generator family ($($vs.Root)). No other instance will be modified automatically. Select Flutter's compatible instance or adjust installed VS components manually." }
        Write-Host "Flutter discovers $flutterSelection; pinning the selected same-major instance in CMake: $($vs.Root)" -ForegroundColor Yellow
    }
    # CMake accepts this process variable on a fresh build tree. Verify the resulting
    # cache instead of assuming Flutter honored the choice. Avoid patching Flutter.
    $actualCmake = Join-Path $flutterSelection 'Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe'
    if (-not (Test-Path -LiteralPath $actualCmake -PathType Leaf)) { throw "Flutter's selected instance has no usable CMake: $flutterSelection" }
    $cmakeVersionText = Probe-Version $actualCmake
    if ($cmakeVersionText -notmatch '(?m)^cmake version (\d+\.\d+\.\d+)') { throw "Cannot verify Flutter's selected CMake: $actualCmake" }
    $cmakeVersion = [version]$Matches[1]
    if ($cmakeVersion -lt $Requirements.CMake) { throw "Flutter's selected CMake $cmakeVersion does not satisfy $($Requirements.CMake)." }
    $env:CMAKE_GENERATOR = $script:VsGenerators[$vs.Major]
    $env:CMAKE_GENERATOR_INSTANCE = $vs.Root
    $env:CMAKE_GENERATOR_TOOLSET = 'version=' + (Split-Path -Leaf $vs.Toolset)
    $env:WindowsSdkDir = $vs.Sdk.Root.TrimEnd('\') + '\'
    $env:WindowsSDKVersion = $vs.Sdk.Version + '\'
    $env:CMAKE_WINDOWS_KITS_10_DIR = $vs.Sdk.Root
    # Flutter supplies -G/-A itself. A toolchain file is read during project()
    # and makes the selected instance, SDK and toolset explicit in the private tree.
    # The generator and compiler are checked again after the build.
    if ($cmakeVersion -lt [version]'3.21') { throw 'This bootstrapper requires CMake 3.21 or newer for isolated toolchain-file selection.' }
    $toolchainFile = Join-Path $workDir ('.tc-' + [guid]::NewGuid().ToString('N').Substring(0,12) + '.cmake')
    $vsCmake = $vs.Root.Replace('\','/')
    $sdkCmake = $vs.Sdk.Root.Replace('\','/')
    if ($vsCmake -match '[;"$]' -or $sdkCmake -match '[;"$]') { throw 'Unsupported character in Visual Studio or SDK path.' }
    $lines = @(
        ('set(CMAKE_GENERATOR_INSTANCE "' + $vsCmake + '" CACHE STRING "Selected Visual Studio instance")')
        ('set(CMAKE_GENERATOR_TOOLSET "version=' + (Split-Path -Leaf $vs.Toolset) + '" CACHE STRING "Selected MSVC toolset")')
        ('set(CMAKE_SYSTEM_VERSION "' + $vs.Sdk.Version + '")')
    )
    [IO.File]::WriteAllLines($toolchainFile,[string[]]$lines,[Text.UTF8Encoding]::new($false))
    $env:CMAKE_TOOLCHAIN_FILE = $toolchainFile
    # CMAKE_SYSTEM_VERSION handles the older SDK policy; WindowsSDKVersion
    # also covers SDK selection when the newer policy is in effect.
    $vs | Add-Member -NotePropertyName DiscoveredRoot -NotePropertyValue $flutterSelection
    return $vs
}

# Keep the already validated Inno Setup 6 compiler family, but resolve the release dynamically.
function Get-InnoEngineVersion([string] $Output) {
    # The engine identifies itself during a real compile, independently of PE string resources.
    $versions = @([regex]::Matches($Output,'(?m)^Compiler engine version: Inno Setup (?<version>6\.\d+\.\d+)[ \t]*\r?$'))
    if ($versions.Count -ne 1) { throw 'Expected exactly one stable Inno Setup 6 compiler engine version in ISCC output.' }
    return [version]$versions[0].Groups['version'].Value
}
function Assert-InnoCompilerFiles([string] $Path) {
    $folder = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Inno Setup compiler executable not found: $Path" }
    if ((Get-Item -LiteralPath $Path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Unsafe Inno Setup executable: $Path" }
    if (-not (Test-PeX64 $Path -AllowX86)) { throw "Inno Setup compiler is not an x86 or x64 PE executable: $Path" }
    foreach ($name in @('ISCmplr.dll','ISPP.dll','ISPPBuiltins.iss','Default.isl','Setup.e32','SetupLdr.e32')) {
        $file = Join-Path $folder $name
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { throw "Missing Inno Setup compiler support file: $file" }
        $support = Get-Item -LiteralPath $file -Force
        if ($support.Length -le 0 -or ($support.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Empty or unsafe Inno Setup compiler support file: $file" }
    }
}
function Assert-InnoEngineVersion([version] $Actual, [version] $Expected) {
    if ($null -ne $Expected -and $Actual -ne $Expected) { throw "Inno Setup engine version mismatch: expected $Expected; reported $Actual." }
}
function Get-InnoCompilerInfo([string] $Path, [string] $ProbeRoot, [version] $ExpectedVersion = $null) {
    Assert-InnoCompilerFiles $Path
    $probeDir = New-StagingPath $ProbeRoot '.probe-'
    if (Test-Path -LiteralPath $probeDir) { throw "Unexpected Inno Setup probe directory collision: $probeDir" }
    Ensure-Directory $probeDir
    try {
        $probe = Join-Path $probeDir 'probe.iss'
        [IO.File]::WriteAllText((Join-Path $probeDir 'payload.txt'),'Inno Setup compiler probe',[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllLines($probe,[string[]]@('#define ProbeVersion "1.0"','[Setup]','AppName=Compiler probe','AppVersion={#ProbeVersion}','DefaultDirName={localappdata}\NyrnaCompilerProbe','PrivilegesRequired=lowest','Uninstallable=no','OutputBaseFilename=probe','DisableWelcomePage=yes','[Files]','Source: "payload.txt"; DestDir: "{app}"'),[Text.UTF8Encoding]::new($false))
        $arguments = @(('/O' + $probeDir),$probe)
        $output = [Collections.Generic.List[string]]::new()
        Write-Host "Validating Inno Setup compiler with a disposable test build: $Path"
        Write-Host "> $Path $($arguments -join ' ')" -ForegroundColor DarkGray
        $previous = $ErrorActionPreference
        try {
            $ErrorActionPreference = 'Continue'
            & $Path @arguments 2>&1 | ForEach-Object {
                $line = [string]$_
                $output.Add($line)
                Write-Host $line
            }
            $code = $LASTEXITCODE
        } finally { $ErrorActionPreference = $previous }
        if ($code -ne 0) { throw "Inno Setup compiler probe failed (exit code $code): $Path. Review the compiler diagnostics above." }
        $version = Get-InnoEngineVersion ($output -join "`n")
        Assert-InnoEngineVersion $version $ExpectedVersion
        if (-not (Test-PeX64 (Join-Path $probeDir 'probe.exe') -AllowX86)) { throw "Inno Setup compiler probe did not produce a valid executable: $Path" }
        Write-Host "Verified Inno Setup compiler engine $version." -ForegroundColor Green
        return [pscustomobject]@{ Path=$Path; Version=$version }
    } finally { Remove-OwnedTree $probeDir }
}
function Select-InnoRelease($Releases) {
    $candidates = @(foreach ($release in @($Releases)) {
        if ((Get-Property $release 'draft') -ne $false -or (Get-Property $release 'prerelease') -ne $false) { continue }
        foreach ($asset in @(Get-Property $release 'assets')) {
            $name = [string](Get-Property $asset 'name')
            $nameMatch = [regex]::Match($name,'^innosetup-(6\.\d+\.\d+)\.exe$')
            if (-not $nameMatch.Success) { continue }
            $version = [version]$nameMatch.Groups[1].Value
            $url = [string](Get-Property $asset 'browser_download_url')
            $digest = [string](Get-Property $asset 'digest')
            $digestMatch = [regex]::Match($digest,'^sha256:([a-fA-F0-9]{64})$')
            if ($url -cnotmatch '^https://github\.com/jrsoftware/issrc/releases/download/[^/]+/innosetup-6\.\d+\.\d+\.exe$' -or -not $url.EndsWith('/' + $name,[StringComparison]::Ordinal) -or -not $digestMatch.Success) { continue }
            [pscustomobject]@{ Name=$name; Version=$version; URL=$url; SHA256=$digestMatch.Groups[1].Value.ToLowerInvariant() }
        }
    })
    if ($candidates.Count -eq 0) { throw 'No stable Inno Setup 6 compiler installer with an official SHA-256 digest was found.' }
    return ($candidates | Sort-Object -Property Version -Descending | Select-Object -First 1)
}
function Save-InnoDownload([string] $URL, [string] $Destination, [string] $Expected, [string] $Git = '') {
    # Only the two official source repositories are accepted. Git blob IDs and release SHA-256 values are resolved at runtime.
    if ($Git) {
        if ($URL -cne 'https://raw.githubusercontent.com/jrathlev/InnoUnpacker-Windows-GUI/master/innounp-2/bin/innounp-2.zip' -or $Expected -notmatch '^[a-f0-9]{40}$') { throw 'Invalid official innounp ZIP metadata.' }
    } elseif ($URL -cnotmatch '^https://github\.com/jrsoftware/issrc/releases/download/[^/]+/innosetup-6\.\d+\.\d+\.exe$' -or $Expected -notmatch '^[a-f0-9]{64}$') { throw 'Invalid official Inno Setup release metadata.' }
    $partial = ''; $partialOwned = $false
    try {
        $file = $Destination
        if (-not (Test-Path -LiteralPath $Destination)) {
            $partial = New-DownloadStagingPath $Destination
            $partialOwned = $true
            Write-Host "Downloading: $URL"
            Write-Host "Destination: $Destination"
            Receive-DownloadFile -Uri $URL -Path $partial -TimeoutSec 120
            $file = $partial
        } else { Write-Host "Verifying cached download: $Destination" }
        $item = Get-Item -LiteralPath $file -Force
        if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Unsafe download: $file" }
        $actual = if ($Git) { Capture $Git @('hash-object','--no-filters','--',$file) } else { (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash }
        if ($actual -ne $Expected) { throw "Download integrity check failed: $URL. Preserve any existing cached file for inspection." }
        if ($partial) { [IO.File]::Move($partial,$Destination); $partial = '' }
        Write-Host 'Download integrity verified.' -ForegroundColor Green
    } finally { if ($partialOwned -and $partial -and (Test-Path -LiteralPath $partial)) { Remove-Item -LiteralPath $partial -Force } }
}
function Find-CachedInnoCompiler([string] $CacheRoot) {
    $found = @(foreach ($dir in @(Get-ChildItem -LiteralPath $CacheRoot -Directory -Filter 'inno-setup-*')) {
        $nameMatch = [regex]::Match($dir.Name,'^inno-setup-(6\.\d+\.\d+)-(?:[a-f0-9]{16}|[a-f0-9]{64})$')
        if (-not $nameMatch.Success -or ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint)) { continue }
        Assert-SafeDirectory $dir.FullName
        try { Get-InnoCompilerInfo (Join-Path $dir.FullName 'ISCC.exe') $CacheRoot ([version]$nameMatch.Groups[1].Value) }
        catch { Write-Warning "Skipping incompatible cached Inno Setup compiler at $($dir.FullName): $($_.Exception.Message)" }
    })
    return ($found | Sort-Object -Property Version -Descending | Select-Object -First 1)
}
function Find-InnoSetup([string] $CacheRoot) {
    $candidates = @(Get-Command ISCC.exe -CommandType Application -All -ErrorAction SilentlyContinue | ForEach-Object { $_.Source })
    foreach ($root in @(${env:ProgramFiles(x86)},$env:ProgramFiles,(Join-Path $env:LOCALAPPDATA 'Programs'))) {
        if (-not $root -or -not (Test-Path -LiteralPath $root -PathType Container)) { continue }
        foreach ($dir in @(Get-ChildItem -LiteralPath $root -Directory -Filter 'Inno Setup*')) { $candidates += (Join-Path $dir.FullName 'ISCC.exe') }
    }
    foreach ($key in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall','HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall','HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall')) {
        if (-not (Test-Path -LiteralPath $key)) { continue }
        foreach ($entry in @(Get-ChildItem -LiteralPath $key -ErrorAction SilentlyContinue)) {
            $value = Get-ItemProperty -LiteralPath $entry.PSPath -ErrorAction SilentlyContinue
            $location = Get-Property $value 'InstallLocation'
            if ((Get-Property $value 'DisplayName') -match '^Inno Setup(?:\s|$)' -and $location) { $candidates += (Join-Path $location 'ISCC.exe') }
        }
    }
    $found = @(foreach ($candidate in ($candidates | Select-Object -Unique)) {
        if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) { continue }
        try { Get-InnoCompilerInfo $candidate $CacheRoot }
        catch { Write-Warning "Skipping incompatible existing Inno Setup compiler at ${candidate}: $($_.Exception.Message)" }
    })
    return ($found | Sort-Object -Property @{Expression={$_.Version};Descending=$true},Path | Select-Object -First 1)
}
function Ensure-InnoSetup([string] $CacheRoot, [string] $Git) {
    try { return Get-PortableInnoSetup $CacheRoot $Git }
    catch {
        if ($NoInstall -or -not (Test-ToolUnavailable $_.Exception)) { throw }
        Write-Warning $_.Exception.Message
        $winget = Ensure-WinGet
        $listing = Capture $winget @('show','--id','JRSoftware.InnoSetup','--exact','--source','winget','--versions','--accept-source-agreements','--disable-interactivity')
        $versions = @([regex]::Matches(($listing -join "`n"),'(?m)^\s*(6\.\d+(?:\.\d+){1,2})\s*$') | ForEach-Object { [version]$_.Groups[1].Value } | Sort-Object -Descending)
        if (-not $versions.Count) { throw 'WinGet has no compatible Inno Setup 6 release.' }
        Install-FallbackPackage 'JRSoftware.InnoSetup' ($versions[0].ToString()) -AutoArchitecture
        $compiler = Find-InnoSetup $CacheRoot
        if (-not $compiler) { throw 'Inno Setup unavailable after WinGet installation.' }
        return $compiler
    }
}

function Get-PortableInnoSetup([string] $CacheRoot, [string] $Git) {
    $ProgressPreference = 'SilentlyContinue'
    Step 'Checking Inno Setup compiler'
    $inno = Find-CachedInnoCompiler $CacheRoot
    if ($null -eq $inno) { $inno = Find-InnoSetup $CacheRoot }
    if ($null -ne $inno) { Write-Host "Reusing Inno Setup $($inno.Version): $($inno.Path)"; return $inno }
    if ($NoInstall) { throw 'No compatible Inno Setup compiler found. Portable tool acquisition is disabled by -NoInstall.' }
    Step 'Acquiring portable Inno Setup compiler (no installation)'
    $headers = @{ 'User-Agent'='Nyrna-Build-Bootstrapper'; 'Accept'='application/vnd.github+json' }
    $releases = Invoke-RestMethod -Uri 'https://api.github.com/repos/jrsoftware/issrc/releases?per_page=100' -Headers $headers -UseBasicParsing -TimeoutSec 60
    $release = Select-InnoRelease $releases
    Write-Host "Selected stable Inno Setup $($release.Version)."
    $downloads = Join-Path $CacheRoot 'downloads'; Ensure-Directory $downloads
    $installer = Get-CompactCacheFile $downloads $release.SHA256 ("-" + $release.Name)
    Save-InnoDownload $release.URL $installer $release.SHA256
    # The author publishes this console ZIP in the repository, not a release asset.
    # Verify the exact Git blob advertised by the official contents endpoint before extracting.
    $contents = Invoke-RestMethod -Uri 'https://api.github.com/repos/jrathlev/InnoUnpacker-Windows-GUI/contents/innounp-2/bin?ref=master' -Headers $headers -UseBasicParsing -TimeoutSec 60
    $entries = @($contents | Where-Object { (Get-Property $_ 'name') -ceq 'innounp-2.zip' -and (Get-Property $_ 'type') -ceq 'file' })
    if ($entries.Count -ne 1) { throw 'Expected exactly one official innounp-2.zip entry.' }
    $blob = [string](Get-Property $entries[0] 'sha')
    $url = [string](Get-Property $entries[0] 'download_url')
    if ($blob -notmatch '^[a-f0-9]{40}$') { throw 'Invalid innounp Git blob identity.' }
    $archive = Get-CompactCacheFile $downloads $blob '.zip' 'innounp-2-'
    Save-InnoDownload $url $archive $blob $Git
    $stage = New-StagingPath $CacheRoot '.kit-'
    $final = Join-Path $CacheRoot ('inno-setup-' + $release.Version + '-' + $release.SHA256.Substring(0,16))
    if ((Test-Path -LiteralPath $stage) -or (Test-Path -LiteralPath $final)) { throw 'Inno Setup staging or compiler destination already exists. Move an incomplete cache aside manually.' }
    try {
        Ensure-Directory $stage
        $unpackerDir = Join-Path $stage 'unpacker'
        Extract-VerifiedZip $archive $unpackerDir -RequiredRoot '' -Label 'Inno Unpacker'
        $unpackers = @(Get-ChildItem -LiteralPath $unpackerDir -File -Recurse | Where-Object { $_.Name -match '^innounp(?:-2)?\.exe$' -and (Test-PeX64 $_.FullName -AllowX86) })
        if ($unpackers.Count -ne 1) { throw 'Expected exactly one compatible innounp console executable in the official ZIP.' }
        $unpacked = Join-Path $stage 'compiler'; Ensure-Directory $unpacked
        Write-Host 'Extracting official Inno Setup payload without executing its installer...'
        Run $unpackers[0].FullName @('-x','-b','-a','-n','-o',('-d' + $unpacked),$installer,'{app}\*')
        $app = Join-Path $unpacked '{app}'
        if (-not (Test-Path -LiteralPath $app -PathType Container)) { throw "Inno Unpacker did not create the expected payload directory: $app" }
        Assert-SafeDirectory $app
        $inno = Get-InnoCompilerInfo (Join-Path $app 'ISCC.exe') $stage $release.Version
        [IO.Directory]::Move($app,$final)
        $published = Join-Path $final 'ISCC.exe'
        Assert-InnoCompilerFiles $published
        $inno = [pscustomobject]@{ Path=$published; Version=$inno.Version }
        Write-Host "Portable Inno Setup ready: $($inno.Path)" -ForegroundColor Green
        return $inno
    } finally { if (Test-Path -LiteralPath $stage) { Remove-OwnedTree $stage } }
}
function Resolve-BuildOutput([string] $SourceRoot, [string] $Parent, [bool] $Standalone, [string] $Override) {
    if ($Override) { return [pscustomobject]@{ InCheckout=$false; Path=(Get-FullPath $Override) } }
    if ($Standalone) { return [pscustomobject]@{ InCheckout=$false; Path=(Join-Path $Parent 'nyrna-build') } }
    return [pscustomobject]@{ InCheckout=$true; History=(Join-Path $Parent 'nyrna-build'); Path=(Join-Path $SourceRoot 'output') }
}

# Only move validated, staged artifacts. Never clean the checkout's output
# directory. Preserve colliding names and roll the batch back on failure.
function Publish-CheckoutFiles([string] $Stage, [string] $Directory) {
    # Staging and history share the external build root, outside the source.
    $parent = Split-Path -Parent $Stage
    Assert-SafeDirectory $parent
    $history = Get-BuildOutputPath $parent
    $manifest = Join-Path $Stage 'build-info.txt'
    $report = Join-Path $history 'build-info.txt'
    $previous = Join-Path $history 'previous'
    $info = Get-Item -LiteralPath $manifest -Force -ErrorAction Stop
    if ($info.PSIsContainer -or ($info.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Invalid build manifest.' }
    New-Item -ItemType Directory -Path $history -ErrorAction Stop | Out-Null
    $moves = [Collections.Generic.Stack[object]]::new()
    try {
        foreach ($item in @(Get-ChildItem -LiteralPath $Stage -Force)) {
            if ($item.Name -eq 'build-info.txt') { continue }
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Unexpected link: $($item.FullName)" }
            $folder = $Directory
            Assert-SafeDirectory $folder
            [void][IO.Directory]::CreateDirectory($folder)
            $dest = Join-Path $folder $item.Name
            if (Test-Path -LiteralPath $dest) {
                $prior = Get-Item -LiteralPath $dest -Force
                if ($prior.PSIsContainer -ne $item.PSIsContainer -or ($prior.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    throw "Incompatible output path: $dest"
                }
                [void][IO.Directory]::CreateDirectory($previous)
                $saved = Join-Path $previous $item.Name
                if ($item.PSIsContainer) { [IO.Directory]::Move($dest,$saved) } else { [IO.File]::Move($dest,$saved) }
                $moves.Push(@{ From=$saved; To=$dest; Folder=$item.PSIsContainer })
            }
            if ($item.PSIsContainer) { [IO.Directory]::Move($item.FullName,$dest) } else { [IO.File]::Move($item.FullName,$dest) }
            $moves.Push(@{ From=$dest; To=$item.FullName; Folder=$item.PSIsContainer })
        }
        [IO.File]::Move($manifest,$report)
    } catch {
        while ($moves.Count) {
            $move = $moves.Pop()
            try {
                if ($move.Folder) { [IO.Directory]::Move($move.From,$move.To) } else { [IO.File]::Move($move.From,$move.To) }
            } catch { Write-Warning "Could not restore $($move.To) from $($move.From): $($_.Exception.Message)" }
        }
        throw
    }
    Write-Host "Build report: $report"
    if (Test-Path -LiteralPath $previous) { Write-Host "Previous files: $previous" }
}

function New-SourceSnapshot([string] $Source, [string] $Destination, [switch] $IncludeGenerated) {
    # Copy local modifications and untracked source inputs, not VCS metadata or
    # known generated directories. Refuse links rather than following them.
    $skipRootDirs = @('.git','.dart_tool','build','output','.idea')
    $skipRootFiles = @('.git','.flutter-plugins','.flutter-plugins-dependencies')
    $pending = [Collections.Generic.Stack[object]]::new()
    $pending.Push([pscustomobject]@{ From=$Source; To=$Destination; IsRoot=$true; Relative='' })
    while ($pending.Count -gt 0) {
        $current = $pending.Pop()
        Ensure-Directory $current.To
        foreach ($entry in @(Get-ChildItem -LiteralPath $current.From -Force)) {
            if (-not $IncludeGenerated -and $current.IsRoot -and (($entry.PSIsContainer -and $entry.Name -in $skipRootDirs) -or (-not $entry.PSIsContainer -and $entry.Name -in $skipRootFiles))) { continue }
            if (-not $IncludeGenerated -and $entry.Name -eq '.git') { continue }
            $relative = if ($current.Relative) { Join-Path $current.Relative $entry.Name } else { $entry.Name }
            if (-not $IncludeGenerated -and $relative.Replace('\','/') -eq 'windows/flutter/ephemeral') { continue }
            if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Source contains a reparse point; refusing to follow it: $($entry.FullName)" }
            $targetPath = Join-Path $current.To $entry.Name
            if ($entry.PSIsContainer) { $pending.Push([pscustomobject]@{ From=$entry.FullName; To=$targetPath; IsRoot=$false; Relative=$relative }) }
            else { [IO.File]::Copy($entry.FullName,$targetPath,$false) }
        }
    }
}
function Assert-GeneratedToolchain([string] $Root, $Vs) {
    $cache = Join-Path $Root 'build\windows\x64\CMakeCache.txt'
    if (-not (Test-Path -LiteralPath $cache -PathType Leaf)) { throw 'Expected x64 CMake cache not found; upstream build layout may have changed.' }
    $text = Get-Content -LiteralPath $cache -Raw
    $instance = Get-UniqueValue $text '(?m)^CMAKE_GENERATOR_INSTANCE:[^=\r\n]+=(?<value>[^\r\n]+)' 'CMake generator instance'
    $instance = $instance.Split(',')[0]
    if ((Get-FullPath $instance) -ne (Get-FullPath $Vs.Root)) { throw "CMake used an unexpected VS instance: $instance; expected $($Vs.Root)." }
    # The cache may expose the SDK only in CMake's generated compiler files.
    $compilerFiles = @(Get-ChildItem -LiteralPath (Join-Path $Root 'build\windows\x64\CMakeFiles') -Directory | ForEach-Object { Join-Path $_.FullName 'CMakeCXXCompiler.cmake' } | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })
    if ($compilerFiles.Count -ne 1) { throw 'Cannot verify the generated C++ compiler identity.' }
    $compiler = Get-UniqueValue (Get-Content -LiteralPath $compilerFiles[0] -Raw) '(?m)^set\(CMAKE_CXX_COMPILER "(?<value>[^"\r\n]+)"\)' 'CMake C++ compiler'
    if (-not (Test-Within $compiler $Vs.Root)) { throw "CMake compiler is outside selected VS instance: $compiler" }
    if (-not (Test-Within $compiler $Vs.Toolset)) { throw "CMake used a different MSVC toolset: $compiler; expected $($Vs.Toolset)." }
    $runnerProject = Join-Path $Root 'build\windows\x64\runner\nyrna.vcxproj'
    if (-not (Test-Path -LiteralPath $runnerProject -PathType Leaf)) { throw 'Cannot verify the generated Windows SDK selection.' }
    $sdkVersion = Get-UniqueValue (Get-Content -LiteralPath $runnerProject -Raw) '<WindowsTargetPlatformVersion>(?<value>[^<]+)</WindowsTargetPlatformVersion>' 'MSBuild Windows SDK version'
    if ($sdkVersion -ne $Vs.Sdk.Version) { throw "CMake selected Windows SDK $sdkVersion; expected $($Vs.Sdk.Version)." }
    return $compiler
}
function Assert-Bundle([string] $Root) {
    foreach ($file in @('nyrna.exe','flutter_windows.dll','data\flutter_assets\assets\lib\windows\NativeLibrary.dll')) { if (-not (Test-PeX64 (Join-Path $Root $file))) { throw "Missing or invalid x64 PE file: $file" } }
    $plugins = @(Get-ChildItem -LiteralPath $Root -File -Filter '*plugin.dll')
    if ($plugins.Count -eq 0) { throw 'No generated native Flutter plugin libraries were found.' }
    foreach ($plugin in $plugins) { if (-not (Test-PeX64 $plugin.FullName)) { throw "Invalid x64 plugin library: $($plugin.Name)" } }
    foreach ($relative in @('data\app.so','data\icudtl.dat','data\flutter_assets\AssetManifest.bin')) {
        $path = Join-Path $Root $relative
        if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or (Get-Item -LiteralPath $path).Length -le 0) { throw "Missing or empty bundle file: $relative" }
    }
}
function Copy-Bundle([string] $Source, [string] $Destination) {
    New-SourceSnapshot $Source $Destination -IncludeGenerated
}

try {
    if ($env:OS -ne 'Windows_NT' -or -not [Environment]::Is64BitProcess -or $env:PROCESSOR_ARCHITECTURE -ne 'AMD64') { throw 'A 64-bit Windows x64 PowerShell process is required.' }
    if ([Environment]::OSVersion.Version.Build -lt 17763) { throw 'Windows 10 version 1809 or newer is required.' }
    if ($AssumeYes -and -not $Target) { throw '-AssumeYes requires an explicit -Target.' }
    $bootstrapRoot = $PSScriptRoot
    Assert-BuildPathWhitespaceFree (Get-FullPath $bootstrapRoot) 'Script directory'
    $local = if ($RepoDir) { Get-FullPath $RepoDir } else { Find-SourceRoot $bootstrapRoot }
    $standalone = -not $local
    $source = if ($standalone) { Join-Path $bootstrapRoot 'nyrna' } else { $local }
    $source = Get-FullPath $source
    if (-not $standalone -and -not (Test-Source $source)) { throw "Not a complete Nyrna checkout: $source" }
    if (-not $standalone -and $UpdateSource) { throw '-UpdateSource applies only to the managed standalone checkout.' }
    $parent = Split-Path -Parent $source
    $base = Resolve-ToolchainBase $source $BaseDir
    if ($FlutterDir) { Assert-BuildPathWhitespaceFree (Get-FullPath $FlutterDir) 'Flutter SDK (-FlutterDir)' }
    if ($env:FLUTTER_ROOT -and -not $FlutterDir) { Assert-BuildPathWhitespaceFree (Get-FullPath $env:FLUTTER_ROOT) 'FLUTTER_ROOT' }
    $configuredPubCache = $env:PUB_CACHE
    $dartRoot = Resolve-DartWorkspace $base $env:LOCALAPPDATA ([bool]$BaseDir) ([bool]$AssumeYes)
    $separateDart = $dartRoot -ne $base
    Assert-DartPath $dartRoot 'Dart workspace'
    Assert-SafeDirectory $dartRoot
    if ($FlutterDir) { Assert-DartPath (Get-FullPath $FlutterDir) 'Flutter SDK (-FlutterDir)' }
    $pubCache = Resolve-PubCachePath $dartRoot $configuredPubCache
    Assert-DartPath $pubCache 'PUB_CACHE'
    $layout = Resolve-BuildOutput $source $parent $standalone $DistDir
    $checkoutOutput = $layout.InCheckout
    $dist = $layout.Path
    Assert-BuildPathWhitespaceFree $source 'Source (-RepoDir)'
    Assert-BuildPathWhitespaceFree $dist 'Distribution (-DistDir)'
    foreach ($path in @($source,$base,$dist)) {
        Assert-SafeDirectory $path
        if ($path -eq [IO.Path]::GetPathRoot($path)) { throw "A drive root cannot be used as a source, cache or distribution directory: $path" }
    }
    foreach ($pair in @(@($source,$base),@($source,$dist),@($base,$dist))) {
        if ($checkoutOutput -and $pair[0] -eq $source -and $pair[1] -eq $dist) { continue }
        if ((Test-Within $pair[0] $pair[1]) -or (Test-Within $pair[1] $pair[0])) { throw "Source, cache and distribution directories must be disjoint: $($pair -join ' / ')" }
    }
    if ($standalone -and (Test-Path -LiteralPath $source) -and -not (Test-Source $source)) { throw "Standalone destination already exists and is not complete: $source. Move it aside manually." }
    # Validate the chosen cache before installing or downloading anything.
    Assert-SafeDirectory $pubCache
    if ((Test-Within $pubCache $source) -or (Test-Within $pubCache $dist)) { throw 'PUB_CACHE must not be inside the original source or distribution directory.' }
    $stageParent = $dist
    if ($checkoutOutput) {
        $stageParent = $layout.History
        Assert-SafeDirectory $stageParent
        foreach ($other in @($source,$base)) {
            if ((Test-Within $stageParent $other) -or (Test-Within $other $stageParent)) {
                throw "Checkout history must be separate from source and toolchain: $stageParent"
            }
        }
    }
    if ($separateDart) {
        foreach ($other in @($base,$source,$dist,$stageParent)) {
            if ((Test-Within $dartRoot $other) -or (Test-Within $other $dartRoot)) { throw "Dart workspace overlaps $other" }
        }
    }
    $script:SelectedTarget = Select-Target
    if (-not $script:SelectedTarget) { $cancelled = $true; $exitCode = 0; return }
    Step 'Nyrna - Build configuration'
    Write-Host "Source        : $source"
    Write-Host "Source mode   : $(if ($standalone) { 'Standalone' } else { 'Existing checkout' })"
    Write-Host "Toolchain     : $base"
    Write-Host "Output        : $dist"
    if ($checkoutOutput) { Write-Host "History       : $stageParent" }
    if ($separateDart) { Write-Host "Dart workspace: $dartRoot (Flutter SDK and temporary build files)" }
    Write-Host "Pub cache     : $pubCache"
    Write-Host "Target        : $script:SelectedTarget"
    if (-not ($NoInstall -or $NoVisualStudioChanges) -and (Test-MissingX86PowerShell)) {
        Write-Host 'VC++ runtimes : Before VS setup, update missing or outdated x86/x64 runtimes system-wide (PowerShell x86 absent).'
    }
    Write-Host "Update        : $([bool]$UpdateSource)"
    Write-Host "Install       : $(-not $NoInstall)"
    if (-not $NoInstall) { Write-Host 'Fallback      : WinGet if portable tools are unavailable (includes WinGet setup if needed).' }
    if (-not (Confirm-Build $separateDart)) { Write-Host 'Build cancelled.'; $cancelled = $true; $exitCode = 0; return }
    [Net.ServicePointManager]::SecurityProtocol = $originalTls -bor [Net.SecurityProtocolType]::Tls12
    [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
    Ensure-Directory $base; Ensure-Directory $dist
    $cacheLock = Acquire-Lock (Join-Path $base '.bootstrapper.lock')
    if ($separateDart) {
        Ensure-Directory $dartRoot
        $dartLock = Acquire-Lock (Join-Path $dartRoot '.bootstrapper.lock')
    }
    # Lock beside the checkout rather than creating files inside it. A common
    # local lock root serializes runs even when -BaseDir differs.
    $sourceLock = Get-SourceLock $source 'Nyrna-Build-Bootstrapper'
    Step 'Acquiring source'
    $git = Ensure-Git $base
    $env:GIT_OPTIONAL_LOCKS = '0'
    if ($standalone) {
        if (-not (Test-Path -LiteralPath $source)) {
            New-StandaloneCheckout $git $source $sourceUrl $upstreamBranch { param($g,$checkout) Assert-Standalone $g $checkout }
        }
        Assert-Standalone $git $source
        if ($UpdateSource) {
            Update-StandaloneCheckout $git $source $upstreamBranch
            Assert-Standalone $git $source
        }
    }
    $revision = 'source snapshot (no Git metadata)'; $dirty = 'unknown'
    if (Test-Path -LiteralPath (Join-Path $source '.git')) {
        $revision = Capture $git @('-C',$source,'rev-parse','HEAD')
        $status = Capture $git @('-C',$source,'status','--porcelain','--untracked-files=all')
        $dirty = [string][bool]$status
    }
    Step 'Creating isolated source snapshot'
    $newWork = New-StagingPath $dartRoot '.work-'
    if (Test-Path -LiteralPath $newWork) { throw 'Unexpected snapshot directory collision.' }
    $workDir = $newWork
    New-SourceSnapshot $source $workDir
    $requirements = Read-RepositoryRequirements $workDir
    $manifestHash = (Get-FileHash -LiteralPath (Join-Path $workDir 'pubspec.yaml') -Algorithm SHA256).Hash
    $lockHash = (Get-FileHash -LiteralPath (Join-Path $workDir 'pubspec.lock') -Algorithm SHA256).Hash
    Write-Host "Nyrna: $($requirements.Version); upstream CMake minimum: $($requirements.UpstreamCMake); effective minimum: $($requirements.CMake)"
    foreach ($range in $requirements.Dart) { Write-Host "Dart constraint: >=$($range.Min) <$($range.Max)" }
    foreach ($range in $requirements.Flutter) { Write-Host "Flutter constraint: >=$($range.Min)" }
    if ($requirements.Pin) { Write-Host "Flutter exact version: $($requirements.Pin)" }
    $env:FLUTTER_SUPPRESS_ANALYTICS = 'true'
    # Keep the effective Pub cache whitespace-free without changing persistent settings.
    if ($env:FLUTTER_ROOT -match '[()]') { $env:FLUTTER_ROOT = $null }
    $env:PUB_CACHE = $pubCache
    Ensure-Directory $env:PUB_CACHE
    foreach ($name in @('CI','GITHUB_ACTIONS','GITHUB_TOKEN','GH_TOKEN','CMAKE_GENERATOR_INSTANCE','CMAKE_GENERATOR','CMAKE_GENERATOR_PLATFORM','CMAKE_GENERATOR_TOOLSET','CMAKE_TOOLCHAIN_FILE','CMAKE_POLICY_DEFAULT_CMP0149','CMAKE_WINDOWS_KITS_10_DIR','VSINSTALLDIR','VCINSTALLDIR','VCToolsInstallDir','WindowsSdkDir','WindowsSDKVersion','INCLUDE','LIB','LIBPATH')) { [Environment]::SetEnvironmentVariable($name,$null,'Process') }
    $flutter = Ensure-Flutter $requirements $dartRoot $base
    if ((Test-Within $flutter.Root $source) -or (Test-Within $flutter.Root $dist)) { throw 'Flutter SDK must be outside the source and distribution directories.' }
    foreach ($buildPath in @($flutter.Root,$workDir,$env:PUB_CACHE)) {
        Assert-DartPath $buildPath 'Native Dart build path'
    }
    Add-ToolPath (Join-Path $flutter.Root 'bin')
    $env:FLUTTER_ROOT = $flutter.Root
    Write-Host "Flutter $($flutter.Version), Dart $($flutter.DartVersion): $($flutter.Root)" -ForegroundColor Green
    Read-FlutterVisualStudioRequirements $flutter.Root
    $vs = Ensure-VisualStudio $requirements
    $inno = $null
    if ($script:SelectedTarget -in @('Installer','Both')) { $inno = Ensure-InnoSetup $base $git }
    Push-Location -LiteralPath $workDir
    try {
        Step 'Checking Flutter Windows development environment'
        # Doctor may report unrelated Android/web issues; the build is the definitive check.
        $doctor = Capture $flutter.Flutter @('doctor','-v') @(0,1)
        Write-Host $doctor
        $reported = @([regex]::Matches($doctor,'(?m)Visual Studio at (?<value>[^\r\n]+)') | ForEach-Object { $_.Groups['value'].Value.Trim() } | Select-Object -Unique)
        if ($reported.Count -ne 1 -or (Get-FullPath $reported[0]) -ne $vs.DiscoveredRoot) { throw 'Flutter doctor did not confirm the expected Visual Studio instance. Review the diagnostic above; no additional VS changes will be attempted.' }
        Write-Host 'Flutter confirmed the expected Visual Studio installation. Android/web tooling is not required for this build.' -ForegroundColor Green
        Step 'Restoring locked Dart dependencies'
        Restore-LockedPubPackages $flutter.Flutter $git (Join-Path $workDir 'pubspec.lock') $env:PUB_CACHE
        if ((Get-FileHash -LiteralPath 'pubspec.lock' -Algorithm SHA256).Hash -ne $lockHash) { throw 'Pub changed the upstream lockfile; refusing an unlocked build.' }
        Step 'Generating source and localizations'
        Run $flutter.Dart @('run','build_runner','build','--delete-conflicting-outputs')
        Run $flutter.Flutter @('gen-l10n')
        if ($RunTests) { Step 'Running upstream tests'; Run $flutter.Flutter @('test','--no-pub') }
        Step 'Building Windows x64 release'
        # Flutter selects the native Windows architecture; this script requires an x64 host.
        Run $flutter.Flutter @('build','windows','--release','--no-pub')
        $compiler = Assert-GeneratedToolchain $workDir $vs
        if ((Get-FileHash -LiteralPath 'pubspec.yaml' -Algorithm SHA256).Hash -ne $manifestHash -or (Get-FileHash -LiteralPath 'pubspec.lock' -Algorithm SHA256).Hash -ne $lockHash) { throw 'Source dependency manifests changed during build.' }
        $bundle = Join-Path $workDir 'build\windows\x64\runner\Release'
        Assert-Bundle $bundle
        foreach ($file in $script:RuntimeFiles) { Copy-Item -LiteralPath (Join-Path $vs.Runtime $file) -Destination (Join-Path $bundle $file) -Force }
        foreach ($file in @('README.md','LICENSE','ATTRIBUTION.md')) { if (Test-Path -LiteralPath $file -PathType Leaf) { Copy-Item -LiteralPath $file -Destination $bundle -Force } }
        Step 'Packaging selected distribution'
        Assert-SafeDirectory $stageParent
        [void][IO.Directory]::CreateDirectory($stageParent)
        $newPublish = New-StagingPath $stageParent '.staging-'
        if (Test-Path -LiteralPath $newPublish) { throw 'Unexpected distribution staging directory collision.' }
        $publishStage = $newPublish; Ensure-Directory $publishStage
        if ($script:SelectedTarget -in @('Installer','Both')) {
            Run $inno.Path @("/DAppVersion=$($requirements.Version)","/O$publishStage",'/FNyrna-Windows-Installer',(Join-Path $workDir 'packaging\windows\inno_setup.iss'))
            $installer = Join-Path $publishStage 'Nyrna-Windows-Installer.exe'
            if (-not (Test-PeX64 $installer -AllowX86) -or (Get-Item -LiteralPath $installer).Length -lt 1024) { throw 'Expected Inno Setup installer not found or empty.' }
        }
        if ($script:SelectedTarget -in @('Portable','Both')) {
            $portable = New-StagingPath $workDir '.portable-'; Copy-Bundle $bundle $portable
            [IO.File]::WriteAllBytes((Join-Path $portable 'PORTABLE'),[byte[]]@())
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $zipPath = Join-Path $publishStage 'Nyrna-Windows-Portable.zip'
            [IO.Compression.ZipFile]::CreateFromDirectory($portable,$zipPath,[IO.Compression.CompressionLevel]::Optimal,$false)
            $zip = [IO.Compression.ZipFile]::OpenRead($zipPath)
            try {
                foreach ($entry in @('nyrna.exe','PORTABLE','flutter_windows.dll','data/app.so')) {
                    $matching = @($zip.Entries | Where-Object { $_.FullName.Replace('\','/') -ceq $entry })
                    if ($matching.Count -ne 1) { throw "Portable archive missing required entry: $entry" }
                }
            } finally { $zip.Dispose() }
        }
        if ($script:SelectedTarget -eq 'Unpacked') { Copy-Bundle $bundle (Join-Path $publishStage 'Nyrna'); Assert-Bundle (Join-Path $publishStage 'Nyrna') }
        $metadata = @('Nyrna Build Bootstrapper','',"Application: $($requirements.Version)","Source commit: $revision","Source dirty: $dirty","Target: $script:SelectedTarget","Flutter: $($flutter.Version)","Dart: $($flutter.DartVersion)","Visual Studio: $($vs.Root)","C++ compiler: $compiler","Windows SDK: $($vs.Sdk.Version)","Pubspec SHA256: $manifestHash","Lockfile SHA256: $lockHash", "Tests requested: $RunTests", "Build UTC: $([DateTime]::UtcNow.ToString('o'))",'','SHA-256 fingerprints:')
        if ($null -ne $inno) { $metadata += "Inno Setup: $($inno.Version)" }
        foreach ($file in @(Get-ChildItem -LiteralPath $publishStage -File -Recurse | Sort-Object FullName)) {
            $relative = $file.FullName.Substring($publishStage.Length + 1)
            $metadata += "$((Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash)  $relative ($($file.Length.ToString('N0')) bytes)"
        }
        [IO.File]::WriteAllLines((Join-Path $publishStage 'build-info.txt'),[string[]]$metadata,[Text.UTF8Encoding]::new($false))
        if ($checkoutOutput) {
            Publish-CheckoutFiles $publishStage $dist
            $final = $dist
        } else {
            $final = Get-BuildOutputPath $dist
            if (Test-Path -LiteralPath $final) { throw "Distribution already exists: $final" }
            [IO.Directory]::Move($publishStage,$final); $publishStage = ''
        }
        Step 'Build completed'
        Write-Host "Output: $final" -ForegroundColor Green
        $exitCode = 0
    } finally { Pop-Location }
} catch {
    Write-BuildFailure $_
    $exitCode = 1
} finally {
    foreach ($temporary in @($publishStage,$workDir)) { Clear-BuildTemporaryPath $temporary }
    if ($null -ne $sourceLock) { $sourceLock.Dispose() }
    if ($null -ne $dartLock) { $dartLock.Dispose() }
    if ($null -ne $cacheLock) { $cacheLock.Dispose() }
    foreach ($name in $originalEnvironment.Keys) { [Environment]::SetEnvironmentVariable($name,$originalEnvironment[$name],'Process') }
    [Net.ServicePointManager]::SecurityProtocol = $originalTls
    [Console]::OutputEncoding = $originalConsoleEncoding
    Wait-BuildExit ($NoPause -or $cancelled)
}
exit $exitCode
