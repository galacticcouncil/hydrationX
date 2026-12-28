set -eu
umask 077
tls=$(mktemp -d /dev/shm/tls.XXXXXX)
base64 -d </run/secrets/tls | tar -xf - -C "$tls"
export EEZ_PROOF_SIGNER_TLS_DIR="$tls"
set -a
. /run/secrets/role
set +a
exec eez-proof-signer --listen-addr=0.0.0.0:50061 --chain-config=/out/l2-genesis.json --l1-chain-config=sepolia --max-request-blocks=8192
