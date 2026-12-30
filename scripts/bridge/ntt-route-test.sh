#!/usr/bin/env bash
# Test networks only. Deploys both sides of the NTT ERC-20 route over EEZ for an L1 token, then
# deposits through the Composer's L1 front and withdraws half through its L2 front, checking
# balances, executed digests and reserve == supply after each, also at finalized blocks.
# Guide: docs/hydration/operations/bridge-testnet.md#erc-20-route
#
# Inputs (environment):
#   L1_FRONT, L2_FRONT   the Composer's L1 and L2 fronts
#   ACCOUNT or PK        signer: a Foundry keystore name (set ETH_PASSWORD to a password file to
#                        avoid repeated prompts) or a private key. Never printed.
#   L1_TOKEN             the L1 ERC-20 to bridge, held by the signer. On Sepolia, for example,
#                        Circle's USDC 0x1c7D4B196Cb0C7B01d743Fbc6116a902379C7238 (Circle's faucet)
#                        or WETH9 0x7b79995e5f793A07Bc00c21412e50Ecae098E7f9 (wrap ETH: deposit()).
#                        Unset: deploys a mintable 6-decimal test token and mints AMOUNT.
#   AMOUNT               base units to deposit (default one whole token). Above 8 decimals NTT
#                        moves 8, so AMOUNT and AMOUNT/2 must have no smaller digits.
#   L2_NTT_CHAIN_ID      NTT chain ID of the L2 (default 4242)
#   L1_GAS_MIN           least L1 ETH the signer must hold to start (default 0.01ether)
#   L2_GAS_FUND          ETH sent to the L2 for gas when the signer has less than L2_GAS_MIN there
#                        (defaults 0.005ether and 0.001ether)
#   OUT                  progress file (default bridge/broadcast/ntt-route-test.env). A rerun with
#                        the same file resumes after the last completed step; delete it to start over.
#   WAIT_SECONDS         bound on each Composer wait (default 1200)
#   FINALIZED_SECONDS    bound on each finalized-block wait, 0 to skip (default 2400)
set -euo pipefail

REPO="$(cd "$(dirname "$0")/../.." && pwd)"
: "${L1_FRONT:?set L1_FRONT}"
: "${L2_FRONT:?set L2_FRONT}"
AMOUNT="${AMOUNT:-}"
L2_NTT_CHAIN_ID="${L2_NTT_CHAIN_ID:-4242}"
L1_GAS_MIN="${L1_GAS_MIN:-0.01ether}"
L2_GAS_FUND="${L2_GAS_FUND:-0.005ether}"
L2_GAS_MIN="${L2_GAS_MIN:-0.001ether}"
OUT="${OUT:-$REPO/bridge/broadcast/ntt-route-test.env}"
WAIT_SECONDS="${WAIT_SECONDS:-1200}"
FINALIZED_SECONDS="${FINALIZED_SECONDS:-2400}"
ETHEREUM_NTT_CHAIN_ID=2
TRANSFER_SENT_TOPIC="$(cast keccak 'TransferSent(bytes32)')"

die() { echo "FAIL: $*" >&2; exit 1; }
step() { printf '\n== %s\n' "$*"; }

if [[ -n "${ACCOUNT:-}" ]]; then
    ME="$(cast wallet address --account "$ACCOUNT")"
    CAST_SIGNER=(--account "$ACCOUNT")
    FORGE_SIGNER=(--account "$ACCOUNT" --sender "$ME")
elif [[ -n "${PK:-}" ]]; then
    ME="$(cast wallet address --private-key "$PK")"
    CAST_SIGNER=(--private-key "$PK")
    FORGE_SIGNER=(--private-key "$PK")
else
    die "set ACCOUNT (a Foundry keystore name) or PK"
fi
[[ -z "$AMOUNT" || "$AMOUNT" =~ ^[0-9]+$ ]] || die "AMOUNT must be an integer"
[[ "$L2_NTT_CHAIN_ID" =~ ^[0-9]+$ && "$L2_NTT_CHAIN_ID" -ne 0 && "$L2_NTT_CHAIN_ID" -ne "$ETHEREUM_NTT_CHAIN_ID" ]] \
    || die "L2_NTT_CHAIN_ID must be a nonzero integer other than $ETHEREUM_NTT_CHAIN_ID"
# Sourcing the progress file overwrites these; the preflight checks them against it.
INPUT_ME="$ME" INPUT_AMOUNT="$AMOUNT" INPUT_L2_NTT_CHAIN_ID="$L2_NTT_CHAIN_ID" INPUT_L1_TOKEN="${L1_TOKEN:-}"

