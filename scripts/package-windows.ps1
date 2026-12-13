# Builds the portable Windows zip for a release (decision D-25):
#   duo-builds/<version>/duo-<version>-windows-x64.zip
# Run from the repository root: pwsh scripts/package-windows.ps1 [-Force]
# A zip that exists already, such as a published one, is kept unless -Force.
param([switch]$Force)
$ErrorActionPreference = 'Stop'

$version = (Select-String -Path pubspec.yaml -Pattern '^version:\s*([^+\s]+)').Matches[0].Groups[1].Value
$zip = "duo-builds/$version/duo-$version-windows-x64.zip"
if ((Test-Path $zip) -and -not $Force) { throw "$zip exists; bump the version in pubspec.yaml or pass -Force" }
flutter build windows --release
if ($LASTEXITCODE -ne 0) { throw 'flutter build windows failed' }

$stage = Join-Path ([IO.Path]::GetTempPath()) "duo-package-$version"
Remove-Item $stage -Recurse -Force -ErrorAction SilentlyContinue
$app = New-Item -ItemType Directory -Force (Join-Path $stage 'Duo')
Copy-Item build/windows/x64/runner/Release/* $app -Recurse
Copy-Item LICENSE, NOTICE $app
# The marker makes the copy keep its data next to duo.exe.
Copy-Item windows/portable.txt $app

New-Item -ItemType Directory -Force "duo-builds/$version" | Out-Null
Remove-Item $zip -ErrorAction SilentlyContinue
Compress-Archive -Path $app -DestinationPath $zip
Remove-Item $stage -Recurse -Force
Write-Output $zip
