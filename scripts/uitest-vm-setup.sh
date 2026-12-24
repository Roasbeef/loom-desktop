#!/bin/sh
# Builds the macOS guest that `make uitest-vm` clones: once per machine.
#
#   scripts/uitest-vm-setup.sh
#
# It needs Tart (`brew install openai/tools/tart`) and macOS 27 or newer on this
# machine, whose Virtualization framework can create the guest's user and turn on
# SSH without anyone clicking through Setup Assistant. The macOS installer comes
# from Apple. It is about 26 GB, and Tart keeps it in ~/.tart/cache, where it can
# be deleted afterwards.
#
# The guest's password is "admin". The guest is reachable only from this machine,
# and SSH uses a key made for it under ~/.loom-uitest-vm.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
. "$here/uitest-vm-lib.sh"

command -v tart >/dev/null || { echo "tart is not installed: brew install openai/tools/tart" >&2; exit 1; }

if ! tart get "$image" >/dev/null 2>&1; then
    tart create "$image" --from-ipsw latest --disk-size 60 --disk-format asif
fi

# Two guest pixels per point, as on a Retina screen, and room for a 1400 by 900 window.
tart set "$image" --cpu 6 --memory 12288 --display 3840x2400px@220

mkdir -p "$keys"
chmod 700 "$keys"
[ -f "$key" ] || ssh-keygen -q -t ed25519 -N "" -C loom-uitest-vm -f "$key"

echo "first boot"
boot "$image" --provisioning-opts="fullName=Loom UI tests,username=admin,password=admin,logsInAutomatically=true,enablesRemoteLogin=true"
trap 'tart stop "$image" >/dev/null 2>&1 || true' EXIT
wait_for_port "$image"

# The one login by password, through ssh's askpass hook, to leave the key behind.
askpass=$(mktemp)
printf '#!/bin/sh\necho admin\n' > "$askpass"
chmod 700 "$askpass"
pub=$(cat "$key.pub")
SSH_ASKPASS="$askpass" SSH_ASKPASS_REQUIRE=force ssh $ssh_opts -o PubkeyAuthentication=no "admin@$(tart ip "$image")" \
    "mkdir -p .ssh && chmod 700 .ssh && echo '$pub' > .ssh/authorized_keys && chmod 600 .ssh/authorized_keys"
rm -f "$askpass"

echo "settings"
guest "$image" sh -s <<'GUEST'
set -eu
echo admin | sudo -S sh -c 'echo "admin ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers.d/admin && chmod 440 /etc/sudoers.d/admin' 2>/dev/null
sudo pmset -a sleep 0 displaysleep 0 disksleep 0
sudo defaults write /Library/Preferences/com.apple.screensaver loginWindowIdleTime 0
defaults -currentHost write com.apple.screensaver idleTime 0
sudo defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticDownload -bool false
sysadminctl -screenLock off -password admin

# The captures are compared with committed ones, so nothing outside the app may show in
# them: scroll bars that stay because the guest has a mouse, or a tint from the wallpaper.
defaults write NSGlobalDomain AppleShowScrollBars -string WhenScrolling
defaults write NSGlobalDomain AppleReduceDesktopTinting -bool true
GUEST

echo "Homebrew, Python, git and Erlang"
guest "$image" sh -s <<'GUEST'
set -eu
if [ ! -x /opt/homebrew/bin/brew ]; then
    NONINTERACTIVE=1 /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
fi
/opt/homebrew/bin/brew install python pillow git erlang
GUEST

guest "$image" 'sudo shutdown -h now' || true
trap - EXIT
wait_until_stopped "$image"
echo "$image is ready: make uitest-vm LOOM_CHECKOUT=<loom checkout>"