# Progress file: NAME=value lines written by this script only (addresses, hashes, integers).
mkdir -p "$(dirname "$OUT")"
touch "$OUT"
# shellcheck source=/dev/null
source "$OUT"
record() {
    printf -v "$1" '%s' "$2"
    printf '%s=%s\n' "$1" "$2" >> "$OUT"
    echo "$1=$2"
}
# `record`/`keep` NAME VALUE take a value; `capture`/`capture_keep` NAME CMD... run a command and
# stop the script when it fails (a failing "$(...)" argument would not).
capture() { local name="$1" value; shift; value="$("$@")" || exit 1; record "$name" "$value"; }
capture_keep() { local name="$1" value; shift; value="$("$@")" || exit 1; keep "$name" "$value"; }
keep() { # Records a value, or checks it against the one a resumed run recorded.
    local recorded
    recorded="$(grep -E "^$1=" "$OUT" | tail -1 | cut -d= -f2-)" || true
    if [[ -z "$recorded" ]]; then record "$1" "$2"
    elif [[ "${recorded,,}" != "${2,,}" ]]; then die "$1 is $2, but $OUT recorded $recorded: use a new OUT"
    else echo "$1=$2"
    fi
}

l1() { cast call --rpc-url "$L1_FRONT" "$@" | awk '{print $1}'; }
l2() { cast call --rpc-url "$L2_FRONT" "$@" | awk '{print $1}'; }
gte() { python3 -c 'import sys; sys.exit(0 if int(sys.argv[1]) >= int(sys.argv[2]) else 1)' "$1" "$2"; }
add() { python3 -c 'import sys; print(int(sys.argv[1]) + int(sys.argv[2]))' "$1" "$2"; }
recipient32() { cast abi-encode 'f(address)' "$1"; }

# Runs a Forge script from bridge/ and prints its output; the caller picks NAME=value lines.
# --skip-simulation makes Forge ask the node for each transaction's gas, after the previous one
# is mined, instead of taking it from its local EVM: that EVM can lag the chain's gas schedule
# (Sepolia's contract-creation costs exceed it several times over), and a short limit reverts.
forge_step() {
    local rpc="$1"; shift
    (cd "$REPO/bridge" && forge script "$@" --rpc-url "$rpc" --broadcast --slow --skip-simulation "${FORGE_SIGNER[@]}") \
        2>&1 | tee >(cat >&2) # not /dev/stderr: reopening it truncates a redirected log
}
output() { # output NAME TEXT
    local value
    value="$(grep -oE "$1=0x[0-9a-fA-F]{40}" <<<"$2" | tail -1 | cut -d= -f2)"
    [[ -n "$value" ]] || die "the Forge script printed no $1"
    echo "$value"
}

# Sends a cross-chain transaction through a front with its estimate plus 30 % and prints its hash.
# The estimate fails with the revert reason when the call would fail.
send_cross_chain() {
    local front="$1"; shift
    local gas
    gas="$(cast estimate --rpc-url "$front" --from "$ME" "$@")" || die "estimate failed: decode the revert with cast decode-error"
    cast send --async --rpc-url "$front" "${CAST_SIGNER[@]}" --gas-limit $((gas * 13 / 10)) "$@"
}

# Follows a cross-chain transaction on its front until the Composer reports it terminal, and fails
# unless it was committed. Prints the L1 block that settled it.
wait_committed() {
    local front="$1" tx="$2" label="$3" deadline=$((SECONDS + WAIT_SECONDS)) status lifecycle last=""
    while :; do
        status="$(cast rpc --rpc-url "$front" eez_getCrossChainTransaction "$tx" 2>/dev/null || echo null)"
        lifecycle="$(jq -r '.lifecycle // "unknown"' <<<"$status")"
        [[ "$lifecycle" == "$last" ]] || { echo "$label: $lifecycle" >&2; last="$lifecycle"; }
        if [[ "$lifecycle" == terminal ]]; then
            [[ "$(jq -r '.ownership.reason // empty' <<<"$status")" == Committed ]] \
                || { jq . <<<"$status" >&2; die "$label ended without being committed"; }
            jq -r '.ownership.canonical.number // empty' <<<"$status"
            return
        fi
        (( SECONDS < deadline )) || { jq . <<<"$status" >&2; die "$label not terminal after ${WAIT_SECONDS}s"; }
        sleep 6
    done
}

