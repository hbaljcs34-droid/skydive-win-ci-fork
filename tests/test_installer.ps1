$ErrorActionPreference = 'Stop'
if (-not (Get-Command Get-NetTCPConnection -ErrorAction SilentlyContinue)) {
  . (Join-Path $PSScriptRoot 'linux_shims.ps1')
}
if (-not $env:TEMP) { $env:TEMP = [IO.Path]::GetTempPath() }
$root = Split-Path -Parent $PSScriptRoot
$installer = Join-Path $root 'installer_p0_1.ps1'
$py = $null
$c = Get-Command python -ErrorAction SilentlyContinue
if ($c) { $py = $c.Source } else { $py = (Get-Command python3 -ErrorAction Stop).Source }
$pyDir = Split-Path $py
$pyw = Join-Path $pyDir 'pythonw.exe'
if (-not (Test-Path $pyw)) { $pyw = $py }
$psHost = (Get-Process -Id $PID).Path
$relayPort = 18900
$results = New-Object System.Collections.ArrayList

function Check($name, $cond) {
  if ($cond) { [void]$results.Add($true); Write-Host "PASS $name" }
  else { [void]$results.Add($false); Write-Host "FAIL $name" }
}

function Invoke-Installer([string[]]$InstArgs) {
  if ($IsLinux) {
    $argStr = ($InstArgs | ForEach-Object {
      if ($_ -match '^-') { $_ } else { "'" + ($_ -replace "'", "''") + "'" }
    }) -join ' '
    $w = Join-Path $env:TEMP ('wrap_' + [Guid]::NewGuid().ToString('N') + '.ps1')
    $shim = Join-Path $PSScriptRoot 'linux_shims.ps1'
    Set-Content -Path $w -Value (". '$shim'`n& '$installer' $argStr`nexit `$LASTEXITCODE") -Encoding UTF8
    $all = @('-NoProfile', '-File', $w)
    $oldEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $out = & $psHost @all 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $oldEap
    return [pscustomobject]@{ Code = $code; Out = $out }
  }
  $outFile = Join-Path $env:TEMP ('inst_' + [Guid]::NewGuid().ToString('N') + '.out')
  $errFile = $outFile + '.err'
  $all = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $installer) + $InstArgs
  $p = Start-Process -FilePath $psHost -ArgumentList $all -PassThru -RedirectStandardOutput $outFile -RedirectStandardError $errFile -WindowStyle Hidden
  try { $null = $p.Handle } catch { }
  $done = $p.WaitForExit(60000)
  if ($done) {
    $p.WaitForExit()
    $code = $p.ExitCode
    if ($null -eq $code) { $code = -1 }
  } else { try { $p.Kill() } catch { }; $code = 124 }
  $out = ''
  if (Test-Path $outFile) { $out += (Get-Content $outFile -Raw) }
  if (Test-Path $errFile) { $out += "`n" + (Get-Content $errFile -Raw) }
  return [pscustomobject]@{ Code = $code; Out = $out }
}

function New-Fixture($build, $port, $mode, $out) {
  & $py (Join-Path $PSScriptRoot 'make_fixture.py') --build $build --port $port --mode $mode --out $out | Out-Null
  if ($LASTEXITCODE -ne 0) { throw "make_fixture a echoue" }
}

function Get-Hash($path) {
  return (Get-FileHash -Algorithm SHA256 -Path $path).Hash.ToLower()
}

function Get-Pids($port) {
  return @(Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue |
    Select-Object -ExpandProperty OwningProcess -Unique | Where-Object { $_ -gt 0 })
}

function Stop-Port($port) {
  foreach ($x in (Get-Pids $port)) { Stop-Process -Id $x -Force -ErrorAction SilentlyContinue }
  Start-Sleep -Milliseconds 500
}

function Get-Version($port) {
  for ($i = 0; $i -lt 20; $i++) {
    try {
      $r = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:$port/version" -TimeoutSec 2
      if ($r.StatusCode -eq 200) { return ($r.Content | ConvertFrom-Json) }
    } catch { }
    Start-Sleep -Milliseconds 300
  }
  return $null
}

