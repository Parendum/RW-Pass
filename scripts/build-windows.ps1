$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
$env:CARGO_TARGET_DIR = Join-Path $Root 'core/target'
cargo build --manifest-path "$Root/core/Cargo.toml" --release
if ($LASTEXITCODE) { exit $LASTEXITCODE }
cargo build --manifest-path "$Root/mcp/Cargo.toml" --locked --release --target-dir "$Root/mcp/target"
if ($LASTEXITCODE) { exit $LASTEXITCODE }
Push-Location "$Root/app"
try {
  flutter pub get
  if ($LASTEXITCODE) { exit $LASTEXITCODE }
  flutter build windows @args
  if ($LASTEXITCODE) { exit $LASTEXITCODE }
} finally { Pop-Location }
