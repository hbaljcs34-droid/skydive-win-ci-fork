function Get-NetTCPConnection {
  [CmdletBinding()]
  param([int]$LocalPort, [string]$State)
  $helper = Join-Path $PSScriptRoot 'linux_proc.py'
  $out = & python3 $helper listen $LocalPort 2>$null
  foreach ($line in $out) {
    if ($line -match '^\d+$') {
      [pscustomobject]@{ OwningProcess = [int]$line; LocalPort = $LocalPort; State = 'Listen' }
    }
  }
}

function Get-CimInstance {
  [CmdletBinding()]
  param([string]$ClassName, [string]$Filter)
  if ($ClassName -ne 'Win32_Process' -or -not ($Filter -match 'ProcessId=(\d+)')) { return $null }
  $procId = [int]$Matches[1]
  $helper = Join-Path $PSScriptRoot 'linux_proc.py'
  $lines = @(& python3 $helper info $procId 2>$null)
  if ($lines.Count -lt 2 -or -not $lines[0]) { return $null }
  [pscustomobject]@{ ProcessId = $procId; ExecutablePath = $lines[0]; CommandLine = $lines[1] }
}
