param(
    [string]$Configuration = "Release",
    [string]$Runtime = "win-x64"
)

$ErrorActionPreference = "Stop"
$WinDir = Split-Path -Parent $PSScriptRoot
$RootDir = Split-Path -Parent (Split-Path -Parent $WinDir)
$Flavor = if ($null -eq $env:TALLY_BUILD_FLAVOR) { "opensource" } else { $env:TALLY_BUILD_FLAVOR }
if ($Flavor -cnotin @("opensource", "dev", "official")) { throw "Invalid TALLY_BUILD_FLAVOR" }
$env:TALLY_BUILD_FLAVOR = $Flavor
python "$RootDir\scripts\sync_endpoints.py" --validate-build
if ($LASTEXITCODE -ne 0) { throw "Meeting build configuration failed" }

Write-Host "==> 1. Verifying 10-language catalogs..."
python "$RootDir\scripts\sync_i18n.py" --check
if ($LASTEXITCODE -ne 0) { throw "sync_i18n.py failed with exit code $LASTEXITCODE" }

Write-Host "==> 2. Publishing Tally Meeting WPF app ($Runtime, zero openuu/Node Pi)..."
$OutputName = if ($Flavor -eq "official") { "publish-meeting-$Runtime" } else { "publish-meeting-$Flavor-$Runtime" }
$PublishDir = Join-Path $WinDir "build\$OutputName"
dotnet publish (Join-Path $WinDir "TallyMeeting.csproj") -c $Configuration -r $Runtime --self-contained true -o $PublishDir
if ($LASTEXITCODE -ne 0) { throw "dotnet publish TallyMeeting failed with exit code $LASTEXITCODE" }
python "$RootDir\scripts\package_licenses.py" --output $PublishDir
if ($LASTEXITCODE -ne 0) { throw "License packaging failed" }

Write-Host "==> 3. Emitting minimal Tally Cloud endpoint bundle..."
python "$RootDir\scripts\sync_endpoints.py" --emit-meeting-bundle (Join-Path $PublishDir "network")
if ($LASTEXITCODE -ne 0) { throw "sync_endpoints.py --emit-meeting-bundle failed with exit code $LASTEXITCODE" }

foreach ($required in @("TallyMeeting.exe", "network\cloud_endpoints.json")) {
    $path = Join-Path $PublishDir $required
    if (-not (Test-Path $path)) {
        throw "Required component missing from Tally Meeting publish output: $path"
    }
}
if ($Flavor -ne "opensource" -and -not [string]::IsNullOrWhiteSpace($env:TALLY_CUSTOM_CA_PEM)) {
    $caOut = Join-Path $PublishDir "network\custom-ca.pem"
    if (-not (Test-Path $caOut)) {
        throw "Expected custom CA PEM missing from Tally Meeting publish output: $caOut"
    }
}
foreach ($forbidden in @("dingpin_transport.dll", "dingpin_win_media.dll", "tally-hook.exe", "Pi\node.exe")) {
    $path = Join-Path $PublishDir $forbidden
    if (Test-Path $path) {
        throw "Forbidden component leaked into Tally Meeting publish output: $path"
    }
}

Write-Host "==> Done: $PublishDir"
