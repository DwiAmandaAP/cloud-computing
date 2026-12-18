MODE="${1:-}"
TAG="${TAG:-manual}"
RAW=/raw
mkdir -p "$RAW" 2>/dev/null

# CPU: sysbench -> events per detik
cpu() {
  local f="$RAW/${TAG}.txt"
  sysbench cpu --threads="$(nproc)" --time="${CPU_TIME:-10}" run > "$f" 2>&1 || { echo "ERR,sysbench"; return 1; }
  awk '/events per second:/ {print $4}' "$f"
}

# Memori: STREAM -> Triad (MB/s)
mem() {
  local f="$RAW/${TAG}.txt"
  OMP_NUM_THREADS="$(nproc)" stream > "$f" 2>&1 || { echo "ERR,stream"; return 1; }
  awk '$1=="Triad:" {print $2}' "$f"
}

# Disk: fio -> seq write 1M (MiB/s), rand read 4K QD32 (IOPS), rand write 4K QD32 (IOPS)
disk() {
  local F=/data/fio.dat out="" i=0 spec rw bs qd val
  rm -f "$F"
  for spec in "write:1M:8" "randread:4k:32" "randwrite:4k:32"; do
    i=$((i+1))
    IFS=: read -r rw bs qd <<< "$spec"
    fio --name="w$i" --filename="$F" --size="${FIO_SIZE:-2G}" \
        --rw="$rw" --bs="$bs" --iodepth="$qd" --ioengine=libaio \
        --direct=1 --runtime="${FIO_RUNTIME:-15}" --time_based \
        --ramp_time="${FIO_RAMP:-3}" --numjobs=1 \
        --output-format=json --output="$RAW/${TAG}_w$i.json" 2> "$RAW/${TAG}_w$i.err" \
        || { echo "ERR,fio_workload_$i"; rm -f "$F"; return 1; }
    if [ "$rw" = "write" ]; then
      val=$(jq -r '.jobs[0].write.bw / 1024' "$RAW/${TAG}_w$i.json")      # MiB/s
    elif [ "$rw" = "randread" ]; then
      val=$(jq -r '.jobs[0].read.iops' "$RAW/${TAG}_w$i.json")            # IOPS
    else
      val=$(jq -r '.jobs[0].write.iops' "$RAW/${TAG}_w$i.json")           # IOPS
    fi
    out="$out$val,"
  done
  rm -f "$F"
  echo "${out%,}"
}

# Database: PostgreSQL + pgbench -> TPS
db() {
  local PGBIN PGDATA=/data/pg
  PGBIN=$(ls -d /usr/lib/postgresql/*/bin | head -1)
  rm -rf "$PGDATA"
  mkdir -p "$PGDATA" && chown postgres:postgres "$PGDATA" && chmod 700 "$PGDATA" || { echo "ERR,mkdir_pgdata"; return 1; }
  runuser -u postgres -- "$PGBIN/initdb" -D "$PGDATA" -E UTF8 --locale=C.UTF-8 > "$RAW/${TAG}_initdb.txt" 2>&1 || { echo "ERR,initdb"; return 1; }
  runuser -u postgres -- "$PGBIN/pg_ctl" -D "$PGDATA" -w -l /tmp/pg.log \
      -o "-c listen_addresses='' -c unix_socket_directories=/tmp -c shared_buffers=1GB -c max_connections=20" start > /dev/null 2>&1 \
      || { echo "ERR,pg_start"; cp /tmp/pg.log "$RAW/${TAG}_pg.log" 2>/dev/null; return 1; }
  runuser -u postgres -- "$PGBIN/createdb" -h /tmp bench
  runuser -u postgres -- "$PGBIN/pgbench" -h /tmp -i -s "${PG_SCALE:-20}" -q bench > /dev/null 2>&1
  runuser -u postgres -- "$PGBIN/pgbench" -h /tmp -c 4 -j 4 -T "${PG_RUNTIME:-30}" bench > "$RAW/${TAG}_pgbench.txt" 2>&1
  runuser -u postgres -- "$PGBIN/pg_ctl" -D "$PGDATA" -m fast -w stop > /dev/null 2>&1
  awk '/^tps =/ {print $3}' "$RAW/${TAG}_pgbench.txt"
  rm -rf "$PGDATA"
}

case "$MODE" in
  cpu) cpu ;; mem) mem ;; disk) disk ;; db) db ;;
  *) echo "Pemakaian: bench.sh cpu|mem|disk|db" >&2; exit 2 ;;
esac