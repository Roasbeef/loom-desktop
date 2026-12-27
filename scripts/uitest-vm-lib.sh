# shellcheck shell=sh
# Shared by uitest-vm-setup.sh and uitest-vm.sh, which source it.

image=${VM_IMAGE:-loom-uitest-base}
keys="$HOME/.loom-uitest-vm"
key="$keys/id_ed25519"

# Every clone boots with a new host key at an address the last one may have had.
ssh_opts="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5"

# Starts a guest with no window on this machine's screen. It outlives this shell's job
# control, so the caller must stop it.
boot() {
    vm=$1
    shift
    nohup tart run --no-graphics --no-audio --no-clipboard "$@" "$vm" > "$keys/$vm.log" 2>&1 &
    booted=$!
}

wait_for_port() {
    n=0

    # macOS runs two guests at once, and tart exits when asked for a third.
    until nc -z -G 2 "$(tart ip "$1" 2>/dev/null || echo 127.0.0.255)" 22 >/dev/null 2>&1; do
        n=$((n + 1))
        if ! kill -0 "$booted" 2>/dev/null; then
            echo "$1 did not start:" >&2
            cat "$keys/$1.log" >&2
            return 1
        fi
        if [ "$n" -gt 200 ]; then
            echo "$1 never answered on SSH; see $keys/$1.log" >&2
            return 1
        fi
        sleep 3
    done
}

wait_until_stopped() {
    n=0
    while tart list --source local | awk -v vm="$1" '$2 == vm && $NF == "running" { found = 1 } END { exit !found }'; do
        n=$((n + 1))
        [ "$n" -lt 60 ] || { tart stop "$1"; return; }
        sleep 2
    done
}

# Runs a command in the guest, as its logged-in user.
guest() {
    vm=$1
    shift
    ssh $ssh_opts -o IdentitiesOnly=yes -i "$key" "admin@$(tart ip "$vm")" "$@"
}
