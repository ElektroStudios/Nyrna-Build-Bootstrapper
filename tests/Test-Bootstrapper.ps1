#Requires -Version 5.1
# Copyright 2026 ElektroStudios
# SPDX-License-Identifier: MIT
# Parser and isolated regression fixtures; no real installation, network or build.
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$path = Join-Path (Split-Path -Parent $PSScriptRoot) 'src/nyrna_build_bootstrapper.ps1'
$tokens = $null; $errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($path,[ref]$tokens,[ref]$errors)
if (@($errors).Count -gt 0) { throw ($errors | Out-String) }
Write-Host 'PASS: PowerShell parser'
# Verify the actual Windows build invocation without executing the entry point.
$buildCalls = @($ast.FindAll({ param($node)
    $node -is [System.Management.Automation.Language.CommandAst] -and
    $node.GetCommandName() -eq 'Run' -and
    $node.Extent.Text -match '^Run \$flutter\.Flutter @\(''build'',''windows'''
}, $true))
if ($buildCalls.Count -ne 1 -or $buildCalls[0].Extent.Text -cne 'Run $flutter.Flutter @(''build'',''windows'',''--release'',''--no-pub'')') {
    throw 'FAIL: Windows build must use native host architecture without an unsupported target option.'
}
Write-Host 'PASS: native Windows build arguments'
if ($ast.Extent.Text -notmatch 'Test-ToolUnavailable') { throw 'Missing Inno Setup fallback guard' }
Write-Host 'PASS: no Inno Setup installation command'

