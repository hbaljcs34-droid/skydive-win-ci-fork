param(
  [switch]$Rollback,
  [string]$Dst = 'C:\Users\hbalj\skydive',
  [int]$Port = 8900,
  [string]$ExpectedSha = '',
  [string]$ExpectedBuild = '',
  [string]$PythonExe = '',
  [int]$ProbeSeconds = 20
)
$ErrorActionPreference = 'Stop'
$log = Join-Path $Dst 'install_p0_1.log'
$attendu = $ExpectedSha
if (-not $attendu) { $attendu = '5d171f6011d6a18e467351a3ac852fd2042ed01ec1b3292e539feced7f9ae4e9' }
$build = $ExpectedBuild
if (-not $build) { $build = 'p0.1-2026-12-23' }

function Log($m) {
  $l = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + ' ' + $m
  try { Add-Content -Path $log -Value $l -Encoding UTF8 } catch { }
  Write-Host $m
}

function Get-Pids {
  @(Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue |
    Select-Object -ExpandProperty OwningProcess -Unique | Where-Object { $_ -gt 0 })
}

function Get-ProcInfo([int]$ProcId) {
  try {
    $c = Get-CimInstance Win32_Process -Filter "ProcessId=$ProcId" -ErrorAction Stop
  } catch { return $null }
  if (-not $c) { return $null }
  return [pscustomobject]@{ Pid = $ProcId; Exe = $c.ExecutablePath; Cmd = $c.CommandLine }
}

function Test-SkydiveIdentity([int]$ProcId) {
  $p = Get-ProcInfo $ProcId
  if (-not $p -or -not $p.Exe -or -not $p.Cmd) { return $false }
  $exeName = [IO.Path]::GetFileName($p.Exe).ToLowerInvariant()
  if ($exeName -ne 'python.exe' -and $exeName -ne 'pythonw.exe') { return $false }
  $cmd = $p.Cmd
  if ($cmd -notmatch '(?i)(^|[\s"])server\.py(["\s]|$)') { return $false }
  $m = [regex]::Match($cmd, '(?i)"?([A-Za-z]:\\[^"\s]*\\server\.py)"?')
  if ($m.Success) {
    try {
      $full = [IO.Path]::GetFullPath($m.Groups[1].Value).ToLowerInvariant()
      $att = [IO.Path]::GetFullPath((Join-Path $Dst 'server.py')).ToLowerInvariant()
      if ($full -ne $att) { return $false }
    } catch { return $false }
  }
  try {
    $r = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:$Port/" -TimeoutSec 3
    if ($r.Content -notmatch '(?i)skydive') { return $false }
  } catch { return $false }
  return $true
}

function Assert-SkydiveListeners {
  foreach ($x in (Get-Pids)) {
    if (-not (Test-SkydiveIdentity $x)) {
      $i = Get-ProcInfo $x
      $exe = '?'; $cmd = '?'
      if ($i) { if ($i.Exe) { $exe = $i.Exe }; if ($i.Cmd) { $cmd = $i.Cmd } }
      Log ("ARRET: PID $x sur le port $Port non identifie comme SKYDINE (exe=$exe cmd=$cmd) - aucun processus tue, installation interrompue")
      return $false
    }
  }
  return $true
}

function Stop-Skydive {
  if (-not (Assert-SkydiveListeners)) { return $false }
  $p = Get-Pids
  foreach ($x in $p) { Stop-Process -Id $x -Force -ErrorAction SilentlyContinue }
  Start-Sleep -Seconds 2
  Log ("arret pids ${Port}: " + ($p -join ','))
  return $true
}

function Resolve-Python {
  if ($PythonExe) {
    if (Test-Path $PythonExe) { return $PythonExe }
    throw "PythonExe introuvable: $PythonExe"
  }
  $py = 'C:\Users\hbalj\audiosep\Scripts\pythonw.exe'
  if (Test-Path $py) { return $py }
  $c = Get-Command pythonw.exe -ErrorAction SilentlyContinue
  if ($c) { return $c.Source }
  $c2 = Get-Command python.exe -ErrorAction SilentlyContinue
  if ($c2) {
    $w = Join-Path (Split-Path $c2.Source) 'pythonw.exe'
    if (Test-Path $w) { return $w }
    return $c2.Source
  }
  return 'pythonw'
}

function Start-Skydive {
  $py = Resolve-Python
  $so = Join-Path $env:TEMP 'skydive_server_out.log'
  $se = Join-Path $env:TEMP 'skydive_server_err.log'
  Start-Process -FilePath $py -ArgumentList 'server.py' -WorkingDirectory $Dst -RedirectStandardOutput $so -RedirectStandardError $se | Out-Null
}

function Probe-Version {
  $limit = [Math]::Max(1, $ProbeSeconds)
  for ($i = 0; $i -lt $limit; $i++) {
    try {
      $r = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:$Port/version" -TimeoutSec 2
      if ($r.StatusCode -eq 200) { return ($r.Content | ConvertFrom-Json) }
    } catch { }
    Start-Sleep -Seconds 1
  }
  return $null
}

