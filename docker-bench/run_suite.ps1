param(
  [Parameter(Mandatory)][ValidateSet('wsl2','hyperv')][string]$Backend,
  [int]$Runs = 5,                 
  [int]$Warmup = 1,               
  [string]$OutFile = 'hasil.csv', 
  [int]$Gap = 10,                 
  [int]$CpuTime = 10, [int]$NetTime = 10, [int]$WebTime = 10,
  [int]$FioRuntime = 15, [int]$FioRamp = 3, [string]$FioSize = '2G',
  [int]$PgRuntime = 30, [int]$PgScale = 20,
  [string]$Culture = 'id-ID'      
)

$Root = 'C:\lab\docker-bench'; $BindDir = 'C:\lab\bindmount'; $Img = 'bench:1'
$Raw = "$Root\raw"; $Res = "$Root\results"
$ci  = [Globalization.CultureInfo]::GetCultureInfo($Culture)
$inv = [Globalization.CultureInfo]::InvariantCulture
$ErrorActionPreference = 'Continue'
$Mount    = @{ named = @('-v','benchvol:/data'); bind = @('-v',"${BindDir}:/data") }
$RawMount = @('-v',"${Raw}:/raw")
$Cols = 'RAM_Idle_MB','CPU_Events_per_s','MEM_Triad_MBps','NET_Gbps','WEB_Req_per_s',
        'DISK_named_SeqW_MiBps','DISK_named_RandR_IOPS','DISK_named_RandW_IOPS',
        'DISK_bind_SeqW_MiBps','DISK_bind_RandR_IOPS','DISK_bind_RandW_IOPS','DB_TPS'

function Dk { & docker @args 2>$null }
function Last($o) { $o | Where-Object { "$_".Trim() } | Select-Object -Last 1 }
function N($v) {                        
  if ($null -eq $v -or "$v" -eq '') { return '' }
  $d = 0.0
  if ($v -is [string]) {
    if (-not [double]::TryParse($v, [Globalization.NumberStyles]::Float, $inv, [ref]$d)) { return '' }
  } else { $d = [double]$v }
  return $d.ToString('0.######', $ci)
}
function Get-VmRamMB {
  if ($Backend -eq 'hyperv') {          
    $vm = Get-VM -Name 'DockerDesktopVM' -ErrorAction SilentlyContinue
    if (-not $vm) { return $null }
    return [math]::Round($vm.MemoryAssigned / 1MB, 1)
  }
  $p = Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match '^(vmmem|vmmemWSL)$' }
  $s = ($p | Measure-Object -Property WorkingSet64 -Sum).Sum
  if (-not $s) { return $null }
  [math]::Round($s / 1MB, 1)             
}

# ---------------- verifikasi sebelum mulai ----------------
foreach ($d in $Raw, $Res) { New-Item -ItemType Directory -Force -Path $d | Out-Null }
$info = (Dk info --format '{{.NCPU}};{{.MemTotal}}') -split ';'
$ncpu = [int]$info[0]; $mem = [double]$info[1]
if ($ncpu -ne 4 -or $mem -lt 5.5e9 -or $mem -gt 6.6e9) {
  throw "Resource tidak sesuai (NCPU=$ncpu, MemTotal=$mem). Perbaiki .wslconfig / Settings > Resources."
}
$hv = $false
try { $hv = [bool](Get-VM -Name 'DockerDesktopVM' -ErrorAction Stop | Where-Object State -eq 'Running') } catch {}
if ($Backend -eq 'hyperv' -and -not $hv) { throw 'Backend aktif bukan Hyper-V (VM DockerDesktopVM tidak berjalan).' }
if ($Backend -eq 'wsl2'   -and $hv)     { throw 'Backend aktif adalah Hyper-V, padahal parameter -Backend wsl2.' }
if (-not (Dk image ls -q $Img)) { throw "Image $Img tidak ada. Jalankan prepare.ps1." }
if ("$(Last (Dk run --rm $Img grep -c 'versi sederhana' /opt/bench.sh))" -ne '1') {
  throw "Image $Img masih berisi bench.sh LAMA di backend ini. Hapus (docker rmi -f $Img), lalu jalankan prepare.ps1 lagi."
}

# catat lingkungan
$os = Get-CimInstance Win32_OperatingSystem
@("Tanggal: $(Get-Date -Format s)", "Backend: $Backend", "Windows: $($os.Caption) $($os.Version)",
  "Docker Server: $(Dk version --format '{{.Server.Version}}')", "NCPU;MemTotal: $($info -join ';')",
  "Kernel VM: $(Dk run --rm alpine:3.20 uname -r)") | Set-Content "$Res\env_$Backend.txt"

# ---------------- daftar run ----------------
$runList = @(); if ($Warmup -gt 0) { $runList += (1 - $Warmup)..0 }
$runList += 1..$Runs
$groups = 'cpu','mem','net','web','disk_named','disk_bind','db_named'   # urutan tetap, sama untuk kedua backend
$file = "$Res\$OutFile"