# Import only top-level function definitions, never the executable body.
foreach ($node in $ast.EndBlock.Statements) {
    if ($node -is [System.Management.Automation.Language.FunctionDefinitionAst]) {
        . ([scriptblock]::Create($node.Extent.Text))
    }
}
function Assert-True([bool] $Value, [string] $Label) {
    if (-not $Value) { throw "FAIL: $Label" }
    Write-Host "PASS: $Label"
}
function Assert-Throws([scriptblock] $Action, [string] $Pattern, [string] $Label) {
    try { & $Action | Out-Null } catch {
        if ($_.Exception.Message -notmatch $Pattern) { throw "FAIL: $Label; unexpected exception: $($_.Exception.Message)" }
        Write-Host "PASS: $Label"; return
    }
    throw "FAIL: $Label; expected exception."
}
function Write-Fixture([string] $Root, [string] $Relative, [string] $Content) {
    $file = Join-Path $Root $Relative
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $file))
    [IO.File]::WriteAllText($file,$Content,[Text.UTF8Encoding]::new($false))
}
$script:SelectedTarget = 'Both'
$FlutterVersion = ''
$VisualStudioPath = ''
$AllowPrerelease = $false
$NoInstall = $false
$NoVisualStudioChanges = $false
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('nyrna-tests-' + [guid]::NewGuid().ToString('N'))
try {
    Ensure-Directory $fixture
    # Pure path-policy tests: do not create or modify any real root-level cache.
    $driveRoot = [IO.Path]::GetPathRoot($fixture)
    $plainSource = Join-Path $driveRoot 'nyrna-fixture\source'
    $spacedSource = Join-Path $driveRoot 'nyrna fixture\source'
    $plainBase = Join-Path $driveRoot 'nyrna-fixture\cache'
    $spacedBase = Join-Path $driveRoot 'nyrna fixture\cache'
    Assert-True ((Resolve-ToolchainBase $plainSource '') -eq (Join-Path (Split-Path -Parent $plainSource) 'nyrna-toolchain')) 'space-free default cache remains beside source'
    Assert-Throws { Resolve-ToolchainBase $spacedSource '' } 'must not contain whitespace' 'spaced default cache rejected instead of drive-root relocation'
    Assert-True ((Resolve-ToolchainBase $spacedSource $plainBase) -eq $plainBase) 'explicit whitespace-free cache respected'
    Assert-Throws { Resolve-ToolchainBase $spacedSource $spacedBase } 'must not contain whitespace' 'explicit spaced cache fails before provisioning'
    Assert-Throws { Resolve-PubCachePath $plainBase $spacedBase } 'must not contain whitespace' 'explicit Pub cache rejected instead of private fallback'
    Assert-True ((Resolve-PubCachePath $plainBase '') -eq (Join-Path $plainBase 'pub-cache')) 'unconfigured Pub cache remains under selected toolchain'
    foreach ($label in @('Script directory','Source (-RepoDir)','Distribution (-DistDir)','Flutter SDK (-FlutterDir)','FLUTTER_ROOT')) {
        Assert-Throws { Assert-BuildPathWhitespaceFree $spacedSource $label } 'must not contain whitespace' "$label rejects whitespace"
    }
    Assert-BuildPathWhitespaceFree $plainSource 'Fixture'
    Assert-True ((Resolve-PubCachePath $plainBase (Join-Path $driveRoot 'pub-fixture')) -eq (Join-Path $driveRoot 'pub-fixture')) 'space-free configured Pub cache respected'
    Assert-True ((Test-BuildPathWhitespace $spacedSource) -and -not (Test-BuildPathWhitespace $plainSource)) 'build path whitespace detection'
    # Synthetic releases: numerical sorting, stable-only, exact official asset name and digest.
    function New-InnoReleaseFixture([string] $Version, [bool] $Preview = $false, [bool] $Draft = $false, [string] $Digest = ('a' * 64)) {
        $name = "innosetup-$Version.exe"
        return [pscustomobject]@{ draft=$Draft; prerelease=$Preview; assets=@([pscustomobject]@{ name=$name; browser_download_url="https://github.com/jrsoftware/issrc/releases/download/fixture/$name"; digest="sha256:$Digest" }) }
    }
    $innoReleases = @((New-InnoReleaseFixture '6.9.9'),(New-InnoReleaseFixture '6.10.0'),(New-InnoReleaseFixture '6.99.0' $true),(New-InnoReleaseFixture '6.100.0' $false $true),(New-InnoReleaseFixture '6.101.0' $false $false 'bad'),(New-InnoReleaseFixture '7.1.0'))
    $innoRelease = Select-InnoRelease $innoReleases
    Assert-True ($innoRelease.Version -eq [version]'6.10.0' -and $innoRelease.SHA256 -eq ('a' * 64)) 'portable Inno release selection excludes preview, draft, incompatible major and missing digest'
    Assert-Throws { Select-InnoRelease @((New-InnoReleaseFixture '6.9.9' $true)) } 'No stable Inno Setup' 'no unchecked installer fallback'
    Assert-Throws { Save-InnoDownload 'https://example.invalid/innounp.zip' (Join-Path $fixture 'bad-inno.zip') ('a' * 40) 'git.exe' } 'Invalid official innounp' 'unpacker download source allowlist'
    Assert-Throws { Save-InnoDownload 'https://example.invalid/innosetup.exe' (Join-Path $fixture 'bad-inno.exe') ('a' * 64) } 'Invalid official Inno Setup' 'compiler download source allowlist'
    # ISCC file-version resources need not match the engine version or release name.
    $banner = "Inno Setup 6 Command-Line Compiler`r`nCompiler engine version: Inno Setup 6.10.0`r`nSuccessful compile"
    Assert-True ((Get-InnoEngineVersion $banner) -eq [version]'6.10.0') 'compiler engine version from actual ISCC banner'
    Assert-InnoEngineVersion (Get-InnoEngineVersion $banner) ([version]'6.10.0')
    Assert-Throws { Assert-InnoEngineVersion (Get-InnoEngineVersion $banner) ([version]'6.10.1') } 'engine version mismatch' 'reject mismatched actual engine version'
    Assert-Throws { Get-InnoEngineVersion 'Inno Setup archive version detected: 6.10.0' } 'exactly one' 'archive format is not compiler engine version'
    Assert-Throws { Get-InnoEngineVersion 'Compiler engine version: Inno Setup 6.10.0-beta' } 'exactly one' 'reject prerelease engine'
    Assert-Throws { Get-InnoEngineVersion ($banner + "`nCompiler engine version: Inno Setup 6.10.1") } 'exactly one' 'reject ambiguous engine banner'
    Assert-Throws { Assert-InnoCompilerFiles (Join-Path $fixture 'missing-ISCC.exe') } 'compiler executable not found' 'specific missing compiler diagnostic'
    $invalidInno = Join-Path $fixture 'invalid-inno'
    Write-Fixture $invalidInno 'ISCC.exe' 'not a PE file'
    Assert-Throws { Assert-InnoCompilerFiles (Join-Path $invalidInno 'ISCC.exe') } 'not an x86 or x64 PE' 'specific invalid executable diagnostic'
    # Minimal synthetic PE header: no version resources; the file preflight must not require them.
    $fakePe = New-Object byte[] 128
    $fakePe[0] = 0x4D; $fakePe[1] = 0x5A; $fakePe[60] = 64
    $fakePe[64] = 0x50; $fakePe[65] = 0x45; $fakePe[68] = 0x4C; $fakePe[69] = 0x01
    [IO.File]::WriteAllBytes((Join-Path $invalidInno 'ISCC.exe'),$fakePe)
    Assert-Throws { Assert-InnoCompilerFiles (Join-Path $invalidInno 'ISCC.exe') } 'support file:.*ISCmplr.dll' 'specific missing support file diagnostic'
    foreach ($name in @('ISCmplr.dll','ISPP.dll','ISPPBuiltins.iss','Default.isl','Setup.e32','SetupLdr.e32')) { Write-Fixture $invalidInno $name 'fixture' }
    Assert-InnoCompilerFiles (Join-Path $invalidInno 'ISCC.exe')
    Write-Host 'PASS: static compiler preflight does not require PE string version resources'
    $source = Join-Path $fixture 'source' 
    Write-Fixture $source 'pubspec.yaml' @'
name: nyrna
version: 9.8.7

environment:
  sdk: ">=3.8.0 <4.0.0"

dev_dependencies:
  build_runner: ^2.4.6
'@
    Write-Fixture $source 'pubspec.lock' @'
packages:
  example:
    dependency: transitive
    source: hosted
    version: "2.1.0"
  flutter:
    dependency: "direct main"
    description: flutter
    source: sdk
    version: "0.0.0"
  flutter_test:
    dependency: "direct dev"
    description: flutter
    source: sdk
    version: "0.0.0"
  matcher:
    dependency: transitive
    source: hosted
    version: "0.12.18"
sdks:
  dart: ">=3.10.3 <4.0.0"
  flutter: ">=3.38.4"
'@
    Write-Fixture $source 'windows\CMakeLists.txt' 'cmake_minimum_required(VERSION 3.15)'
    Write-Fixture $source '.github\workflows\build-windows.yml' @'
steps:
  - name: Setup Flutter
    uses: subosito/flutter-action@v2
'@
    Write-Fixture $source 'BUILDING.md' @'
flutter pub get
dart run build_runner build --delete-conflicting-outputs
flutter build windows
'@
    Write-Fixture $source 'packaging\windows\inno_setup.iss' @'
[Setup]
AppVersion={#AppVersion}
[Files]
Source: "build\windows\x64\runner\Release\*"; DestDir: "{app}"
'@
    Write-Fixture $source 'lib\main.dart' 'void main() {}'
    Write-Fixture $source 'assets\lib\windows\NativeLibrary.dll' 'fixture only'
    # Synthetic lockfile: recover only exact refs; preserve branch-based packages.
    $gitLock = Join-Path $fixture 'git-fixture.lock'
    $lockedRef = 'a' * 40; $otherRef = 'b' * 40
    $lockedUrl = 'https://github.com/example/fixture.git'
    Write-Fixture $fixture 'git-fixture.lock' @"
packages:
  fixture_git:
    dependency: "direct overridden"
    description:
      path: "packages/example"
      ref: "$lockedRef"
      resolved-ref: "$lockedRef"
      url: "$lockedUrl"
    source: git
    version: "0.1.0"
  branch_git:
    dependency: transitive
    description:
      path: "."
      ref: main
      resolved-ref: $otherRef
      url: https://github.com/example/branch.git
    source: git
    version: "0.1.0"
  hosted_package:
    dependency: transitive
    description:
      name: hosted_package
    source: hosted
    version: "1.0.0"
sdks:
  dart: ">=3.10.3 <4.0.0"
"@
    $gitRecords = @(Get-LockedGitDependencies $gitLock)
    Assert-True ($gitRecords.Count -eq 1 -and $gitRecords[0].Name -eq 'fixture_git' -and $gitRecords[0].Ref -eq $lockedRef -and $gitRecords[0].Url -eq $lockedUrl) 'dynamic exact Git dependency selection; branch and hosted records ignored'
    $expectedCacheName = 'fixture-e87a49289f8f2f62a5f4d48ff1eb7e2319ccc19b'
    Assert-True ((Split-Path -Leaf (Get-PubGitCachePath $fixture $lockedUrl)) -ceq $expectedCacheName) 'Pub canonical Git cache identity matches SHA-1 of URL'
    $diagnostic = "Because app depends on fixture_git from git which doesn't exist (Could not find git ref '$lockedRef' (fatal: bad object $lockedRef`n)), version solving failed."
    Assert-True ((Get-MissingLockedGitRef $diagnostic) -ceq $lockedRef) 'exact missing Git object diagnostic recognized'
    Assert-True (-not (Get-MissingLockedGitRef "Could not find git ref '$lockedRef' (fatal: bad object $otherRef)")) 'different object diagnostic rejected'
    Assert-True (-not (Get-MissingLockedGitRef 'version solving failed: incompatible SDK')) 'unrelated Pub error not retried'
    Assert-True ($gitRecords[0].ManifestPath -ceq 'packages/example/pubspec.yaml') 'locked package path extracted as Git tree path'
    $candidate = Get-LockedGitRecoveryCandidate $diagnostic $gitLock
    Assert-True ($null -ne $candidate -and $candidate.Ref -ceq $lockedRef) 'original missing-object recovery preserved'
    $missingFile = 'Could not find a file named "packages/example/pubspec.yaml" in ' + $lockedUrl + ' ' + $lockedRef + '.'
    $candidate = Get-LockedGitRecoveryCandidate $missingFile $gitLock
    Assert-True ($null -ne $candidate -and $candidate.Name -ceq 'fixture_git') 'fresh-cache missing-file diagnostic matched to exact lock record'
    Assert-True ($null -eq (Get-LockedGitRecoveryCandidate ($missingFile.Replace('packages/example/','packages/other/')) $gitLock)) 'wrong package path rejected'
    Assert-True ($null -eq (Get-LockedGitRecoveryCandidate ($missingFile.Replace($lockedRef,$otherRef)) $gitLock)) 'wrong revision rejected'
    Assert-True ($null -eq (Get-LockedGitRecoveryCandidate ($missingFile.Replace($lockedUrl,'https://github.com/example/other.git')) $gitLock)) 'wrong origin rejected'
    Assert-True ($null -eq (Get-LockedGitRecoveryCandidate ($missingFile + "`n" + $missingFile) $gitLock)) 'ambiguous missing-file diagnostics rejected'
    Assert-True ($null -eq (Get-LockedGitRecoveryCandidate 'version solving failed: incompatible SDK' $gitLock)) 'unrelated failure not eligible for recovery'
    # Use a second lock fixture to exercise a root package and unsafe tree paths.
    $rootLock = Join-Path $fixture 'git-root.lock'
    Write-Fixture $fixture 'git-root.lock' ((Get-Content -LiteralPath $gitLock -Raw).Replace('path: "packages/example"','path: "."'))
    $rootRecords = @(Get-LockedGitDependencies $rootLock)
    Assert-True ($rootRecords.Count -eq 1 -and $rootRecords[0].ManifestPath -ceq 'pubspec.yaml') 'root package manifest normalized'
    Write-Fixture $fixture 'git-root.lock' ((Get-Content -LiteralPath $gitLock -Raw).Replace('path: "packages/example"','path: "packages/../example"'))
    Assert-True (@(Get-LockedGitDependencies $rootLock).Count -eq 0) 'unsafe Git package path rejected' 
    Assert-Throws { Repair-LockedGitRef 'unused-git.exe' $fixture $gitRecords[0] } 'expected Git cache is missing' 'missing canonical cache is not created by fallback'
    $NoInstall = $true
    Assert-Throws { Repair-LockedGitRef 'unused-git.exe' $fixture $gitRecords[0] } 'disabled by -NoInstall' 'NoInstall prohibits exact Git fetch fallback'
    $NoInstall = $false
    # Verify a safe ZIP with nested entries and rejection of traversal before extraction.
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $testZip = Join-Path $fixture 'valid-sdk.zip'
    $zip = [IO.Compression.ZipFile]::Open($testZip,[IO.Compression.ZipArchiveMode]::Create)
    try {
        $entry = $zip.CreateEntry('flutter/bin/test.txt')
        $stream = $entry.Open()
        try { $bytes = [Text.Encoding]::UTF8.GetBytes('fixture'); $stream.Write($bytes,0,$bytes.Length) } finally { $stream.Dispose() }
    } finally { $zip.Dispose() }
    $extracted = Join-Path $fixture 'extracted'
    Extract-VerifiedZip $testZip $extracted
    Assert-True ((Get-Content -LiteralPath (Join-Path $extracted 'bin\test.txt') -Raw) -eq 'fixture') 'validated ZIP extraction preserves content'
    $badZip = Join-Path $fixture 'unsafe-sdk.zip'
    $zip = [IO.Compression.ZipFile]::Open($badZip,[IO.Compression.ZipArchiveMode]::Create)
    try { [void]$zip.CreateEntry('flutter/../../escape.txt') } finally { $zip.Dispose() }
    Assert-Throws { Extract-VerifiedZip $badZip (Join-Path $fixture 'bad-extract') } 'Unsafe ZIP entry' 'ZIP traversal rejected before extraction'
    Extract-VerifiedZip $testZip (Join-Path $fixture 'generic-extract') -RequiredRoot '' -Label 'Fixture'
    Assert-Throws { Extract-VerifiedZip $badZip (Join-Path $fixture 'generic-bad-extract') -RequiredRoot '' -Label 'Fixture' } 'Unsafe ZIP entry' 'generic unpacker ZIP retains traversal protection'
    $requirements = Read-RepositoryRequirements $source
    Assert-True ($requirements.Version -eq '9.8.7') 'dynamic app version'
    Assert-True ($requirements.UpstreamCMake -eq [version]'3.15' -and $requirements.CMake -eq [version]'3.21') 'upstream and implementation CMake minimums'
    Assert-True (Test-FlutterVersion '3.38.4' '3.10.3' $requirements) 'SDK boundary accepted'
    Assert-True (-not (Test-FlutterVersion '3.38.3' '3.10.3' $requirements)) 'Flutter below lockfile minimum rejected'
    Assert-True (-not (Test-FlutterVersion '3.38.4' '3.8.0' $requirements)) 'manifest-only Dart compatibility rejected'
    Assert-True (-not (Test-FlutterVersion '4.0.0' '4.0.0' $requirements)) 'Dart upper boundary rejected'
    Assert-True (-not (Test-FlutterVersion '3.38.4-beta' '3.10.3' $requirements)) 'prerelease SDK rejected'
    # Mixed-schema JSON reproduces the historical missing-property failure under StrictMode.
    $catalogJson = @'
{
  "base_url": "https://storage.googleapis.com/flutter_infra_release/releases",
  "releases": [
    {"channel":"stable","version":"2.0.0","archive":"stable/windows/flutter_windows_2.0.0-stable.zip","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},
    {"channel":"stable","version":"3.99.9","archive":"stable/windows/flutter_windows_3.99.9-stable.zip","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},
    {"channel":"stable","version":"3.99.8","dart_sdk_version":"3.10.3","archive":"stable/windows/flutter_windows_3.99.8-stable.zip"},
    {"channel":"stable","version":"3.99.7","dart_sdk_version":"3.10.3","dart_sdk_arch":"arm64","archive":"stable/windows/flutter_windows_3.99.7-stable.zip","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},
    {"channel":"stable","version":"3.99.6","dart_sdk_version":"4.0.0","archive":"stable/windows/flutter_windows_3.99.6-stable.zip","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},
    {"channel":"stable","version":"3.99.5","dart_sdk_version":"3.10.3","archive":"stable/windows/flutter_windows_3.99.5-stable.zip","sha256":"invalid"},
    {"channel":"stable","version":"3.99.4","dart_sdk_version":"3.10.3","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},
    {"version":"3.99.3","dart_sdk_version":"3.10.3"},
    {"channel":"beta","version":"3.99.2","dart_sdk_version":"3.10.3"},
    {"channel":"stable","version":"3.40.2","dart_sdk_version":"3.10.3","dart_sdk_arch":"x64","archive":"stable/windows/flutter_windows_3.40.2-stable.zip","sha256":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"},
    {"channel":"stable","version":"3.40.10","dart_sdk_version":"3.10.4","dart_sdk_arch":"x64","archive":"stable/windows/flutter_windows_3.40.10-stable.zip","sha256":"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"},
    {"channel":"stable","version":"3.38.4","dart_sdk_version":"3.10.3","archive":"stable/windows/flutter_windows_3.38.4-stable.zip","sha256":"dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"}
  ]
}
'@
    $catalog = ConvertFrom-Json -InputObject $catalogJson
    $release = Select-FlutterRelease $catalog $requirements { param($Version,$Required) $Version -eq '3.40.10' }
    Assert-True ($release.Version -eq '3.40.10' -and $release.DartVersion -eq '3.10.4' -and $release.URL -eq ($catalog.base_url + '/stable/windows/flutter_windows_3.40.10-stable.zip')) 'mixed catalog skips incomplete/invalid/incompatible records and rejects SDK pin conflicts'
    Assert-True ((Select-FlutterRelease $catalog $requirements { param($Version,$Required) $Version -ne '3.38.4' }).Version -eq '3.40.2') 'lowest compatible release uses numeric order'
    Assert-Throws { Select-FlutterRelease $catalog $requirements { param($Version,$Required) $false } } 'matches the locked SDK package pins' 'no matching SDK fails rather than upgrading packages'
    Assert-True ($requirements.LockedPackages.SdkPackages.Count -eq 2 -and $requirements.LockedPackages.Versions['matcher'] -eq '0.12.18') 'dynamic extraction of SDK package names and locked package versions'
    $sdkFixture = Join-Path $fixture 'sdk-pin-fixture'
    Write-Fixture $sdkFixture 'packages\flutter\pubspec.yaml' @'
name: flutter
dependencies:
  example: "2.1.0" # Exact runtime dependency.
dev_dependencies:
  matcher: 99.0.0
'@
    Write-Fixture $sdkFixture 'packages\flutter_test\pubspec.yaml' @'
name: flutter_test
dependencies:
  flutter:
    sdk: flutter
  matcher: 0.12.20
'@
    Assert-True (-not (Test-FlutterSdkPins $requirements -Root $sdkFixture)) 'cached SDK satisfying minimums but with conflicting pins rejected'
    Write-Fixture $sdkFixture 'packages\flutter_test\pubspec.yaml' @'
name: flutter_test
dependencies:
  flutter:
    sdk: flutter
  matcher: 0.12.18
  example: any
'@
    Assert-True (Test-FlutterSdkPins $requirements -Root $sdkFixture) 'matching runtime exact pins accepted; SDK dev dependencies ignored'
    $missing = @(Get-SdkPinConflicts "name: flutter_test`ndependencies:`n  absent_package: 1.0.0" 'flutter_test' $requirements.LockedPackages)
    Assert-True ($missing.Count -eq 1 -and $missing[0] -match 'absent from pubspec.lock') 'new exact SDK dependency absent from lockfile rejected'
    Assert-Throws { Get-SdkPinConflicts 'name: incorrect' 'flutter_test' $requirements.LockedPackages } 'manifest identity' 'unexpected manifest rejected'
    $requirements.Pin = '3.38.4'
    Assert-True ((Select-FlutterRelease $catalog $requirements).Version -eq '3.38.4') 'exact pin and legacy archive without architecture metadata'
    $requirements.Pin = '3.99.9'
    Assert-Throws { Select-FlutterRelease $catalog $requirements } 'No official stable x64 Flutter archive' 'missing Dart metadata cannot satisfy exact pin'
    $requirements.Pin = ''
    $duplicate = $catalog.releases[10] | ConvertTo-Json | ConvertFrom-Json
    $duplicate.sha256 = 'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee'
    $catalog.releases += $duplicate
    Assert-Throws { Select-FlutterRelease $catalog $requirements } 'Conflicting Flutter archive' 'conflicting digest rejected'
    $duplicate.sha256 = $release.SHA256
    $duplicate.dart_sdk_version = '3.10.5'
    Assert-Throws { Select-FlutterRelease $catalog $requirements } 'Conflicting Flutter archive' 'conflicting Dart metadata rejected'
    $invalidCatalog = '{"base_url":"https://storage.googleapis.com/flutter_infra_release/releases"}' | ConvertFrom-Json
    Assert-Throws { Select-FlutterRelease $invalidCatalog $requirements } 'Missing or invalid Flutter release catalog entries' 'missing catalog collection rejected explicitly'
    Assert-Throws { Read-SdkRange '^3.8.0' 'fixture' } 'Unsupported SDK constraint' 'unsupported range fails closed'
    Assert-Throws { Get-UniqueValue "version=1`nversion=2" '(?m)^version=(?<value>\d+)$' 'fixture version' } 'ambiguous' 'conflicting requirements rejected'
    $FlutterVersion = '3.38.3'
    Assert-Throws { Read-RepositoryRequirements $source } 'conflicts' 'explicit pin below upstream minimum rejected'
    $FlutterVersion = ''
    Assert-True (Test-Source $source) 'source detection'
    Assert-True ((Find-SourceRoot (Join-Path $source 'packaging\windows')) -eq $source) 'nested in-tree script detection'
    Write-Fixture $source 'lib\local_change.dart' '// local edit'
    Write-Fixture $source 'build\stale.exe' 'stale'
    Write-Fixture $source 'windows\flutter\ephemeral\stale.txt' 'stale'
    Write-Fixture $source '.git\HEAD' 'ref: refs/heads/main'
    $snapshot = Join-Path $fixture 'snapshot'
    New-SourceSnapshot $source $snapshot
    Assert-True ((Test-Path -LiteralPath (Join-Path $snapshot 'lib\local_change.dart')) -and -not (Test-Path -LiteralPath (Join-Path $snapshot 'build')) -and -not (Test-Path -LiteralPath (Join-Path $snapshot '.git')) -and -not (Test-Path -LiteralPath (Join-Path $snapshot 'windows\flutter\ephemeral'))) 'snapshot preserves local files and excludes stale generated files'
    Write-Fixture $snapshot 'lib\local_change.dart' '// generated edit'
    Assert-True ((Get-Content -LiteralPath (Join-Path $source 'lib\local_change.dart') -Raw) -eq '// local edit') 'snapshot mutation leaves original source unchanged'
    $flutterRoot = Join-Path $fixture 'flutter'
    Write-Fixture $flutterRoot 'packages\flutter_tools\lib\src\windows\visual_studio.dart' @'
static const _minimumSupportedVersion = 16;
static const _requiredWorkloads = <String>[
  'Microsoft.VisualStudio.Workload.NativeDesktop',
  'Microsoft.VisualStudio.Workload.VCTools',
];
Map<String, String> _requiredComponents() {
  return <String, String>{
    'Microsoft.VisualStudio.Component.VC.Tools.x86.x64': 'MSVC',
    'Microsoft.VisualStudio.Component.VC.CMake.Project': 'CMake',
  };
}
return switch (major) {
  18 => 'Visual Studio 18 2026',
  17 => 'Visual Studio 17 2022',
  _ => 'Visual Studio 16 2019',
};
'@
    Read-FlutterVisualStudioRequirements $flutterRoot
    Assert-True ($script:VsMinimum -eq 17 -and $script:FlutterVsMinimum -eq 16 -and $script:VsGenerators[18] -eq 'Visual Studio 18 2026') 'Flutter VS requirements and generator mapping'
    # Replace only the inventory probes; exercise selection policy without VS.
    $script:FakeA = Join-Path $fixture 'Stable'
    $script:FakeB = Join-Path $fixture 'Preview'
    $script:FakeScoreA = 1; $script:FakeScoreB = 0
    function Get-VisualStudioRoots([switch] $IncludePrerelease, [switch] $IncludeIncomplete, [string[]] $Requires = @()) {
        $script:FakeA
        if ($IncludePrerelease) { $script:FakeB }
    }
    function Get-VsCandidate([string] $Root, $Requirements, [string[]] $Stable, [string[]] $Normal) {
        $score = if ($Root -eq $script:FakeA) { $script:FakeScoreA } else { $script:FakeScoreB }
        $missing = @(); if ($score) { $missing = @('fixture.component') }
        return [pscustomobject]@{ Root=$Root; Stable=($Root -eq $script:FakeA); Normal=$true; Supported=$true; Score=$score; Version=[version]'17.0'; Toolset='fixture'; Missing=$missing }
    }
    function Get-FlutterSelectedVisualStudio { if ($script:FakeScoreA -eq 0) { $script:FakeA } else { $script:FakeB } }
    Assert-True ((Get-ExistingVisualStudio $requirements).Root -eq $script:FakeB) 'complete preview reused rather than modifying incomplete stable'
    $script:FakeScoreA = 0
    Assert-True ((Get-ExistingVisualStudio $requirements).Root -eq $script:FakeA) 'complete stable matching Flutter preferred'
    $VisualStudioPath = $script:FakeB
    Assert-True ((Get-ExistingVisualStudio $requirements).Root -eq $script:FakeB) 'explicit registered instance respected'
    $VisualStudioPath = Join-Path $fixture 'Unknown'
    Assert-Throws { Get-ExistingVisualStudio $requirements } 'unregistered' 'unregistered explicit instance rejected'
    $VisualStudioPath = ''; $script:FakeScoreA = 2; $script:FakeScoreB = 1
    Assert-True ((Get-ExistingVisualStudio $requirements).Root -eq $script:FakeA) 'incomplete preview not modified without authorization'
    function Get-CompleteSdk { [pscustomobject]@{ Root='fixture'; Version='10.0.1.0' } }
    function Run-VsInstaller { throw 'Unexpected installer invocation' }
    $NoInstall = $true
    Assert-Throws { Ensure-ArchitectureDependencies $script:FakeA $requirements } 'changes disabled' 'NoInstall prevents Visual Studio mutation'
    $NoInstall = $false; $NoVisualStudioChanges = $true
    Assert-Throws { Ensure-ArchitectureDependencies $script:FakeA $requirements } 'changes disabled' 'NoVisualStudioChanges prevents Visual Studio mutation'
    # Junction target is an operation-owned sibling, not a real Pub cache.
    $owned = Join-Path $fixture 'owned'; $external = Join-Path $fixture 'external'
    Ensure-Directory $owned; Ensure-Directory $external
    Write-Fixture $external 'sentinel.txt' 'preserve'
    New-Item -ItemType Junction -Path (Join-Path $owned 'plugin-cache-link') -Target $external | Out-Null
    Remove-OwnedTree $owned
    Assert-True ((Test-Path -LiteralPath (Join-Path $external 'sentinel.txt')) -and -not (Test-Path -LiteralPath $owned)) 'cleanup does not traverse Pub-cache junctions'
    Write-Host 'All isolated fixtures passed.' -ForegroundColor Green
} finally { if (Test-Path -LiteralPath $fixture) { Remove-OwnedTree $fixture } }
