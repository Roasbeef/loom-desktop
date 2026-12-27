#!/bin/sh
# Runs the UI scenarios in a throwaway macOS guest, so nothing is drawn on this
# machine's screen and no focus is taken. Arguments go to Tests/ui/run.py.
#
#   LOOMD_BIN=<loom checkout>/bin/loomd scripts/uitest-vm.sh [--only name] [--update]
#
# It runs the build/Loom.app that is there; `make uitest-vm` makes it first. The
# report, the screenshots and any retaken baselines come back to build/uitest-vm.
# With LOOM_UITEST_SHOTS naming a directory, the captures the scenarios take for a
# person to look at are saved there too.
# The clone is deleted at the end, or kept running with KEEP_VM=1.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
root=$(dirname "$here")
. "$here/uitest-vm-lib.sh"

: "${LOOMD_BIN:?name the loomd to test against}"
loom=$(CDPATH= cd -- "$(dirname -- "$LOOMD_BIN")/.." && pwd -P)
# The installed `loom`, which provisions the test cluster with the `loomd` installed
# beside it. Both carry their own Erlang. The daemon under test is LOOMD_BIN.
installed=${LOOM_INSTALLED:-$HOME/.local/lib/loom}
vm=loom-uitest-$$
out="$root/build/uitest-vm"

for need in "$root/build/Loom.app" "$loom/build/erlang-shipment" "$installed/client/bin/loom" "$installed/server/bin/loomd"; do
    [ -e "$need" ] || { echo "missing $need" >&2; exit 1; }
done

finish() {
    if [ -n "${KEEP_VM:-}" ]; then
        echo "kept $vm: ssh -i $key admin@$(tart ip "$vm")"
        return
    fi
    tart stop "$vm" >/dev/null 2>&1 || true
    tart delete "$vm" >/dev/null 2>&1 || true
}
trap finish EXIT
trap 'exit 130' INT TERM

tart clone "$image" "$vm"
boot "$vm"
wait_for_port "$vm"
until guest "$vm" 'pgrep -x Dock >/dev/null'; do sleep 2; done

copy="rsync -a --delete -e"
remote="ssh $ssh_opts -o IdentitiesOnly=yes -i $key"
to="admin@$(tart ip "$vm")"
guest "$vm" 'mkdir -p tree/build loom/build installed'
$copy "$remote" "$root/Tests" "$root/scripts" "$to:tree/"
$copy "$remote" "$root/build/Loom.app" "$to:tree/build/"
$copy "$remote" "$loom/bin" "$to:loom/"
$copy "$remote" "$loom/build/erlang-shipment" "$to:loom/build/"
[ ! -d "$loom/build/codemode-seed" ] || $copy "$remote" "$loom/build/codemode-seed" "$to:loom/build/"
$copy "$remote" "$installed/client/" "$to:installed/client/"
$copy "$remote" "$installed/server/" "$to:installed/server/"

# A login over SSH does not unlock the keychain, and the app saves a daemon's credential there.
args=
for arg; do args="$args '$arg'"; done

# The scenarios take their extra captures only when told where to put them, which in
# the guest is beside the report, so that they come back with it.
shots=
[ -z "${LOOM_UITEST_SHOTS:-}" ] || shots='export LOOM_UITEST_SHOTS=$HOME/tree/build/uitest/shots'
status=0

# The run starts from Terminal, in front. macOS lets an app come forward when the app that
# started it is in front, so a run started over SSH would never catch one taking focus.
guest "$vm" 'cat > run.command && chmod +x run.command' <<COMMAND
#!/bin/sh
export PATH=\$HOME/installed/server/bin:/opt/homebrew/bin:\$PATH LOOM_BIN=\$HOME/installed/client/bin/loom LOOMD_BIN=\$HOME/loom/bin/loomd \
    LOOM_CLUSTER_INSIGHTS=${LOOM_CLUSTER_INSIGHTS:-}
$shots
cd ~/tree
{ security unlock-keychain -p admin && python3 -u Tests/ui/run.py --foreground $args; echo "\$?" > ~/run.status; } > ~/run.log 2>&1
COMMAND
guest "$vm" 'rm -f run.status; : > run.log; open -a Terminal run.command
    tail -n +1 -f run.log & until [ -s run.status ]; do sleep 1; done; sleep 1; kill $!; exit "$(cat run.status)"' || status=$?

rm -rf "$out"
mkdir -p "$out"
rsync -a -e "$remote" "$to:tree/build/uitest/" "$out/" || true
rsync -a -e "$remote" "$to:tree/Tests/ui/baselines/" "$out/baselines/" || true
if [ -n "${LOOM_UITEST_SHOTS:-}" ] && [ -d "$out/shots" ]; then
    mkdir -p "$LOOM_UITEST_SHOTS"
    rsync -a "$out/shots/" "$LOOM_UITEST_SHOTS/"
    echo "captures: $LOOM_UITEST_SHOTS"
fi
echo "report: $out/report.html"
exit "$status"