# Prints the NTT digest of the TransferSent event in a successful transaction.
digest_of() {
    local receipt digest
    receipt="$(cast receipt --rpc-url "$1" --json "$2")"
    [[ "$(jq -r .status <<<"$receipt")" == 0x1 ]] || die "transaction $2 reverted"
    digest="$(jq -r --arg t "$TRANSFER_SENT_TOPIC" '[.logs[] | select(.topics[0] == $t) | .topics[1]][0] // empty' <<<"$receipt")"
    [[ -n "$digest" ]] || die "transaction $2 emitted no TransferSent"
    echo "$digest"
}

# Retries a check until it passes or the finalized wait runs out.
until_finalized() {
    local label="$1"; shift
    (( FINALIZED_SECONDS > 0 )) || { echo "$label at the finalized block: skipped"; return; }
    local deadline=$((SECONDS + FINALIZED_SECONDS))
    until "$@" finalized 2>/dev/null; do
        (( SECONDS < deadline )) || die "$label not true at the finalized block after ${FINALIZED_SECONDS}s"
        sleep 30
    done
    echo "$label at the finalized block: ok"
}

step "Preflight"
L1_CHAIN_ID="$(cast chain-id --rpc-url "$L1_FRONT")"
L2_CHAIN_ID="$(cast chain-id --rpc-url "$L2_FRONT")"
[[ "$L1_CHAIN_ID" != 1 ]] || die "Ethereum mainnet: this script is for test networks"
INFO="$(cast rpc --rpc-url "$L1_FRONT" eez_composerInfo)" || die "L1_FRONT is not a Composer front"
keep ME "$INPUT_ME"
keep L1_CHAIN_ID "$L1_CHAIN_ID"
keep L2_CHAIN_ID "$L2_CHAIN_ID"
capture_keep EEZ_L1 jq -er .eezContracts.eezRegistryAddress <<<"$INFO"
capture_keep EEZ_L2 jq -er .eezContracts.eezL2Address <<<"$INFO"
capture_keep ROLLUP_ID l2 "$EEZ_L2" 'ROLLUP_ID()(uint64)'
keep L2_NTT_CHAIN_ID "$INPUT_L2_NTT_CHAIN_ID"
l1_balance="$(cast balance --rpc-url "$L1_FRONT" "$ME")"
echo "L1 balance: $(cast from-wei "$l1_balance") ETH"
gte "$l1_balance" "$(cast to-wei "${L1_GAS_MIN%ether}")" \
    || die "$ME needs at least $L1_GAS_MIN on L1 (chain $L1_CHAIN_ID) for gas: fund it, or use the account that holds it"

l2_balance="$(cast balance --rpc-url "$L2_FRONT" "$ME")"
if ! gte "$l2_balance" "$(cast to-wei "${L2_GAS_MIN%ether}")"; then
    step "Fund L2 gas: $L2_GAS_FUND to $ME on the L2 through its L1 proxy"
    proxy="$(l1 "$EEZ_L1" 'computeCrossChainProxyAddress(address,uint64)(address)' "$ME" "$ROLLUP_ID")"
    if [[ "$(cast code --rpc-url "$L1_FRONT" "$proxy")" == 0x ]]; then
        cast send --rpc-url "$L1_FRONT" "${CAST_SIGNER[@]}" "$EEZ_L1" \
            'getOrCreateCrossChainProxy(address,uint64)' "$ME" "$ROLLUP_ID" > /dev/null
    fi
    [[ "$(cast code --rpc-url "$L1_FRONT" "$proxy")" != 0x ]] || die "no L1 proxy for $ME at $proxy"
    fund_tx="$(send_cross_chain "$L1_FRONT" --value "$L2_GAS_FUND" "$proxy")"
    echo "FUND_TX=$fund_tx"
    wait_committed "$L1_FRONT" "$fund_tx" "L2 gas funding" > /dev/null
    gte "$(cast balance --rpc-url "$L2_FRONT" "$ME")" "$(add "$l2_balance" 1)" || die "L2 balance did not rise"
fi
echo "L2 balance: $(cast balance --rpc-url "$L2_FRONT" --ether "$ME") ETH"

step "Token"
[[ -z "$INPUT_L1_TOKEN" ]] || keep L1_TOKEN "$INPUT_L1_TOKEN"
if [[ -n "${L1_TOKEN:-}" ]]; then
    [[ "$(cast code --rpc-url "$L1_FRONT" "$L1_TOKEN")" != 0x ]] || die "L1_TOKEN $L1_TOKEN has no code on L1"
    decimals="$(l1 "$L1_TOKEN" 'decimals()(uint8)')"
else
    decimals=6 # DeployTestToken's