function Start-Fixture($dst, $port) {
  $p = Start-Process -FilePath $pyw -ArgumentList 'server.py' -WorkingDirectory $dst -PassThru
  $v = Get-Version $port
  if (-not $v) { throw "fixture ne repond pas sur $port" }
  return $p
}

function New-Dst($port) {
  $d = Join-Path $env:TEMP ('p01_' + [Guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Force -Path $d | Out-Null
  $es = @("http://127.0.0.1:$relayPort", 'faketoken')
  Set-Content -Path (Join-Path $d 'escalade.txt') -Value $es -Encoding ASCII
  return $d
}

# --- relay factice ---
$relayRoot = Join-Path $PSScriptRoot 'relay_root'
New-Item -ItemType Directory -Force -Path $relayRoot | Out-Null
$env:RELAY_PORT = "$relayPort"
$relayProc = Start-Process -FilePath $py -ArgumentList (Join-Path $PSScriptRoot 'fake_relay.py') -PassThru
Start-Sleep -Seconds 1
$failFlag = Join-Path $relayRoot 'fail'

try {
  # T1 : syntaxe PowerShell (parse sans execution)
  $errs = $null
  [void][System.Management.Automation.Language.Parser]::ParseFile($installer, [ref]$null, [ref]$errs)
  Check "T1 parse PowerShell sans erreur ($($errs.Count))" ($errs.Count -eq 0)
  $rawInstaller = Get-Content $installer -Raw
  Check "T1 installeur sans jeton en dur" (-not $rawInstaller.Contains('faketoken'))

  # fixtures
  $fOld = Join-Path $env:TEMP 'fix_old.py'
  $fNew = Join-Path $env:TEMP 'fix_new.py'
  $fDie = Join-Path $env:TEMP 'fix_die.py'
  New-Fixture 'old' 18910 'ok' $fOld
  New-Fixture 'p0.1-win-test' 18910 'ok' $fNew
  New-Fixture 'die' 18910 'die' $fDie

  # T2 : erreur de telechargement (relay 500)
  $dst = New-Dst 18910
  Copy-Item $fOld (Join-Path $dst 'server.py') -Force
  $oldHash = Get-Hash (Join-Path $dst 'server.py')
  $oldProc = Start-Fixture $dst 18910
  Copy-Item $fNew (Join-Path $relayRoot 'server.py') -Force
  Set-Content -Path $failFlag -Value '1' -Encoding ASCII
  $r = Invoke-Installer @('-Dst', $dst, '-Port', '18910', '-ExpectedSha', (Get-Hash $fNew), '-ExpectedBuild', 'p0.1-win-test', '-PythonExe', $pyw, '-ProbeSeconds', '3')
  Check "T2 download error: code 1" ($r.Code -eq 1)
  Check "T2 download error: server.py intact" ((Get-Hash (Join-Path $dst 'server.py')) -eq $oldHash)
  Check "T2 download error: ancien serveur toujours vivant" ((Get-Version 18910).build -eq 'old')
  Check "T2 download error: aucun backup cree" ((Get-ChildItem (Join-Path $dst 'server.py.bak_p0_1_*') -ErrorAction SilentlyContinue).Count -eq 0)
  Remove-Item $failFlag -Force -ErrorAction SilentlyContinue
  $c = (Get-Content (Join-Path $dst 'install_p0_1.log') -Raw)
  Check "T2 download error: log ECHEC telechargement" ($c -match 'ECHEC telechargement')
  Stop-Port 18910

  # T3 : mauvais hash
  $dst = New-Dst 18910
  Copy-Item $fOld (Join-Path $dst 'server.py') -Force
  $oldHash = Get-Hash (Join-Path $dst 'server.py')
  $oldProc = Start-Fixture $dst 18910
  Copy-Item $fNew (Join-Path $relayRoot 'server.py') -Force
  $r = Invoke-Installer @('-Dst', $dst, '-Port', '18910', '-ExpectedSha', ('0' * 64), '-ExpectedBuild', 'p0.1-win-test', '-PythonExe', $pyw, '-ProbeSeconds', '3')
  Check "T3 bad hash: code 1" ($r.Code -eq 1)
  Check "T3 bad hash: server.py intact" ((Get-Hash (Join-Path $dst 'server.py')) -eq $oldHash)
  Check "T3 bad hash: ancien serveur toujours vivant" ((Get-Version 18910).build -eq 'old')
  Check "T3 bad hash: aucun backup cree" ((Get-ChildItem (Join-Path $dst 'server.py.bak_p0_1_*') -ErrorAction SilentlyContinue).Count -eq 0)
  Check "T3 bad hash: log ECHEC hash" ((Get-Content (Join-Path $dst 'install_p0_1.log') -Raw) -match 'ECHEC hash')
  Stop-Port 18910

  # T4 : processus non identifie sur le port -> aucun kill, aucune modification
  $dst = New-Dst 18910
  Copy-Item $fOld (Join-Path $dst 'server.py') -Force
  $oldHash = Get-Hash (Join-Path $dst 'server.py')
  $other = Start-Process -FilePath $py -ArgumentList @('-m', 'http.server', '18910', '--bind', '127.0.0.1') -WorkingDirectory $dst -PassThru
  Start-Sleep -Seconds 1
  Copy-Item $fNew (Join-Path $relayRoot 'server.py') -Force
  $r = Invoke-Installer @('-Dst', $dst, '-Port', '18910', '-ExpectedSha', (Get-Hash $fNew), '-ExpectedBuild', 'p0.1-win-test', '-PythonExe', $pyw, '-ProbeSeconds', '3')
  Check "T4 non identifie: code 1" ($r.Code -eq 1)
  Check "T4 non identifie: processus tiers toujours vivant" ([bool](Get-Process -Id $other.Id -ErrorAction SilentlyContinue))
  Check "T4 non identifie: server.py intact" ((Get-Hash (Join-Path $dst 'server.py')) -eq $oldHash)
  Check "T4 non identifie: log ARRET non identifie" ((Get-Content (Join-Path $dst 'install_p0_1.log') -Raw) -match 'non identifie')
  Stop-Process -Id $other.Id -Force -ErrorAction SilentlyContinue
  Stop-Port 18910

  # T5 : remplacement nominal + quarantaine + /version sans empreinte agent
  Write-Host "STEP T5 debut"
  $dst = New-Dst 18912
  New-Fixture 'old' 18912 'ok' $fOld
  New-Fixture 'p0.1-win-test' 18912 'ok' $fNew
  Copy-Item $fOld (Join-Path $dst 'server.py') -Force
  Write-Host "STEP T5 fixture old"
  $oldProc = Start-Fixture $dst 18912
  Write-Host "STEP T5 old pid=$($oldProc.Id)"
  Set-Content -Path (Join-Path $dst 'server_v2.py.old') -Value 'residu' -Encoding ASCII
  Copy-Item $fNew (Join-Path $relayRoot 'server.py') -Force
  $newHash = Get-Hash $fNew
  Write-Host "STEP T5 appel installeur"
  $r = Invoke-Installer @('-Dst', $dst, '-Port', '18912', '-ExpectedSha', $newHash, '-ExpectedBuild', 'p0.1-win-test', '-PythonExe', $pyw, '-ProbeSeconds', '8')
  Check "T5 nominal: code 0" ($r.Code -eq 0)
  Write-Host ("STEP T5 retour code=" + $r.Code)
  if ($r.Code -eq 999 -or $r.Code -eq 124) { $lg = Join-Path $dst "install_p0_1.log"; if (Test-Path $lg) { Write-Host (Get-Content $lg -Raw) } }
  $v = Get-Version 18912
  Check "T5 nominal: /version build" ($v -and $v.build -eq 'p0.1-win-test')
  Check "T5 nominal: /version sha16" ($v -and $v.sha16 -eq $newHash.Substring(0, 16))
  Check "T5 nominal: agent.source/len" ($v -and $v.agent.source -eq 'control_token.txt' -and $v.agent.len -eq 43)
  Check "T5 nominal: agent sans sha16" ($v -and -not ($v.agent.PSObject.Properties.Name -contains 'sha16'))
  Check "T5 nominal: server.py = nouveau" ((Get-Hash (Join-Path $dst 'server.py')) -eq $newHash)
  Check "T5 nominal: ancien PID mort" (-not (Get-Process -Id $oldProc.Id -ErrorAction SilentlyContinue))
  Check "T5 nominal: backup present" ((Get-ChildItem (Join-Path $dst 'server.py.bak_p0_1_*') -ErrorAction SilentlyContinue).Count -ge 1)
  Check "T5 nominal: residu en quarantaine" ((Get-ChildItem (Join-Path $dst '_p0_1_quarantaine') -ErrorAction SilentlyContinue).Count -ge 1)
  $logTxt = Get-Content (Join-Path $dst 'install_p0_1.log') -Raw
  Check "T5 nominal: log OK" ($logTxt -match 'OK build=p0.1-win-test')
  Check "T5 nominal: aucun jeton dans le log" (-not $logTxt.Contains('faketoken'))
  Stop-Port 18912

  # T6 : nouveau serveur ne demarre pas -> rollback automatique
  Write-Host "STEP T6 debut"
  $dst = New-Dst 18913
  New-Fixture 'old' 18913 'ok' $fOld
  New-Fixture 'die' 18913 'die' $fDie
  Copy-Item $fOld (Join-Path $dst 'server.py') -Force
  $oldHash = Get-Hash (Join-Path $dst 'server.py')
  $oldProc = Start-Fixture $dst 18913
  Copy-Item $fDie (Join-Path $relayRoot 'server.py') -Force
  $dieHash = Get-Hash $fDie
  $r = Invoke-Installer @('-Dst', $dst, '-Port', '18913', '-ExpectedSha', $dieHash, '-ExpectedBuild', 'die', '-PythonExe', $pyw, '-ProbeSeconds', '4')
  Check "T6 rollback auto: code 1" ($r.Code -eq 1)
  Check "T6 rollback auto: server.py = ancien" ((Get-Hash (Join-Path $dst 'server.py')) -eq $oldHash)
  $v = Get-Version 18913
  Check "T6 rollback auto: ancien serveur repond" ($v -and $v.build -eq 'old')
  Check "T6 rollback auto: log ROLLBACK LOCAL AUTOMATIQUE" ((Get-Content (Join-Path $dst 'install_p0_1.log') -Raw) -match 'ROLLBACK LOCAL AUTOMATIQUE')
  Stop-Port 18913

  # T7 : -Rollback manuel
  Write-Host "STEP T7 debut"
  $dst = New-Dst 18914
  New-Fixture 'old' 18914 'ok' $fOld
  New-Fixture 'p0.1-win-test' 18914 'ok' $fNew
  Copy-Item $fOld (Join-Path $dst 'server.py') -Force
  $oldHash = Get-Hash (Join-Path $dst 'server.py')
  Copy-Item (Join-Path $dst 'server.py') (Join-Path $dst 'server.py.bak_p0_1_20260101-000001') -Force
  $oldProc = Start-Fixture $dst 18914
  Copy-Item $fNew (Join-Path $dst 'server.py') -Force
  $r = Invoke-Installer @('-Dst', $dst, '-Port', '18914', '-Rollback', '-PythonExe', $pyw, '-ProbeSeconds', '5')
  Check "T7 -Rollback: code 0" ($r.Code -eq 0)
  Check "T7 -Rollback: server.py = sauvegarde" ((Get-Hash (Join-Path $dst 'server.py')) -eq $oldHash)
  $v = Get-Version 18914
  Check "T7 -Rollback: ancien serveur repond" ($v -and $v.build -eq 'old')
  Stop-Port 18914
}
catch {
  Write-Host ("ERREUR HARNESS: " + $_.Exception.Message + " ligne " + $_.InvocationInfo.ScriptLineNumber)
  [void]$results.Add($false)
}
finally {
  try { Stop-Process -Id $relayProc.Id -Force -ErrorAction SilentlyContinue } catch { }
  foreach ($p in 18910, 18912, 18913, 18914) { Stop-Port $p }
}

$ok = @($results | Where-Object { $_ }).Count
$tot = $results.Count
Write-Host "SUMMARY $ok/$tot"
if ($ok -ne $tot) { exit 1 }
exit 0
