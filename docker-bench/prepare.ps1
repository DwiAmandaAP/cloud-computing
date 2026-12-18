param(
  [string]$Root    = 'C:\lab\docker-bench',
  [string]$BindDir = 'C:\lab\bindmount'
)
$ErrorActionPreference = 'Continue'
New-Item -ItemType Directory -Force -Path $Root, "$Root\raw", "$Root\results", "$Root\buildctx", $BindDir | Out-Null

# 1. Image: build + simpan (pertama kali) atau muat dari tar (berikutnya)
$tar = "$Root\images.tar"
if (Test-Path $tar) {
  Write-Host 'Memuat image dari images.tar ...'
  docker load -i $tar
} else {
  Write-Host 'Pertama kali: pull image dan build bench:1 ...'
  docker pull ubuntu:24.04
  docker pull alpine:3.20
  docker pull registry:2
  docker pull postgres:16
  docker build -t bench:1 $Root
  docker save ubuntu:24.04 alpine:3.20 registry:2 postgres:16 bench:1 -o $tar
  if ($LASTEXITCODE -ne 0) {
    Write-Warning 'docker save gagal, mencoba dengan --platform linux/amd64'
    docker save --platform linux/amd64 ubuntu:24.04 alpine:3.20 registry:2 postgres:16 bench:1 -o $tar
    if ($LASTEXITCODE -ne 0) {
      Remove-Item $tar -ErrorAction SilentlyContinue
      Write-Warning 'Penyimpanan image gagal. Di backend kedua image akan dibuild ulang; catat versi tool di results\env_*.txt dan pastikan sama.'
    }
  }
}

# 2. Volume dan network
docker volume create benchvol | Out-Null
if (-not (docker network ls --format '{{.Name}}' | Select-String -Quiet '^benchnet$')) { docker network create benchnet | Out-Null }

# 3. Registry lokal untuk uji pull (menghilangkan pengaruh kecepatan internet)
if (-not (docker ps -a --format '{{.Names}}' | Select-String -Quiet '^registry$')) {
  docker run -d --restart unless-stopped -p 5000:5000 --name registry registry:2 | Out-Null
} else { docker start registry | Out-Null }
Start-Sleep -Seconds 3
if (docker image ls -q postgres:16) {
  docker tag postgres:16 localhost:5000/pulltest:1
  docker push localhost:5000/pulltest:1
  docker rmi postgres:16 localhost:5000/pulltest:1   
}

# 4. Konteks uji build: file 100 MB + Dockerfile (akhiran baris LF)
if (-not (Test-Path "$Root\buildctx\payload.bin")) { fsutil file createnew "$Root\buildctx\payload.bin" 104857600 | Out-Null }
$df = @'
FROM ubuntu:24.04
COPY payload.bin /payload.bin
RUN sha256sum /payload.bin
RUN dd if=/dev/zero of=/tmp/blob bs=1M count=512 && sha256sum /tmp/blob > /tmp/sum && rm /tmp/blob
RUN mkdir /tmp/many && for i in $(seq 1 3000); do echo "$i" > /tmp/many/f$i; done && tar -czf /tmp/many.tgz -C /tmp many && rm -rf /tmp/many
'@
[System.IO.File]::WriteAllText("$Root\buildctx\Dockerfile", $df.Replace("`r`n", "`n"))

Write-Host 'Selesai. Cek: docker image ls ; docker ps' -ForegroundColor Green