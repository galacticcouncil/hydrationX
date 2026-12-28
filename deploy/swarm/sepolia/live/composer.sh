set -eu
umask 077
tls=$(mktemp -d /dev/shm/tls.XXXXXX)
base64 -d </run/secrets/tls | tar -xf - -C "$tls"
export EEZ_PROVER_TLS_DIR="$tls"
set -a
. /run/secrets/role
set +a
exec eez-composer node --chain=/out/l2-genesis.json --datadir=/l2 \
  --http --http.addr=0.0.0.0 --http.port=18688 --http.api=eth,net,web3,debug,trace \
  --authrpc.addr=127.0.0.1 --authrpc.port=18684 --log.file.max-files=0 \
  --port=30640 --discovery.port=30640 --discovery.v5.port=30641 --ipcdisable --disable-discovery