fi
# NTT trims amounts to 8 decimals and reverts on smaller digits, so both transfers must be whole
# multiples of the trimmed unit.
# A resumed run without AMOUNT keeps the recorded one.
amounts="$(python3 - "$decimals" "${INPUT_AMOUNT:-${AMOUNT:-}}" <<'PY'
import sys
decimals, given = int(sys.argv[1]), sys.argv[2]
amount = int(given) if given else 10**decimals
step = 2 * 10 ** max(0, decimals - 8)
if amount < step or amount % step:
    sys.exit(f"AMOUNT {amount} and its half must be nonzero multiples of {step // 2} for {decimals} decimals")
print(amount, amount // 2)
PY
)" || die "invalid AMOUNT"
read -r amount HALF <<<"$amounts"
keep AMOUNT "$amount"
if [[ -n "${L1_TOKEN:-}" && -z "${DEPOSIT_TX:-}" ]]; then
    held="$(l1 "$L1_TOKEN" 'balanceOf(address)(uint256)' "$ME")"
    gte "$held" "$AMOUNT" || die "$ME holds $held of L1_TOKEN $L1_TOKEN, the deposit needs $AMOUNT"
fi
if [[ -z "${L1_TOKEN:-}" ]]; then
    step "Deploy the test token on L1"
    log="$(forge_step "$L1_FRONT" script/ntt/DeployTestToken.s.sol --sig 'run(address,uint256)' "$ME" "$AMOUNT")"
    capture L1_TOKEN output L1_TOKEN "$log"
fi
if [[ -z "${L1_EEZ_TRANSCEIVER:-}" ]]; then
    step "Deploy the L1 manager and transceiver"
    log="$(forge_step "$L1_FRONT" script/ntt/DeployNttL1.s.sol --sig 'run(address,address,uint64,uint16)' \
        "$EEZ_L1" "$L1_TOKEN" "$ROLLUP_ID" "$L2_NTT_CHAIN_ID")"
    capture L1_NTT_MANAGER output L1_NTT_MANAGER "$log"
    capture L1_EEZ_TRANSCEIVER output L1_EEZ_TRANSCEIVER "$log"
fi
if [[ -z "${L2_EEZ_TRANSCEIVER:-}" ]]; then
    step "Deploy the L2 token, manager and transceiver"
    # The representation takes the original's name, symbol and decimals.
    name="$(cast call --json --rpc-url "$L1_FRONT" "$L1_TOKEN" 'name()(string)' | jq -er '.[0]')"
    symbol="$(cast call --json --rpc-url "$L1_FRONT" "$L1_TOKEN" 'symbol()(string)' | jq -er '.[0]')"
    log="$(forge_step "$L2_FRONT" script/ntt/DeployNttL2.s.sol \
        --sig 'run(address,string,string,uint8,uint16,address,address)' \
        "$EEZ_L2" "$name" "$symbol" "$decimals" "$L2_NTT_CHAIN_ID" "$L1_NTT_MANAGER" "$L1_EEZ_TRANSCEIVER")"
    capture L2_TOKEN output L2_TOKEN "$log"
    capture L2_NTT_MANAGER output L2_NTT_MANAGER "$log"
    capture L2_EEZ_TRANSCEIVER output L2_EEZ_TRANSCEIVER "$log"
fi
if [[ -z "${CONFIGURED:-}" ]]; then
    step "Name the L2 peers on L1"
    forge_step "$L1_FRONT" script/ntt/ConfigureNttL1.s.sol --sig 'run(address,address,address,address,address)' \
        "$EEZ_L1" "$L1_NTT_MANAGER" "$L1_EEZ_TRANSCEIVER" "$L2_NTT_MANAGER" "$L2_EEZ_TRANSCEIVER" > /dev/null
    record CONFIGURED 1
fi

# record (printf -v) and the progress file set the deployed addresses.
# shellcheck disable=SC2153
reserve_matches_supply() { # [block]
    local block="${1:-latest}"
    [[ "$(cast call --rpc-url "$L1_FRONT" --block "$block" "$L1_TOKEN" 'balanceOf(address)(uint256)' "$L1_NTT_MANAGER" | awk '{print $1}')" \
        == "$(cast call --rpc-url "$L2_FRONT" --block "$block" "$L2_TOKEN" 'totalSupply()(uint256)' | awk '{print $1}')" ]]
}
deposit_landed() { # [block]
    local block="${1:-latest}"
    [[ "$(cast call --rpc-url "$L2_FRONT" --block "$block" "$L2_NTT_MANAGER" 'isMessageExecuted(bytes32)(bool)' "$DEPOSIT_DIGEST")" == true ]] \
        && gte "$(cast call --rpc-url "$L2_FRONT" --block "$block" "$L2_TOKEN" 'balanceOf(address)(uint256)' "$ME" | awk '{print $1}')" \
            "$(add "$L2_BALANCE_BEFORE_DEPOSIT" "$AMOUNT")"
}
withdrawal_landed() { # [block]
    local block="${1:-latest}"
    [[ "$(cast call --rpc-url "$L1_FRONT" --block "$block" "$L1_NTT_MANAGER" 'isMessageExecuted(bytes32)(bool)' "$WITHDRAW_DIGEST")" == true ]] \
        && gte "$(cast call --rpc-url "$L1_FRONT" --block "$block" "$L1_TOKEN" 'balanceOf(address)(uint256)' "$ME" | awk '{print $1}')" \
            "$(add "$L1_BALANCE_BEFORE_WITHDRAW" "$HALF")"
}