Log ("=== P0.1 installeur : debut (rollback=" + $Rollback + ") ===")
if (-not (Test-Path $Dst)) { Log "dossier cible absent: $Dst"; exit 1 }
$srv = Join-Path $Dst 'server.py'

if ($Rollback) {
  $bak = Get-ChildItem (Join-Path $Dst 'server.py.bak_p0_1_*') -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1
  if (-not $bak) { Log 'aucune sauvegarde server.py.bak_p0_1_* a restaurer'; exit 1 }
  if (-not (Stop-Skydive)) { exit 1 }
  Copy-Item -Path $bak.FullName -Destination $srv -Force
  Start-Skydive
  Start-Sleep -Seconds 5
  Log ("rollback local vers " + $bak.Name + " ; port $Port pids=" + ((Get-Pids) -join ','))
  try {
    $r0 = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:$Port/" -TimeoutSec 3
    Log ("page locale HTTP " + $r0.StatusCode)
  } catch { Log 'page locale ne repond pas' }
  exit 0
}

# Preflight : si un processus du port ne peut pas etre identifie, on s'arrete
# AVANT toute modification (sauvegarde, quarantaine, copie, arret).
if (-not (Assert-SkydiveListeners)) { exit 1 }

$es = Get-Content (Join-Path $Dst 'escalade.txt') -Encoding UTF8
$base = $es[0].Trim(); $tok = $es[1].Trim()
if (-not $base -or -not $tok) { Log 'escalade.txt incomplet : rien fait'; exit 1 }

$new = Join-Path $env:TEMP ('server_p0_1_' + [Guid]::NewGuid().ToString('N') + '.py')
try {
  Invoke-WebRequest -UseBasicParsing -Uri "$base/skydive/file?name=server.py" -Headers @{ 'X-Auth' = $tok } -OutFile $new -TimeoutSec 30
} catch {
  Log ("ECHEC telechargement : " + $_.Exception.Message + " - rien modifie, ancien serveur intact")
  if (Test-Path $new) { Remove-Item $new -Force -ErrorAction SilentlyContinue }
  exit 1
}
if (-not (Test-Path $new) -or (Get-Item $new).Length -eq 0) {
  Log 'ECHEC telechargement : fichier absent ou vide - rien modifie'
  if (Test-Path $new) { Remove-Item $new -Force -ErrorAction SilentlyContinue }
  exit 1
}
$h = (Get-FileHash -Algorithm SHA256 -Path $new).Hash.ToLower()
if ($h -ne $attendu.ToLower()) {
  Log "ECHEC hash telecharge $h != $attendu : rien modifie, ancien serveur intact"
  Remove-Item $new -Force -ErrorAction SilentlyContinue
  exit 1
}
Log "telechargement verifie sha256=$h"

$bak = Join-Path $Dst ('server.py.bak_p0_1_' + (Get-Date).ToString('yyyyMMdd-HHmmss'))
Copy-Item -Path $srv -Destination $bak -Force
Log ("sauvegarde " + $bak)

$q = Join-Path $Dst '_p0_1_quarantaine'
foreach ($n in @('server_v2.py', 'server_v2.py.new', 'server_v2.py.old')) {
  $p = Join-Path $Dst $n
  if (Test-Path $p) {
    try {
      New-Item -ItemType Directory -Force -Path $q | Out-Null
      Move-Item -Path $p -Destination (Join-Path $q ($n + '.' + (Get-Date).ToString('yyyyMMdd-HHmmss'))) -Force
      Log ("quarantaine " + $n)
    } catch { Log ("quarantaine impossible pour $n : " + $_.Exception.Message) }
  }
}

if (-not (Stop-Skydive)) { exit 1 }
Copy-Item -Path $new -Destination $srv -Force
$h2 = (Get-FileHash -Algorithm SHA256 -Path $srv).Hash.ToLower()
if ($h2 -ne $attendu.ToLower()) {
  Log "ECHEC copie ($h2) : restauration"
  Copy-Item -Path $bak -Destination $srv -Force
  Start-Skydive
  exit 1
}
Start-Skydive

$v = Probe-Version
if ($v -and $v.build -eq $build -and $v.sha16 -eq $attendu.Substring(0, 16)) {
  Log ("OK build=" + $v.build + " sha16=" + $v.sha16 + " pids$Port=" + ((Get-Pids) -join ',') +
       " agent.source=" + $v.agent.source + " len=" + $v.agent.len)
  exit 0
}

Log 'ECHEC sonde /version : ROLLBACK LOCAL AUTOMATIQUE'
if (-not (Stop-Skydive)) { exit 1 }
Copy-Item -Path $bak -Destination $srv -Force
Start-Skydive
Start-Sleep -Seconds 5
try {
  $r1 = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:$Port/" -TimeoutSec 3
  Log ("ancien serveur relance, page HTTP " + $r1.StatusCode)
} catch { Log 'ancien serveur relance mais page muette' }
exit 1
