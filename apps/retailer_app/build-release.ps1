# Builds the customer app release APKs (one per phone CPU type) with Dart
# code obfuscation. Usage, from Command Prompt:
#   powershell -ExecutionPolicy Bypass -File apps\retailer_app\build-release.ps1
# Output: build\app\outputs\flutter-apk\app-arm64-v8a-release.apk (real phones).
# Keep build\symbols\ safe: it is needed to read crash stack traces.
$ErrorActionPreference = 'Stop'
$repoRoot = Resolve-Path (Join-Path $PSScriptRoot '..\..')
$envFile = Join-Path $repoRoot 'env\development.json'
if (-not (Test-Path $envFile)) {
    Write-Host "Missing $envFile" -ForegroundColor Red
    exit 1
}
if (-not (Test-Path (Join-Path $PSScriptRoot 'android\key.properties'))) {
    Write-Host "WARNING: android\key.properties not found, so the APK will be signed with the DEBUG key (fine for testing, not for Play Store)." -ForegroundColor Yellow
}
Push-Location $PSScriptRoot
try {
    & flutter build apk --release --split-per-abi --obfuscate --split-debug-info=build\symbols "--dart-define-from-file=$envFile" @args
} finally {
    Pop-Location
}