try {
foreach ($run in $runList) {
  Write-Host "=== $Backend | run $run | $(Get-Date -Format HH:mm:ss) ===" -ForegroundColor Cyan
  $R = @{}
  $R['RAM_Idle_MB'] = Get-VmRamMB

  foreach ($g in $groups) {
    $tag = "${Backend}_r${run}_$g"
    switch -Wildcard ($g) {

      'cpu' {
        $v = Last (Dk run --rm @RawMount -e "TAG=$tag" -e "CPU_TIME=$CpuTime" $Img /opt/bench.sh cpu)
        if ($v -and $v -notmatch 'ERR') { $R['CPU_Events_per_s'] = $v } else { Write-Warning "cpu gagal: $v" }
      }

      'mem' {
        $v = Last (Dk run --rm @RawMount -e "TAG=$tag" $Img /opt/bench.sh mem)
        if ($v -and $v -notmatch 'ERR') { $R['MEM_Triad_MBps'] = $v } else { Write-Warning "mem gagal: $v" }
      }

      'net' {                            # iperf3 antar-container (jaringan bridge)
        Dk rm -f ipsrv | Out-Null
        Dk run -d --rm --name ipsrv --network benchnet $Img iperf3 -s | Out-Null
        Start-Sleep -Seconds 2
        $o = Dk run --rm --network benchnet $Img iperf3 -c ipsrv -O 3 -t $NetTime -J
        Dk rm -f ipsrv | Out-Null
        Set-Content "$Raw\$tag.json" ($o -join "`n")
        try {
          $j = ($o -join "`n") | ConvertFrom-Json
          if ($j.end.sum_received) { $R['NET_Gbps'] = $j.end.sum_received.bits_per_second / 1e9 }
          else { Write-Warning 'iperf3 gagal' }
        } catch { Write-Warning 'iperf3: JSON tidak terbaca' }
      }

      'web' {                            # wrk -> Nginx di jaringan bridge
        Dk rm -f web | Out-Null
        Dk run -d --rm --name web --network benchnet $Img nginx -g 'daemon off;' | Out-Null
        Start-Sleep -Seconds 3
        $txt = (Dk run --rm --network benchnet $Img wrk -t4 -c64 -d "$($WebTime)s" http://web/) -join "`n"
        Dk rm -f web | Out-Null
        Set-Content "$Raw\$tag.txt" $txt
        if ($txt -match 'Requests/sec:\s+([\d\.]+)') { $R['WEB_Req_per_s'] = $Matches[1] } else { Write-Warning 'wrk gagal' }
      }

      'disk_*' {
        $s = $g -replace '^disk_', ''; $mnt = $Mount[$s]
        $v = (Last (Dk run --rm @mnt @RawMount -e "TAG=$tag" -e "FIO_RUNTIME=$FioRuntime" -e "FIO_RAMP=$FioRamp" -e "FIO_SIZE=$FioSize" $Img /opt/bench.sh disk)) -split ','
        if ($v.Count -eq 3 -and $v[0] -notmatch 'ERR') {
          $R["DISK_${s}_SeqW_MiBps"] = $v[0]; $R["DISK_${s}_RandR_IOPS"] = $v[1]; $R["DISK_${s}_RandW_IOPS"] = $v[2]
        } else { Write-Warning "disk $s gagal: $($v -join ',')" }
      }

      'db_*' {
        $s = $g -replace '^db_', ''; $mnt = $Mount[$s]
        $v = Last (Dk run --rm @mnt @RawMount -e "TAG=$tag" -e "PG_SCALE=$PgScale" -e "PG_RUNTIME=$PgRuntime" $Img /opt/bench.sh db)
        if ($v -and $v -notmatch 'ERR') { $R['DB_TPS'] = $v } else { Write-Warning "db $s gagal: $v" }
      }
    }
    if ($g -like 'disk_*' -or $g -like 'db_*') { Start-Sleep -Seconds ($Gap * 2) } else { Start-Sleep -Seconds $Gap }
  }

  # ---- simpan satu baris per run ----
  $row = [ordered]@{ Backend = $Backend; Run = $run }
  foreach ($k in $Cols) { $row[$k] = N $R[$k] }
  [pscustomobject]$row | Export-Csv -Path $file -Append -NoTypeInformation -Delimiter ';' -Encoding UTF8
  Write-Host ("Run {0} selesai. CPU={1} ev/s | Web={2} req/s | DB={3} TPS" -f $run, (N $R['CPU_Events_per_s']), (N $R['WEB_Req_per_s']), (N $R['DB_TPS'])) -ForegroundColor Green
}
} finally {
  Dk rm -f ipsrv web | Out-Null
}
Write-Host "Selesai. Hasil di $file" -ForegroundColor Green