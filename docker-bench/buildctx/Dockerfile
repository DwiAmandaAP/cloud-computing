FROM ubuntu:24.04
COPY payload.bin /payload.bin
RUN sha256sum /payload.bin
RUN dd if=/dev/zero of=/tmp/blob bs=1M count=512 && sha256sum /tmp/blob > /tmp/sum && rm /tmp/blob
RUN mkdir /tmp/many && for i in $(seq 1 3000); do echo "$i" > /tmp/many/f$i; done && tar -czf /tmp/many.tgz -C /tmp many && rm -rf /tmp/many