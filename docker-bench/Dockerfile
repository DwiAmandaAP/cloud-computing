FROM ubuntu:24.04
ENV DEBIAN_FRONTEND=noninteractive

# Tool benchmark: sysbench (CPU), fio (disk), iperf3 (jaringan), wrk + nginx (web),
# postgresql + pgbench (database), gcc (kompilasi STREAM), jq (parsing JSON fio)
RUN apt-get update && apt-get install -y --no-install-recommends \
      sysbench fio iperf3 wrk nginx postgresql \
      gcc libc6-dev curl ca-certificates jq procps iproute2 \
    && rm -rf /var/lib/apt/lists/*

# STREAM (memori): array 40 juta elemen (sekitar 960 MB untuk 3 array),
# jauh lebih besar dari cache L3 CPU sehingga yang diukur adalah RAM
RUN curl -fsSL https://raw.githubusercontent.com/jeffhammond/STREAM/master/stream.c -o /opt/stream.c \
 && gcc -O3 -fopenmp -DSTREAM_ARRAY_SIZE=40000000 -DNTIMES=20 /opt/stream.c -o /usr/local/bin/stream

COPY bench.sh /opt/bench.sh
RUN sed -i 's/\r$//' /opt/bench.sh && chmod +x /opt/bench.sh