if (-not ($env:OS -eq 'Windows_NT')) { Write-Host 'non-windows: skip'; exit 0 }
& (Join-Path $PSScriptRoot 'tests/test_installer.ps1')
exit $LASTEXITCODE