if [[ -z "${DEPOSIT_TX:-}" ]]; then
    step "Deposit $AMOUNT through the L1 front"
    held="$(l1 "$L1_TOKEN" 'balanceOf(address)(uint256)' "$ME")"
    gte "$held" "$AMOUNT" || die "$ME holds $held of L1_TOKEN, the deposit needs $AMOUNT"
    cast send --rpc-url "$L1_FRONT" "${CAST_SIGNER[@]}" "$L1_TOKEN" 'approve(address,uint256)' "$L1_NTT_MANAGER" "$AMOUNT" > /dev/null
    capture L2_BALANCE_BEFORE_DEPOSIT l2 "$L2_TOKEN" 'balanceOf(address)(uint256)' "$ME"
    capture DEPOSIT_TX send_cross_chain "$L1_FRONT" "$L1_NTT_MANAGER" 'transfer(uint256,uint16,bytes32)' \
        "$AMOUNT" "$L2_NTT_CHAIN_ID" "$(recipient32 "$ME")"
fi
if [[ -z "${DEPOSIT_L1_BLOCK:-}" ]]; then
    step "Follow the deposit"
    capture DEPOSIT_L1_BLOCK wait_committed "$L1_FRONT" "$DEPOSIT_TX" deposit
    capture DEPOSIT_DIGEST digest_of "$L1_FRONT" "$DEPOSIT_TX"
    deposit_landed || die "deposit committed, but the L2 manager has not executed it or the L2 balance did not rise by $AMOUNT"
    reserve_matches_supply || die "L1 reserve differs from L2 supply after the deposit"
    echo "deposit on the L2 and reserve == supply: ok"
fi
if [[ -z "${DEPOSIT_FINALIZED:-}" ]]; then
    until_finalized "deposit" deposit_landed
    (( FINALIZED_SECONDS == 0 )) || record DEPOSIT_FINALIZED 1
fi

if [[ -z "${WITHDRAW_TX:-}" ]]; then
    step "Withdraw $HALF through the L2 front"
    cast send --rpc-url "$L2_FRONT" "${CAST_SIGNER[@]}" "$L2_TOKEN" 'approve(address,uint256)' "$L2_NTT_MANAGER" "$HALF" > /dev/null
    capture L1_BALANCE_BEFORE_WITHDRAW l1 "$L1_TOKEN" 'balanceOf(address)(uint256)' "$ME"
    capture WITHDRAW_TX send_cross_chain "$L2_FRONT" "$L2_NTT_MANAGER" 'transfer(uint256,uint16,bytes32)' \
        "$HALF" "$ETHEREUM_NTT_CHAIN_ID" "$(recipient32 "$ME")"
fi
if [[ -z "${WITHDRAW_L1_BLOCK:-}" ]]; then
    step "Follow the withdrawal"
    capture WITHDRAW_L1_BLOCK wait_committed "$L2_FRONT" "$WITHDRAW_TX" withdrawal
    capture WITHDRAW_DIGEST digest_of "$L2_FRONT" "$WITHDRAW_TX"
    withdrawal_landed || die "withdrawal committed, but the L1 manager has not executed it or the L1 balance did not rise by $HALF"
    reserve_matches_supply || die "L1 reserve differs from L2 supply after the withdrawal"
    echo "withdrawal on L1 and reserve == supply: ok"
fi
if [[ -z "${WITHDRAW_FINALIZED:-}" ]]; then
    until_finalized "withdrawal" withdrawal_landed
    until_finalized "reserve == supply" reserve_matches_supply
    (( FINALIZED_SECONDS == 0 )) || record WITHDRAW_FINALIZED 1
fi

step "Summary (also in $OUT)"
# The last value of each name, in the order first recorded.
awk -F= '!($1 in last) { order[++n] = $1 } { last[$1] = $0 } END { for (i = 1; i <= n; i++) print last[order[i]] }' "$OUT"
echo "PASS"
