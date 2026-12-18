#!/bin/sh
# tests/run.sh - runs setup.sh against a stub `curl` and a stub `collie`.
#
# Nothing here touches the real computer: every case gets its own HOME and its own PATH that holds only the stubs and the
# few system tools setup.sh may use, so a Collie that is really installed cannot leak in.
#
# Run it:   sh tests/run.sh          (needs only a POSIX shell; shellcheck is optional and run when found)

set -u
HERE=$(cd "$(dirname "$0")" && pwd)
SETUP=$HERE/../setup.sh
ROOT=$(mktemp -d) || exit 1
trap 'rm -rf "$ROOT"' EXIT

PASS=0
FAIL=0
CASE=

# ---- the tools setup.sh may use (and the stub installer needs), linked into one folder -----------------------------------------------------------------
BELT=$ROOT/belt
mkdir -p "$BELT"
for tool in sh sed grep head tail tr tee cat mktemp rm sleep uname cp mkdir chmod awk tar gzip id wc date env od; do
    found=$(command -v "$tool") || {
        echo "this test needs '$tool' and did not find it"
        exit 1
    }
    ln -s "$found" "$BELT/$tool"
done

# One checksum tool is enough: Linux has sha256sum, macOS has shasum.
for tool in sha256sum shasum; do
    if found=$(command -v "$tool"); then ln -s "$found" "$BELT/$tool"; fi
done

# ---- the stubs ----------------------------------------------------------------------------------------------------------
STUBS=$ROOT/stubs
mkdir -p "$STUBS"

# curl: records the call, serves the installer file, and answers /api/health as the case says (STUB_HEALTH_LOCAL and
# STUB_HEALTH_PHONE are "up" or anything else for "down").
cat >"$STUBS/curl" <<'EOF'
#!/bin/sh
echo "curl $*" >>"$STUB_LOG"
out=
url=
dump=
while [ $# -gt 0 ]; do
    case $1 in
        -o) out=$2; shift ;;
        -D) dump=$2; shift ;;
        --max-time) shift ;;
        -*) ;;
        *) url=$1 ;;
    esac
    shift
done
case $url in
    */api/health)
        echo "health $url" >>"$STUB_LOG"
        case $url in
            "$STUB_LOCAL_URL"*) [ "${STUB_HEALTH_LOCAL:-up}" = up ] || exit 22 ;;
            # The second Collie once it is in the crew: it listens for the crew only (mutual TLS), so a plain http health check on its
            # port gets no answer (found by running the real Collie twice); only the first Collie keeps answering.
            http://127.0.0.1:*) if ls "$HOME"/.stub-joined-* >/dev/null 2>&1; then exit 22; fi ;;
            *) [ "${STUB_HEALTH_PHONE:-up}" = up ] || exit 22 ;;
        esac
        printf '{"ok":true,"version":"1.27.0","deposed":false}\n'
        ;;
    # The probe for a free port of the second Collie (the root of 127.0.0.1:PORT): curl exits with 7 when nothing listens, and
    # with 0 when something answers. STUB_BUSY_PORTS is the comma list of the ports that answer.
    http://127.0.0.1:[0-9]*/)
        port=${url#http://127.0.0.1:}
        port=${port%/}
        case ",${STUB_BUSY_PORTS:-}," in *",$port,"*) exit 0 ;; esac
        exit 7
        ;;
    *)
        [ "${STUB_DOWNLOAD:-ok}" = ok ] || exit 22
        echo "download $url" >>"$STUB_LOG"
        case $url in
            # A big file for the progress cases: STUB_BIG_BYTES long. The response headers go to -D, as curl does it, unless
            # STUB_NO_LENGTH=1 (a server that does not say how long the file is). STUB_BIG_FAIL=1 breaks it.
            */big.bin)
                [ "${STUB_BIG_FAIL:-0}" = 0 ] || exit 22
                head -c "${STUB_BIG_BYTES:-3000000}" /dev/zero >"$out"
                if [ -n "$dump" ] && [ "${STUB_NO_LENGTH:-0}" != 1 ]; then
                    printf 'HTTP/2 302\r\ncontent-length: 0\r\n\r\nHTTP/2 200\r\ncontent-length: %s\r\n\r\n' "${STUB_BIG_BYTES:-3000000}" >"$dump"
                fi
                ;;
            */tailcat_*_linux_*.tar.gz) cp "$STUB_TC_TARBALL" "$out" ;;
            */dumbpipe-v*.tar.gz) cp "$STUB_IR_TARBALL" "$out" ;;
            */checksums.txt) if [ "${STUB_TC_BAD_SUM:-0}" = 1 ]; then cp "$STUB_TC_BADSUMS" "$out"; else cp "$STUB_TC_CHECKSUMS" "$out"; fi ;;
            *releases.herdr.dev/core/* | *example.test/core.sh) cp "$STUB_HC_INSTALLER" "$out" ;;
            *dogr-backend/releases/* | *example.test/dgrn.sh) cp "$STUB_DGRN_INSTALLER" "$out" ;;
            *herdr.dev/install.sh*) cp "$STUB_HERDR_INSTALLER" "$out" ;;
            *) cp "$STUB_INSTALLER" "$out" ;;
        esac
        ;;
esac
EOF

# collie: records the call and prints what the real commands print (shapes taken from Collie's own source).
cat >"$STUBS/collie" <<'EOF'
#!/bin/sh
echo "collie $* [mux=${COLLIE_MUX:-none}]" >>"$STUB_LOG"
# A command for a second Collie carries --instance NAME after the verb words.
inst=
prev=
for word in "$@"; do
    if [ "$prev" = --instance ]; then inst=$word; fi
    prev=$word
done
if [ -n "$inst" ]; then
    sibenv=$HOME/.config/herdr/plugins/config/herdr.$inst/.env
    # `collie crew join` writes this; `status` then says the instance is in a crew
    marker=$HOME/.stub-joined-$inst
    case $1 in
        start | restart)
            # The real Collie refuses to start an instance that has no .env yet.
            [ -f "$sibenv" ] || { echo "no .env for $inst"; exit 1; }
            [ "${STUB_SIB_START_RC:-0}" = 0 ] || { echo "start went wrong"; exit "$STUB_SIB_START_RC"; }
            echo "  ✓ Collie is running · v1.27.0"
            ;;
        status)
            mux=$(sed -n 's/^COLLIE_MUX=//p' "$sibenv" 2>/dev/null | tail -n 1)
            port=$(sed -n 's/^COLLIE_PORT=//p' "$sibenv" 2>/dev/null | tail -n 1)
            crew=solo
            if [ -f "$marker" ]; then crew=peer; fi
            # A member sees the lead in its census, with the lead's own program: it must not be read as the member's own
            census=
            if [ -f "$marker" ]; then census=',"census":{"members":[{"role":"lead","version":"0.0.1","mux":"zz-lead-program"}]}'; fi
            printf '{"running":true,"version":"1.27.0","instance":"%s","port":%s,"mux":"%s","localUrl":"http://127.0.0.1:%s","phoneUrl":null,"crew":"%s","pairedDevices":0%s}\n' \
                "$inst" "${port:-0}" "${STUB_SIB_MUX_REPORT:-$mux}" "${port:-0}" "$crew" "$census"
            ;;
        crew)
            if [ "$2" = join ]; then
                [ "${STUB_JOIN_RC:-0}" = 0 ] || { echo "could not join: the token sekrettoken0123456789sekrettoken0123456789.abcdef is not accepted"; exit 1; }
                # the token comes from the file named with @, the way the real command reads it
                tokenfile=
                for word in "$@"; do case $word in @*) tokenfile=${word#@} ;; esac; done
                [ "$(cat "$tokenfile" 2>/dev/null)" = "$STUB_INVITE_TOKEN" ] || { echo "the invite file does not hold the token"; exit 1; }
                echo "join: token ok" >>"$STUB_LOG"
                echo joined >"$marker"
                echo "✓ joined the crew"
            fi
            ;;
    esac
    exit 0
fi
case $1 in
    version)
        # What the installed program says: the version the (stub) installer laid down last, else STUB_COLLIE_VERSION, else a Dogr
        # build (so the cases that are not about the switch see a Collie that is left as it is). The real one prints "<version>+<build>".
        v=$(cat "$HOME/.collie-version" 2>/dev/null || echo "${STUB_COLLIE_VERSION:-1.33.1-dogr.34}")
        echo "$v+6ebde723db"
        ;;
    start | restart)
        [ "${STUB_START_RC:-0}" = 0 ] || { echo "start went wrong"; exit "$STUB_START_RC"; }
        echo "  ✓ Collie is running · v1.27.0"
        # Like the real Collie: a multiplexer named in the environment is written to the .env, unless the .env names one already.
        if [ -n "${COLLIE_MUX:-}" ] && ! grep -q '^COLLIE_MUX=' "$HOME/.config/collie/.env" 2>/dev/null; then
            mkdir -p "$HOME/.config/collie"
            # The real Collie keeps its .env private too (it holds settings that are not for others).
            (umask 077; echo "COLLIE_MUX=$COLLIE_MUX" >>"$HOME/.config/collie/.env")
        fi
        if [ -n "${STUB_SETUP:-}" ]; then
            echo "  setup: $STUB_SETUP"
            echo "    fix: do the thing it says"
        fi
        # A tailnet without HTTPS certificates: the finding goes away once the .env says http. With
        # STUB_IGNORE_ENV Collie still reports it on `start` but is quiet after `restart`, yet keeps
        # giving the https address (the setting was not really picked up).
        if [ "${STUB_NO_CERTS:-0}" = 1 ] && ! grep -q '^COLLIE_SERVE_MODE=http$' "$HOME/.config/collie/.env" 2>/dev/null \
            && ! { [ "$1" = restart ] && [ "${STUB_IGNORE_ENV:-0}" = 1 ]; }; then
            echo "  setup: HTTPS certificates are off for your tailnet"
            echo "    fix: turn on HTTPS in the admin console, or use COLLIE_SERVE_MODE=http"
        fi
        ;;
    status)
        phone=$STUB_PHONE_JSON
        if [ "${STUB_NO_CERTS:-0}" = 1 ] && [ "${STUB_IGNORE_ENV:-0}" != 1 ] && grep -q '^COLLIE_SERVE_MODE=http$' "$HOME/.config/collie/.env" 2>/dev/null; then
            phone='"http://mb17.headnet.example:8787"'
        fi
        # Behind the operator's own front door (COLLIE_SKIP_SERVE=1) the phone's address is COLLIE_PUBLIC_URL.
        if [ "${STUB_IGNORE_ENV:-0}" != 1 ] && grep -q '^COLLIE_SKIP_SERVE=1' "$HOME/.config/collie/.env" 2>/dev/null; then
            phone="\"$(sed -n 's/^COLLIE_PUBLIC_URL=//p' "$HOME/.config/collie/.env" | tail -n 1)\""
        fi
        # The .env wins over the environment, as in the real Collie; STUB_MUX_REPORT forces what it reports.
        mux=$(sed -n 's/^COLLIE_MUX=//p' "$HOME/.config/collie/.env" 2>/dev/null | tail -n 1)
        : "${mux:=${COLLIE_MUX:-herdr-core}}"
        # A lead with a member lists it in its census, with the member's own program (and the same key names as the lead's own)
        census=
        if ls "$HOME"/.stub-joined-* >/dev/null 2>&1; then census=',"census":{"members":[{"role":"peer","version":"0.0.1","mux":"zz-member-program"}]}'; fi
        printf '{"running":true,"version":"1.27.0","instance":"default","port":8787,"mux":"%s","localUrl":"%s","phoneUrl":%s,"crew":"%s","pairedDevices":0%s}\n' \
            "${STUB_MUX_REPORT:-$mux}" "$STUB_LOCAL_URL" "$phone" "${STUB_LEAD_CREW:-solo}" "$census"
        ;;
    crew)
        # `collie crew invite` on the first Collie: the token goes to standard output (one line), the notices to standard error.
        if [ "$2" = invite ]; then
            if [ "${STUB_INVITE_RC:-0}" != 0 ]; then
                echo "could not make an invite for sekrettoken0123456789sekrettoken0123456789.abcdef" >&2
                exit "$STUB_INVITE_RC"
            fi
            echo "Collie restarts to take the new member in." >&2
            echo "$STUB_INVITE_TOKEN"
        fi
        ;;
    push-keys)
        # What the real one does (shapes from collie/cli/push-keys.ts): STUB_PUSH_KEYS=new writes the key pair into the .env, and
        # refuses when the .env has both already; STUB_PUSH_KEYS=fail breaks. Left unset it refuses the way a Herdr-managed install
        # does, where the keys sit in a file this script cannot see, so every other case runs as it did before this step existed.
        envf=$HOME/.config/collie/.env
        have=0
        if grep -q '^COLLIE_VAPID_PUBLIC=' "$envf" 2>/dev/null && grep -q '^COLLIE_VAPID_PRIVATE=' "$envf" 2>/dev/null; then have=1; fi
        if [ "${STUB_PUSH_KEYS:-hidden}" = fail ]; then
            echo "✗ could not write $envf"
            exit 1
        fi
        if [ "${STUB_PUSH_KEYS:-hidden}" != new ] || [ "$have" = 1 ]; then
            echo "✗ push keys are already configured in $envf" >&2
            echo "  Replacing them invalidates EVERY existing subscription: each device must open Collie and" >&2
            echo "  If that's what you want: \`collie push-keys --force\`." >&2
            exit 1
        fi
        mkdir -p "$HOME/.config/collie"
        (umask 077; printf 'COLLIE_VAPID_PUBLIC=stub-public\nCOLLIE_VAPID_PRIVATE=stub-private\n' >>"$envf")
        echo "✓ wrote COLLIE_VAPID_PUBLIC / _PRIVATE to $envf (mode 600)"
        echo "  subject: mailto:push@collie.invalid (default — pass one to set your own)"
        echo ""
        echo "Next:"
        echo "  1. collie restart"
        echo "  2. On your phone: open Collie → Settings → enable notifications"
        echo "  3. collie push test"
        ;;
    pair)
        echo "ABCD2345"
        echo ""
        echo "  single-use · expires 2026-11-10T11:00:00.000Z (10 minutes)"
        [ "${STUB_NO_QR:-0}" = 1 ] && echo "  No QR: the bridge URL is unknown, see the note above; the code above still works."
        ;;
esac
exit 0
EOF

# The installer Collie's real installer is replaced by: it puts the stub `collie` where the real one goes.
cat >"$STUBS/installer.sh" <<'EOF'
#!/bin/sh
cat >/dev/null
[ "${STUB_INSTALLER_FAIL:-0}" = 1 ] && { echo "installer broke"; exit 1; }
echo "installer ran tag=${COLLIE_TAG:-none} repo=${COLLIE_UPDATE_REPO:-none}" >>"$STUB_LOG"
# A pinned tag is the version the program says afterwards (STUB_INSTALLER_KEEP_VERSION=1: an installer that changes nothing).
if [ -n "${COLLIE_TAG:-}" ] && [ "${STUB_INSTALLER_KEEP_VERSION:-0}" != 1 ]; then echo "${COLLIE_TAG#v}" >"$HOME/.collie-version"; fi
case ${STUB_INSTALLER_BIG:-0} in
    1) curl -fsSL -o "$HOME/big.bin" https://example.test/big.bin || exit 1 ;;
    2) curl -fsSL --retry 3 https://example.test/big.bin -o "$HOME/big.bin" || exit 1 ;;
esac
mkdir -p "$HOME/.local/bin"
cp "$STUB_REAL_COLLIE" "$HOME/.local/bin/collie"
chmod +x "$HOME/.local/bin/collie"
EOF
# hc (herdr-core): `hc server start` starts the core, and starting twice is fine, as in the real one.
cat >"$STUBS/hc" <<'EOF'
#!/bin/sh
echo "hc $*" >>"$STUB_LOG"
[ "${STUB_HC_START_RC:-0}" = 0 ] || { echo "could not start"; exit "$STUB_HC_START_RC"; }
echo '{"core":{"id":"x"},"pid":1,"version":"0.1.19"}'
EOF

# dgrn (dogr-backend): checks `--version` (must begin with `dgrn `) and runs `server start`.
cat >"$STUBS/dgrn" <<'EOF'
#!/bin/sh
echo "$0 $*" >>"$STUB_LOG"
case $1 in
    --version) echo "dgrn 0.1.23-d2" ;;
    server)
        [ "${STUB_DGRN_START_RC:-0}" = 0 ] || { echo "could not start"; exit "$STUB_DGRN_START_RC"; }
        echo '{"core":{"id":"d"},"pid":2,"version":"0.1.23-d2"}'
        ;;
esac
exit 0
EOF

# fake-dgrn: an unrelated tool that happens to share the `dgrn` name on PATH.
cat >"$STUBS/fake-dgrn" <<'EOF'
#!/bin/sh
echo "fake-dgrn $*" >>"$STUB_LOG"
case $1 in
    --version) echo "dragon 1.0" ;;
esac
exit 0
EOF

# herdr: `herdr status server` says whether the server runs (STUB_HERDR_RUNNING=1), in the words of the real one.
cat >"$STUBS/herdr" <<'EOF'
#!/bin/sh
echo "herdr $*" >>"$STUB_LOG"
if [ "${STUB_HERDR_RUNNING:-0}" = 1 ]; then
    echo "status: running"
else
    echo "status: not running"
    echo "socket: /home/x/.config/herdr/herdr.sock"
fi
EOF

# rex (Superlogical's terminal server): `rex server start` starts the server and is fine when it runs already, as in the real one
# (STUB_REX_START_RC makes it fail).
cat >"$STUBS/rex" <<'EOF'
#!/bin/sh
echo "rex $*" >>"$STUB_LOG"
case "$1 $2" in
    "server start")
        [ "${STUB_REX_START_RC:-0}" = 0 ] || { echo "could not start the server"; exit "$STUB_REX_START_RC"; }
        echo "server running"
        ;;
esac
exit 0
EOF

# ifconfig (macOS and older Linux): the computer's addresses. STUB_IFCONFIG_MODE: one (a home network address, the default),
# two (a second private address on another interface), none (nothing a phone could reach). Every mode also lists addresses
# that must never be offered: loopback, link-local, Tailscale and Docker.
cat >"$STUBS/ifconfig" <<'EOF'
#!/bin/sh
echo "lo0: flags=8049<UP,LOOPBACK,RUNNING,MULTICAST> mtu 16384"
echo "	inet 127.0.0.1 netmask 0xff000000"
echo "en0: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500"
echo "	inet 169.254.57.68 netmask 0xffff0000 broadcast 169.254.255.255"
echo "	inet6 fe80::1c2b:3d4e:5f60:7182%en0 prefixlen 64 secured scopeid 0xb"
case ${STUB_IFCONFIG_MODE:-one} in
    one | two) echo "	inet 192.168.1.20 netmask 0xffffff00 broadcast 192.168.1.255" ;;
esac
echo "utun0: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST> mtu 1280"
echo "	inet 100.64.0.7 --> 100.64.0.7 netmask 0xffffffff"
echo "docker0: flags=4099<UP,BROADCAST,MULTICAST> mtu 1500"
echo "	inet 172.17.0.1 netmask 0xffff0000 broadcast 172.17.255.255"
case ${STUB_IFCONFIG_MODE:-one} in
    two)
        echo "en11: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500"
        echo "	inet 10.0.0.1 netmask 0xffffff00 broadcast 10.0.0.255"
        ;;
esac
EOF
# ip (Linux): the same idea in the words of `ip -o -4 addr show scope global`.
cat >"$STUBS/ip" <<'EOF'
#!/bin/sh
echo "2: eth0    inet 192.168.1.30/24 brd 192.168.1.255 scope global dynamic eth0\       valid_lft 86389sec"
echo "3: docker0    inet 172.17.0.1/16 brd 172.17.255.255 scope global docker0\       valid_lft forever"
EOF

# The installers of the two: each puts its stub where the real one goes.
cat >"$STUBS/hc-installer.sh" <<'EOF'
#!/bin/sh
cat >/dev/null
[ "${STUB_MUX_INSTALLER_FAIL:-0}" = 1 ] && { echo "installer broke"; exit 1; }
echo "hc installer ran" >>"$STUB_LOG"
mkdir -p "$HOME/.local/bin"
cp "$STUB_HC" "$HOME/.local/bin/hc"
chmod +x "$HOME/.local/bin/hc"
EOF
cat >"$STUBS/dgrn-installer.sh" <<'EOF'
#!/bin/sh
cat >/dev/null
[ "${STUB_MUX_INSTALLER_FAIL:-0}" = 1 ] && { echo "installer broke"; exit 1; }
echo "dgrn installer ran" >>"$STUB_LOG"
mkdir -p "$HOME/.local/bin"
cp "$STUB_DGRN" "$HOME/.local/bin/dgrn"
chmod +x "$HOME/.local/bin/dgrn"
EOF
cat >"$STUBS/herdr-installer.sh" <<'EOF'
#!/bin/sh
cat >/dev/null
[ "${STUB_MUX_INSTALLER_FAIL:-0}" = 1 ] && { echo "installer broke"; exit 1; }
echo "herdr installer ran" >>"$STUB_LOG"
mkdir -p "$HOME/.local/bin"
cp "$STUB_HERDR" "$HOME/.local/bin/herdr"
chmod +x "$HOME/.local/bin/herdr"
EOF
# uname: reports the system the case asks for (STUB_OS, STUB_ARCH) and the real one otherwise, so the macOS and Linux
# branches of setup.sh can both be tried on either.
REAL_UNAME=$(command -v uname)
cat >"$STUBS/uname" <<EOF
#!/bin/sh
case \$1 in
    -s) echo "\${STUB_OS:-\$("$REAL_UNAME" -s)}" ;;
    -m) echo "\${STUB_ARCH:-\$("$REAL_UNAME" -m)}" ;;
    *) exec "$REAL_UNAME" "\$@" ;;
esac
EOF

# tailcat: the key commands of the real one (STUB_GENKEY_FAILS: how many times making a key fails first, the way the
# real one does when it cannot pick a relay region).
cat >"$STUBS/tailcat" <<'EOF'
#!/bin/sh
echo "tailcat $*" >>"$STUB_LOG"
case $1 in
    version) echo "v0.7.0" ;;
    genkey)
        case " $* " in
            *" --list "*) cat "$HOME/.stubkeys" 2>/dev/null ;;
            *)
                n=$(cat "$HOME/.stubgenkey" 2>/dev/null || echo 0)
                if [ "$n" -lt "${STUB_GENKEY_FAILS:-0}" ]; then
                    echo $((n + 1)) >"$HOME/.stubgenkey"
                    echo "couldn't determine the closest DERP region; specify --region" >&2
                    exit 1
                fi
                echo herdogr >>"$HOME/.stubkeys"
                echo "# wrote file to $HOME/keys/herdogr.private.json" >&2
                echo "$STUB_TC_ADDRESS"
                ;;
        esac
        ;;
esac
exit 0
EOF

# brew: `install` puts the stub tailcat next to it, where the sandbox PATH finds it.
cat >"$STUBS/brew" <<'EOF'
#!/bin/sh
echo "brew $*" >>"$STUB_LOG"
[ "${STUB_BREW_FAIL:-0}" = 1 ] && { echo "brew broke"; exit 1; }
case $1 in
    install) cp "$STUB_TAILCAT" "${0%/*}/tailcat"; chmod +x "${0%/*}/tailcat" ;;
esac
exit 0
EOF

# nc: the check that something listens on the SSH port. STUB_SSHD=down: nothing does.
cat >"$STUBS/nc" <<'EOF'
#!/bin/sh
echo "nc $*" >>"$STUB_LOG"
[ "${STUB_SSHD:-up}" = down ] && exit 1
exit 0
EOF

# ssh-keygen: only `-lf FILE -E sha256`, which prints the fingerprint of the host key. STUB_SSH_FP is what it says after SHA256:
# (43 characters, with a + and a / in them like a real one).
cat >"$STUBS/ssh-keygen" <<'EOF'
#!/bin/sh
echo "ssh-keygen $*" >>"$STUB_LOG"
echo "256 SHA256:${STUB_SSH_FP:-Ab+cdEFgh/ijKLmnoPQrstUVwxYZ0123456789abcde} root@stub (ED25519)"
EOF

# launchctl and systemctl: a service that starts prints its address into the log file, the way `tailcat serve` does.
# STUB_TC_NO_ADDRESS: it runs but prints none. STUB_LAUNCH_FAIL: starting it fails.
cat >"$STUBS/launchctl" <<'EOF'
#!/bin/sh
echo "launchctl $*" >>"$STUB_LOG"
# The line the iroh service prints into its log once it listens, the way 'dumbpipe listen-tcp' does it. STUB_IR_NO_TICKET: it
# prints none. STUB_IR_RELAY_WARN: it could not reach its relay. STUB_IR_LOG_TICKET: it prints a ticket of another key.
iroh_log() {
    [ "${STUB_IR_NO_TICKET:-0}" = 1 ] && return 0
    mkdir -p "$HOME/.local/state/dogr"
    {
        echo "Forwarding incoming requests to '127.0.0.1:8787'."
        if [ "${STUB_IR_RELAY_WARN:-0}" = 1 ]; then echo "Warning: Failed to connect to the home relay"; fi
        echo "To connect, use e.g.:"
        echo "dumbpipe connect-tcp ${STUB_IR_LOG_TICKET:-$STUB_IR_TICKET}"
    } >>"$HOME/.local/state/dogr/iroh.log"
}
case $1 in
    bootstrap)
        [ "${STUB_LAUNCH_FAIL:-0}" = 1 ] && { echo "bootstrap failed"; exit 5; }
        case "$*" in *dev.dogr.iroh*) iroh_log; exit 0 ;; esac
        if [ "${STUB_TC_NO_ADDRESS:-0}" != 1 ]; then
            mkdir -p "$HOME/.local/state/dogr"
            echo "# Server listening with saved key \"herdogr\": $STUB_TC_ADDRESS" >>"$HOME/.local/state/dogr/tailcat.log"
        fi
        ;;
esac
exit 0
EOF
cat >"$STUBS/systemctl" <<'EOF'
#!/bin/sh
echo "systemctl $*" >>"$STUB_LOG"
# The line the iroh service prints into its log once it listens, the way 'dumbpipe listen-tcp' does it. STUB_IR_NO_TICKET: it
# prints none. STUB_IR_RELAY_WARN: it could not reach its relay. STUB_IR_LOG_TICKET: it prints a ticket of another key.
iroh_log() {
    [ "${STUB_IR_NO_TICKET:-0}" = 1 ] && return 0
    mkdir -p "$HOME/.local/state/dogr"
    {
        echo "Forwarding incoming requests to '127.0.0.1:8787'."
        if [ "${STUB_IR_RELAY_WARN:-0}" = 1 ]; then echo "Warning: Failed to connect to the home relay"; fi
        echo "To connect, use e.g.:"
        echo "dumbpipe connect-tcp ${STUB_IR_LOG_TICKET:-$STUB_IR_TICKET}"
    } >>"$HOME/.local/state/dogr/iroh.log"
}
case " $* " in
    *" restart "*)
        [ "${STUB_LAUNCH_FAIL:-0}" = 1 ] && { echo "restart failed"; exit 5; }
        case "$*" in *dogr-iroh*) iroh_log; exit 0 ;; esac
        if [ "${STUB_TC_NO_ADDRESS:-0}" != 1 ]; then
            mkdir -p "$HOME/.local/state/dogr"
            echo "# Server listening with saved key \"herdogr\": $STUB_TC_ADDRESS" >>"$HOME/.local/state/dogr/tailcat.log"
        fi
        ;;
esac
exit 0
EOF

# dumbpipe: the commands setup.sh uses. generate-ticket answers STUB_IR_TICKET after checking that a key of the right length came
# in IROH_SECRET (the real one derives the ticket from the key); the log is the only place the key could leak to, so only its
# length is written down.
cat >"$STUBS/dumbpipe" <<'EOF'
#!/bin/sh
case $1 in
    generate-ticket) echo "dumbpipe generate-ticket (key of ${#IROH_SECRET} characters)" >>"$STUB_LOG" ;;
    *) echo "dumbpipe $*" >>"$STUB_LOG" ;;
esac
case $1 in
    --version) echo "dumbpipe 0.40.1" ;;
    generate-ticket)
        [ "${#IROH_SECRET}" = 64 ] || { echo "no usable key" >&2; exit 1; }
        echo "$STUB_IR_TICKET"
        ;;
    listen-tcp)
        case " $* " in
            *" --help "*) [ "${STUB_IR_NO_ALPN:-0}" = 1 ] || echo "      --custom-alpn <CUSTOM_ALPN>" ;;
        esac
        ;;
esac
exit 0
EOF
# An older dumbpipe, the kind that speaks an older iroh.
sed 's/0\.40\.1/0.39.0/' "$STUBS/dumbpipe" >"$STUBS/dumbpipe-old"
# A dumbpipe that also has the --relay option (the pinned build): its help lists the option.
sed 's|echo "      --custom-alpn <CUSTOM_ALPN>"|echo "      --custom-alpn <CUSTOM_ALPN>"; echo "      --relay <URL>"|' "$STUBS/dumbpipe" >"$STUBS/dumbpipe-relay"

# cargo: 'cargo install --root DIR ...' puts the relay-capable dumbpipe into DIR/bin, the way the real build does.
# STUB_CARGO_FAIL=1: the build fails.
cat >"$STUBS/cargo" <<'EOF'
#!/bin/sh
echo "cargo $*" >>"$STUB_LOG"
[ "${STUB_CARGO_FAIL:-0}" = 1 ] && exit 1
root=
while [ $# -gt 0 ]; do
    case $1 in --root) root=$2; shift ;; esac
    shift
done
mkdir -p "$root/bin"
cp "$STUB_DUMBPIPE_RELAY" "$root/bin/dumbpipe"
chmod +x "$root/bin/dumbpipe"
exit 0
EOF

# The dumbpipe release the script downloads: a tarball with the stub inside, stored as ./dumbpipe the way the real one is.
IR_TICKET_OK=endpointacpwdg42u6uxy4csspq574kv4hewclaizzi7qyfqx6qn7gsvv7ihkaa
IR_ID=9f619b9aa7a97c705293e1dff155e1c9612c08ce51f860b0bfa0df9a55afd075
IR_TICKET_OTHER=endpointabaq7rmj4blwmphmqpwb4mbcorzzbcpvr2dw3zb46qcnrldmmm5gcaa
IRDIR=$ROOT/irrelease
mkdir -p "$IRDIR/pack"
cp "$STUBS/dumbpipe" "$IRDIR/pack/dumbpipe"
chmod +x "$IRDIR/pack/dumbpipe"
(cd "$IRDIR/pack" && tar czf ../dumbpipe.tar.gz ./dumbpipe)
if command -v sha256sum >/dev/null 2>&1; then IRSUM=$(sha256sum "$IRDIR/dumbpipe.tar.gz" | awk '{print $1}'); else IRSUM=$(shasum -a 256 "$IRDIR/dumbpipe.tar.gz" | awk '{print $1}'); fi

# The tailcat release the Linux branch downloads: a tarball with the stub inside, and a checksum file that names it for
# every architecture (plus a wrong one for the case about a mismatch).
TC_ADDRESS=tc$(awk 'BEGIN { for (i = 0; i < 152; i++) printf "a" }')
TCDIR=$ROOT/tcrelease
mkdir -p "$TCDIR/pack"
cp "$STUBS/tailcat" "$TCDIR/pack/tailcat"
chmod +x "$TCDIR/pack/tailcat"
(cd "$TCDIR/pack" && tar czf ../tailcat.tar.gz tailcat)
if command -v sha256sum >/dev/null 2>&1; then TCSUM=$(sha256sum "$TCDIR/tailcat.tar.gz" | awk '{print $1}'); else TCSUM=$(shasum -a 256 "$TCDIR/tailcat.tar.gz" | awk '{print $1}'); fi
BADSUM=0000000000000000000000000000000000000000000000000000000000000000
for arch in amd64 arm64 armv7; do
    echo "$TCSUM  tailcat_0.7.0_linux_$arch.tar.gz" >>"$TCDIR/checksums.txt"
    echo "$BADSUM  tailcat_0.7.0_linux_$arch.tar.gz" >>"$TCDIR/badsums.txt"
done
echo "$BADSUM  tailcat_0.7.0_windows_amd64.zip" >>"$TCDIR/checksums.txt"

chmod +x "$STUBS/curl" "$STUBS/collie" "$STUBS/installer.sh" "$STUBS/hc" "$STUBS/dgrn" "$STUBS/fake-dgrn" "$STUBS/herdr" "$STUBS/hc-installer.sh" "$STUBS/dgrn-installer.sh" "$STUBS/herdr-installer.sh" "$STUBS/rex" "$STUBS/ifconfig" "$STUBS/ip" "$STUBS/uname" "$STUBS/tailcat" "$STUBS/brew" "$STUBS/nc" "$STUBS/ssh-keygen" "$STUBS/launchctl" "$STUBS/systemctl" "$STUBS/dumbpipe" "$STUBS/dumbpipe-old" "$STUBS/dumbpipe-relay" "$STUBS/cargo"

# ---- the harness --------------------------------------------------------------------------------------------------------

# quote TEXT: TEXT as one single-quoted shell word, so a value with spaces or quotes survives being written to a file
quote() {
    printf "'"
    printf '%s' "$1" | sed "s/'/'\\\\''/g"
    printf "'"
}

# run_case NAME [WORD ...] -- SETUP_ARGS...
# Runs setup.sh in a fresh sandbox (own HOME, own PATH, nothing from the real environment) and sets
#   OUT  everything it printed, followed by a line "rc=<exit code>"
#   RC   its exit code
#   LOG  the file where the stubs wrote down every call they got
# Each WORD before "--" is one of:
#   NAME=value        an environment variable for the run (the stubs read STUB_* and setup.sh reads DOGR_*)
#   COLLIE_INSTALLED=0  a computer that has no Collie yet
#   ASK=a,b,c         what the person types at each question, in order, one answer per comma (an empty answer is a bare Enter)
#   ENVFILE=text      a Collie .env file that is already there
#   SIBENV=name|text  the .env of a second Collie (herdr.collie-NAME) that is already there, with that text
#   SIB_JOINED=name   that second Collie is a member of the crew already
#   REX_INSTALLED=1   a computer that has rex on its PATH, in a folder Collie does not look into on its own
#   REX_INSTALLED=home  a computer that has rex in ~/.local/bin only (a place Collie looks into, but not on PATH)
#   REX_INSTALLED=odd   a computer that has rex on its PATH, in a folder whose name has characters the script does not write
#   LINUX=1           a computer that lists its addresses with `ip` and has no `ifconfig`
#   TAILCAT_INSTALLED=1  a computer that has tailcat already
#   TC_KEY=1          a saved tailcat key named herdogr exists already
#   NO_BREW=1         a computer without Homebrew
#   IROH_INSTALLED=1  a computer that has dumbpipe already (IROH_INSTALLED=old: one that is too old for the phone)
#   IROH_INSTALLED=relay  a computer whose dumbpipe also has the --relay option
#   CARGO=1           a computer that has Rust's cargo (it builds the relay-capable dumbpipe)
#   IR_KEYS=1         the iroh secret key and secret name are saved already (IR_KEYS=bad: the secret key file is not a key)
#   IR_OLDLOG=1       the log of an earlier iroh service run is there, with another ticket in it
#   TC_OLDLOG=1       the log of an earlier tailcat service run is there, with another address in it
#   PIPE=1            the whole script arrives through a pipe, the way `curl ... | sh` runs it
#   CUT=1             like PIPE=1 but the download stops half way
run_case() {
    CASE=$1
    shift
    sandbox=$ROOT/case
    rm -rf "$sandbox"
    mkdir -p "$sandbox/home" "$sandbox/path"
    LOG=$sandbox/log
    : >"$LOG"
    wrapper=$sandbox/wrapper.sh
    {
        echo "export HOME=$sandbox/home"
        echo "export PATH=$sandbox/path:$BELT"
        echo "export STUB_LOG=$LOG"
        echo "export STUB_LOCAL_URL=http://127.0.0.1:8787"
        echo "export STUB_PHONE_JSON='\"https://mac.tail1234.ts.net\"'"
        echo "export STUB_INSTALLER=$STUBS/installer.sh"
        echo "export STUB_REAL_COLLIE=$STUBS/collie"
        echo "export STUB_HC_INSTALLER=$STUBS/hc-installer.sh"
        echo "export STUB_DGRN_INSTALLER=$STUBS/dgrn-installer.sh"
        echo "export STUB_HERDR_INSTALLER=$STUBS/herdr-installer.sh"
        echo "export STUB_HC=$STUBS/hc"
        echo "export STUB_DGRN=$STUBS/dgrn"
        echo "export STUB_HERDR=$STUBS/herdr"
        echo "export STUB_TAILCAT=$STUBS/tailcat"
        echo "export STUB_TC_ADDRESS=$TC_ADDRESS"
        echo "export STUB_TC_TARBALL=$TCDIR/tailcat.tar.gz"
        echo "export STUB_TC_CHECKSUMS=$TCDIR/checksums.txt"
        echo "export STUB_TC_BADSUMS=$TCDIR/badsums.txt"
        echo "export STUB_IR_TICKET=$IR_TICKET_OK"
        echo "export STUB_IR_TARBALL=$IRDIR/dumbpipe.tar.gz"
        echo "export STUB_DUMBPIPE_RELAY=$STUBS/dumbpipe-relay"
        echo "export DOGR_DUMBPIPE_SHA256=$IRSUM"
        echo "export STUB_INVITE_TOKEN=sekrettoken0123456789sekrettoken0123456789.abcdef"
        echo "export DOGR_TTY=$sandbox/tty"
        echo "export DOGR_SSH_HOST_KEY=$sandbox/hostkey.pub"
        echo "export DOGR_TRIES=2"
        echo "export DOGR_POLL_DELAY=0"
    } >"$wrapper"
    installed=1
    hc_installed=1
    dgrn_installed=0
    herdr_installed=0
    muxask=0
    rex_installed=0
    linux=0
    tc_installed=0
    tc_key=0
    no_brew=0
    tc_oldlog=0
    ir_installed=0
    ir_keys=0
    ir_oldlog=0
    cargo=0
    no_nc=0
    no_keygen=0
    no_hostkey=0
    ask=
    envfile=
    sibenvs=
    sibjoined=
    authkeys=
    mode="file"
    while [ $# -gt 0 ] && [ "$1" != "--" ]; do
        case $1 in
            COLLIE_INSTALLED=0) installed=0 ;;
            HC_INSTALLED=0) hc_installed=0 ;;
            DGRN_INSTALLED=*) dgrn_installed=${1#DGRN_INSTALLED=} ;;
            HERDR_INSTALLED=1) herdr_installed=1 ;;
            MUXASK=1) muxask=1 ;;
            REX_INSTALLED=1) rex_installed=1 ;;
            REX_INSTALLED=home) rex_installed=home ;;
            REX_INSTALLED=odd)
                rex_installed=odd
                # the folder goes first on PATH when the wrapper runs, so the word PATH stays a word here
                mkdir -p "$sandbox/odd&dir"
                # shellcheck disable=SC2016  # $PATH must reach the wrapper as text, not be expanded here
                printf 'export PATH=%s:$PATH\n' "$(quote "$sandbox/odd&dir")" >>"$wrapper"
                ;;
            LINUX=1) linux=1 ;;
            TAILCAT_INSTALLED=1) tc_installed=1 ;;
            TC_KEY=1) tc_key=1 ;;
            NO_BREW=1) no_brew=1 ;;
            TC_OLDLOG=1) tc_oldlog=1 ;;
            IROH_INSTALLED=1) ir_installed=1 ;;
            IROH_INSTALLED=old) ir_installed=old ;;
            IROH_INSTALLED=relay) ir_installed=relay ;;
            CARGO=1) cargo=1 ;;
            IR_KEYS=1) ir_keys=1 ;;
            IR_KEYS=bad) ir_keys=bad ;;
            IR_OLDLOG=1) ir_oldlog=1 ;;
            ASK=*) ask=${1#ASK=} ;;
            ENVFILE=*) envfile=${1#ENVFILE=} ;;
            SIBENV=*) sibenvs=${1#SIBENV=} ;;
            SIB_JOINED=*) sibjoined=${1#SIB_JOINED=} ;;
            AUTHKEYS=*) authkeys=${1#AUTHKEYS=} ;;
            NO_NC=1) no_nc=1 ;;
            NO_KEYGEN=1) no_keygen=1 ;;
            NO_HOSTKEY=1) no_hostkey=1 ;;
            PIPE=1) mode="pipe" ;;
            CUT=1) mode="cut" ;;
            *=*) printf 'export %s=%s\n' "${1%%=*}" "$(quote "${1#*=}")" >>"$wrapper" ;;
        esac
        shift
    done
    [ "${1:-}" = "--" ] && shift
    # Every case names the terminal program, as the app's command does, unless the case is about the question itself (MUXASK=1)
    # or names one of its own.
    if [ "$muxask" != 1 ]; then
        case " $* " in *" --mux"*) ;; *) set -- --mux herdr-core "$@" ;; esac
    fi
    echo 'exec sh "$@"' >>"$wrapper"
    cp "$STUBS/curl" "$sandbox/path/curl"
    if [ "$installed" = 1 ]; then cp "$STUBS/collie" "$sandbox/path/collie"; fi
    if [ "$hc_installed" = 1 ]; then cp "$STUBS/hc" "$sandbox/path/hc"; fi
    case $dgrn_installed in
        1) cp "$STUBS/dgrn" "$sandbox/path/dgrn" ;;
        full) cp "$STUBS/dgrn" "$sandbox/path/dogr-backend" ;;
        other) cp "$STUBS/fake-dgrn" "$sandbox/path/dgrn" ;;
        other_home)
            cp "$STUBS/fake-dgrn" "$sandbox/path/dgrn"
            mkdir -p "$sandbox/home/.local/bin"
            cp "$STUBS/dgrn" "$sandbox/home/.local/bin/dgrn"
            ;;
    esac
    if [ "$herdr_installed" = 1 ]; then cp "$STUBS/herdr" "$sandbox/path/herdr"; fi
    if [ "$rex_installed" = 1 ]; then cp "$STUBS/rex" "$sandbox/path/rex"; fi
    if [ "$rex_installed" = home ]; then
        mkdir -p "$sandbox/home/.local/bin"
        cp "$STUBS/rex" "$sandbox/home/.local/bin/rex"
    fi
    if [ "$rex_installed" = odd ]; then
        cp "$STUBS/rex" "$sandbox/odd&dir/rex"
    fi
    if [ "$linux" = 1 ]; then cp "$STUBS/ip" "$sandbox/path/ip"; else cp "$STUBS/ifconfig" "$sandbox/path/ifconfig"; fi
    for stub in uname launchctl systemctl; do cp "$STUBS/$stub" "$sandbox/path/$stub"; done
    if [ "$no_brew" != 1 ]; then cp "$STUBS/brew" "$sandbox/path/brew"; fi
    if [ "$no_nc" != 1 ]; then cp "$STUBS/nc" "$sandbox/path/nc"; fi
    if [ "$no_keygen" != 1 ]; then cp "$STUBS/ssh-keygen" "$sandbox/path/ssh-keygen"; fi
    if [ "$no_hostkey" != 1 ]; then echo "ssh-ed25519 stub" >"$sandbox/hostkey.pub"; fi
    if [ "$tc_installed" = 1 ]; then cp "$STUBS/tailcat" "$sandbox/path/tailcat"; fi
    if [ "$tc_key" = 1 ]; then echo herdogr >"$sandbox/home/.stubkeys"; fi
    if [ "$ir_installed" = 1 ]; then cp "$STUBS/dumbpipe" "$sandbox/path/dumbpipe"; fi
    if [ "$ir_installed" = old ]; then cp "$STUBS/dumbpipe-old" "$sandbox/path/dumbpipe"; fi
    if [ "$ir_installed" = relay ]; then cp "$STUBS/dumbpipe-relay" "$sandbox/path/dumbpipe"; fi
    if [ "$cargo" = 1 ]; then cp "$STUBS/cargo" "$sandbox/path/cargo"; fi
    if [ "$ir_keys" != 0 ]; then
        mkdir -p "$sandbox/home/.config/dogr/iroh"
        echo aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa >"$sandbox/home/.config/dogr/iroh/secret"
        echo bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb >"$sandbox/home/.config/dogr/iroh/alpn"
        if [ "$ir_keys" = bad ]; then echo "not a key" >"$sandbox/home/.config/dogr/iroh/secret"; fi
    fi
    if [ "$ir_oldlog" = 1 ]; then
        mkdir -p "$sandbox/home/.local/state/dogr"
        echo "dumbpipe connect-tcp $IR_TICKET_OTHER" >"$sandbox/home/.local/state/dogr/iroh.log"
    fi
    if [ "$tc_oldlog" = 1 ]; then
        mkdir -p "$sandbox/home/.local/state/dogr"
        echo "# Server listening with saved key \"herdogr\": tc$(awk 'BEGIN { for (i = 0; i < 152; i++) printf "b" }')" >"$sandbox/home/.local/state/dogr/tailcat.log"
    fi
    # With no ASK there is no terminal at all: DOGR_TTY keeps pointing at a file that does not exist.
    if [ -n "$ask" ]; then printf '%s\n' "$ask" | tr ',' '\n' >"$sandbox/tty"; fi
    if [ -n "$authkeys" ]; then
        mkdir -p "$sandbox/home/.ssh"
        printf '%s\n' "$authkeys" >"$sandbox/home/.ssh/authorized_keys"
        chmod 644 "$sandbox/home/.ssh/authorized_keys"
    fi
    if [ -n "$envfile" ]; then
        mkdir -p "$sandbox/home/.config/collie"
        printf '%s\n' "$envfile" >"$sandbox/home/.config/collie/.env"
    fi
    if [ -n "$sibenvs" ]; then
        mkdir -p "$sandbox/home/.config/herdr/plugins/config/herdr.collie-${sibenvs%%|*}"
        printf '%s\n' "${sibenvs#*|}" >"$sandbox/home/.config/herdr/plugins/config/herdr.collie-${sibenvs%%|*}/.env"
    fi
    if [ -n "$sibjoined" ]; then echo joined >"$sandbox/home/.stub-joined-collie-$sibjoined"; fi
    case $mode in
        file) OUT=$(
            env -i /bin/sh "$wrapper" "$SETUP" "$@" 2>&1 </dev/null
            echo "rc=$?"
        ) ;;
        pipe) OUT=$(
            cat "$SETUP" | env -i /bin/sh "$wrapper" -s -- "$@" 2>&1
            echo "rc=$?"
        ) ;;
        cut) OUT=$(
            head -n $(($(grep -c '' "$SETUP") / 2)) "$SETUP" | env -i /bin/sh "$wrapper" -s -- "$@" 2>&1
            echo "rc=$?"
        ) ;;
    esac
    RC=$(printf '%s\n' "$OUT" | sed -n 's/^rc=//p' | tail -n 1)
}

ok() { PASS=$((PASS + 1)); }
bad() {
    FAIL=$((FAIL + 1))
    echo "FAIL [$CASE] $1"
    echo "---- output ----"
    printf '%s\n' "$OUT" | sed 's/^/    /'
    echo "---- calls ----"
    sed 's/^/    /' "$LOG"
    echo "----------------"
}

# expect_rc N
expect_rc() { if [ "$RC" = "$1" ]; then ok; else bad "exit code was $RC, wanted $1"; fi; }
# expect_out TEXT / expect_no_out TEXT: the output has / lacks that text
expect_out() { if printf '%s\n' "$OUT" | grep -qF -- "$1"; then ok; else bad "output lacks: $1"; fi; }
expect_no_out() { if printf '%s\n' "$OUT" | grep -qF -- "$1"; then bad "output has: $1"; else ok; fi; }
# expect_called TEXT / expect_not_called TEXT: the stubs saw / never saw a call that has that text
expect_called() { if grep -qF -- "$1" "$LOG"; then ok; else bad "no call: $1"; fi; }
expect_not_called() { if grep -qF -- "$1" "$LOG"; then bad "unexpected call: $1"; else ok; fi; }
# expect_env TEXT / expect_no_env: Collie's .env in the sandbox has / lacks that text
expect_env() { if grep -qF -- "$1" "$sandbox/home/.config/collie/.env" 2>/dev/null; then ok; else bad ".env lacks: $1"; fi; }
expect_no_env() { if grep -qF -- "$1" "$sandbox/home/.config/collie/.env" 2>/dev/null; then bad ".env has: $1"; else ok; fi; }
# expect_env_line / expect_no_env_line: the .env has / lacks a whole line that is exactly TEXT
expect_env_line() { if grep -qxF -- "$1" "$sandbox/home/.config/collie/.env" 2>/dev/null; then ok; else bad ".env has no line: $1"; fi; }
expect_no_env_line() { if grep -qxF -- "$1" "$sandbox/home/.config/collie/.env" 2>/dev/null; then bad ".env has the line: $1"; else ok; fi; }
# expect_file / expect_no_file PATH: a file (path relative to the sandbox home) exists / does not
expect_file() { if [ -e "$sandbox/home/$1" ]; then ok; else bad "no file in the home folder: $1"; fi; }
expect_no_file() { if [ -e "$sandbox/home/$1" ]; then bad "unexpected file in the home folder: $1"; else ok; fi; }
# expect_file_has PATH TEXT: that file has that text
expect_file_has() { if grep -qF -- "$2" "$sandbox/home/$1" 2>/dev/null; then ok; else bad "home folder file $1 lacks: $2"; fi; }
# expect_file_lacks PATH TEXT: that file does not have that text
expect_file_lacks() { if grep -qF -- "$2" "$sandbox/home/$1" 2>/dev/null; then bad "home folder file $1 has: $2"; else ok; fi; }
# expect_mode PATH MODE: that file or folder (path relative to the sandbox home) has exactly that permission, for example 600
expect_mode() {
    if [ -n "$(find "$sandbox/home/$1" -maxdepth 0 -perm "$2" 2>/dev/null)" ]; then ok; else bad "$1 does not have mode $2"; fi
}
# expect_plist_valid: the launchd file the script wrote is a valid property list (checked where the system has plutil)
expect_plist_valid() {
    command -v plutil >/dev/null 2>&1 || return 0
    if plutil -lint "$sandbox/home/$PLIST" >/dev/null 2>&1; then ok; else bad "the launchd file is not a valid property list"; fi
}
# expect_count TEXT N: the stubs saw exactly N calls that have that text
expect_count() {
    n=$(grep -cF -- "$1" "$LOG")
    if [ "$n" = "$2" ]; then ok; else bad "$n calls with '$1', wanted $2"; fi
}
# expect_order A B: the first call with A comes before the first call with B
expect_order() {
    a=$(grep -nF -- "$1" "$LOG" | head -n 1 | cut -d: -f1)
    b=$(grep -nF -- "$2" "$LOG" | head -n 1 | cut -d: -f1)
    if [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]; then ok; else bad "'$1' (line ${a:-none}) is not before '$2' (line ${b:-none})"; fi
}

# ---- the cases ----------------------------------------------------------------------------------------------------------

# The usual road: Collie is installed, everything answers.
run_case "happy path" -- --tailscale --yes
expect_rc 0
expect_called "collie start"
expect_called "collie status --json"
expect_called "health http://127.0.0.1:8787/api/health"
expect_called "health https://mac.tail1234.ts.net/api/health"
expect_called "collie pair"
expect_order "collie start" "collie status --json"
expect_order "collie status --json" "health http://127.0.0.1:8787"
expect_order "health https://mac.tail1234.ts.net" "collie pair"
expect_not_called "download"
expect_out "ABCD2345"
expect_out "10 minutes"
expect_no_out "warning:"

# A second run does not install again and still ends the same way.
run_case "run twice" -- --tailscale --yes
expect_rc 0
expect_not_called "installer ran"

# --dry-run changes nothing: not even a call to start or pair.
run_case "dry run" -- --tailscale --dry-run
expect_rc 0
expect_out "This will:"
expect_out "Dry run: nothing was changed."
expect_not_called "collie start"
expect_not_called "collie pair"

# The same, on a computer that has no Collie: nothing is downloaded either.
run_case "dry run without collie" COLLIE_INSTALLED=0 -- --tailscale --dry-run
expect_rc 0
expect_out "Install the Dogr build of Collie"
expect_not_called "download"

# Without Collie: the installer is fetched to a file, run, and the rest follows.
run_case "install first" COLLIE_INSTALLED=0 -- --tailscale --yes
expect_rc 0
expect_called "download https://raw.githubusercontent.com/mithyer/collie/v1.33.1-dogr.34/scripts/install.sh"
expect_called "installer ran tag=v1.33.1-dogr.34 repo=mithyer/collie"
expect_order "installer ran" "collie start"
expect_called "collie pair"
expect_out "Install the Dogr build of Collie (v1.33.1-dogr.34 from mithyer/collie)"
expect_not_called "colliepwa"

# The release can be pinned and the installer address replaced.
run_case "pinned tag and address" COLLIE_INSTALLED=0 DOGR_COLLIE_TAG=v1.27.0 DOGR_COLLIE_INSTALL_URL=https://example.test/i.sh -- --tailscale --yes
expect_rc 0
expect_called "download https://example.test/i.sh"
expect_called "installer ran tag=v1.27.0 repo=mithyer/collie"

# The repository the Dogr build comes from can be replaced; the download address follows it.
run_case "other repository" COLLIE_INSTALLED=0 DOGR_COLLIE_REPO=someone/collie -- --tailscale --yes
expect_rc 0
expect_called "download https://raw.githubusercontent.com/someone/collie/v1.33.1-dogr.34/scripts/install.sh"
expect_called "installer ran tag=v1.33.1-dogr.34 repo=someone/collie"

# The phone app names the Dogr build of Collie it recommends (--collie). It replaces the pinned tag, in the plan, in the address of
# Collie's installer and in the tag the installer is given.
run_case "collie build from the app" COLLIE_INSTALLED=0 -- --tailscale --collie 1.29.0-dogr.3 --yes
expect_rc 0
expect_called "download https://raw.githubusercontent.com/mithyer/collie/v1.29.0-dogr.3/scripts/install.sh"
expect_called "installer ran tag=v1.29.0-dogr.3 repo=mithyer/collie"
expect_out "Install the Dogr build of Collie (v1.29.0-dogr.3 from mithyer/collie)"
expect_not_called "v1.33.1-dogr.34"
# A leading v is fine, and so is the equals sign.
run_case "collie build with a v" COLLIE_INSTALLED=0 -- --tailscale --collie v1.29.0-dogr.3 --yes
expect_rc 0
expect_called "installer ran tag=v1.29.0-dogr.3 repo=mithyer/collie"
run_case "collie build with an equals sign" COLLIE_INSTALLED=0 -- --tailscale --collie=1.29.0-dogr.3 --yes
expect_rc 0
expect_called "installer ran tag=v1.29.0-dogr.3 repo=mithyer/collie"
# The option is the more specific of the two: it wins over DOGR_COLLIE_TAG, and the installer address still follows the tag.
run_case "collie build beats the environment" COLLIE_INSTALLED=0 DOGR_COLLIE_TAG=v1.27.0 -- --tailscale --collie 1.29.0-dogr.3 --yes
expect_rc 0
expect_called "installer ran tag=v1.29.0-dogr.3 repo=mithyer/collie"
# A replaced installer address stays as it is, whatever the tag.
run_case "collie build and installer address" COLLIE_INSTALLED=0 DOGR_COLLIE_INSTALL_URL=https://example.test/i.sh -- --tailscale --collie 1.29.0-dogr.3 --yes
expect_rc 0
expect_called "download https://example.test/i.sh"
expect_called "installer ran tag=v1.29.0-dogr.3 repo=mithyer/collie"
# An upstream Collie is switched to the build the app asked for, and the plan says so.
run_case "collie build switches upstream" STUB_COLLIE_VERSION=1.27.0 -- --tailscale --collie 1.29.0-dogr.3 --yes
expect_rc 0
expect_out "It is switched to the Dogr build of Collie (v1.29.0-dogr.3 from mithyer/collie)"
expect_called "installer ran tag=v1.29.0-dogr.3 repo=mithyer/collie"
# A Dogr build that is older than the one the app asks for is updated to it: Collie is restarted, and the way back names the
# Dogr repository and the old tag (the old version stays beside the new one).
run_case "collie build updates an older dogr build" STUB_COLLIE_VERSION=1.28.0-dogr.2 -- --tailscale --collie 1.29.0-dogr.3 --yes
expect_rc 0
expect_out "Collie 1.28.0-dogr.2 (a Dogr build) is installed. It is updated to the Dogr build v1.29.0-dogr.3 (from mithyer/collie) that you asked for"
expect_out "==> Updating Collie to v1.29.0-dogr.3"
expect_called "download https://raw.githubusercontent.com/mithyer/collie/v1.29.0-dogr.3/scripts/install.sh"
expect_called "installer ran tag=v1.29.0-dogr.3 repo=mithyer/collie"
expect_out "Collie is now 1.29.0-dogr.3"
expect_out "curl -fsSL https://raw.githubusercontent.com/mithyer/collie/v1.28.0-dogr.2/scripts/install.sh | COLLIE_UPDATE_REPO=mithyer/collie COLLIE_TAG=v1.28.0-dogr.2 sh"
expect_out "==> Restarting Collie so the Dogr build runs"
expect_order "installer ran" "collie restart"
# The same x.y.z and a higher number is an update too, and numbers are compared as numbers (9 is older than 10, not newer).
run_case "collie build updates the dogr number" STUB_COLLIE_VERSION=1.29.0-dogr.9 -- --tailscale --collie 1.29.0-dogr.10 --yes
expect_rc 0
expect_out "It is updated to the Dogr build v1.29.0-dogr.10"
expect_called "installer ran tag=v1.29.0-dogr.10 repo=mithyer/collie"
# Never back: the same build, a higher number, or a higher x.y.z that is already installed is left alone.
run_case "collie build same build" STUB_COLLIE_VERSION=1.29.0-dogr.3 -- --tailscale --collie 1.29.0-dogr.3 --yes
expect_rc 0
expect_out "Collie is already installed (1.29.0-dogr.3, a Dogr build); it is left as it is."
expect_not_called "installer ran"
expect_not_called "collie restart"
run_case "collie build installed number is higher" STUB_COLLIE_VERSION=1.29.0-dogr.10 -- --tailscale --collie 1.29.0-dogr.9 --yes
expect_rc 0
expect_out "it is left as it is."
expect_not_called "installer ran"
run_case "collie build installed x.y.z is higher" STUB_COLLIE_VERSION=1.30.0-dogr.1 -- --tailscale --collie 1.29.0-dogr.3 --yes
expect_rc 0
expect_out "it is left as it is."
expect_not_called "installer ran"
expect_not_called "collie restart"
# Without the option nothing is updated: a person who runs the script by hand keeps the Collie they have.
run_case "no collie option leaves an older dogr build" STUB_COLLIE_VERSION=1.20.0-dogr.1 -- --tailscale --yes
expect_rc 0
expect_out "Collie is already installed (1.20.0-dogr.1, a Dogr build); it is left as it is."
expect_not_called "installer ran"
# A computer whose Collie says nothing that reads as a version is left alone.
run_case "collie build with an unreadable installed version" STUB_COLLIE_VERSION=unknown -- --tailscale --collie 1.29.0-dogr.3 --yes
expect_rc 0
expect_out "it is left as it is."
expect_not_called "installer ran"
# An update that fails is a warning, not the end: the old Collie stays and the rest of the setup goes on with it.
run_case "collie build update: installer fails" STUB_COLLIE_VERSION=1.28.0-dogr.2 STUB_INSTALLER_FAIL=1 -- --tailscale --collie 1.29.0-dogr.3 --yes
expect_rc 0
expect_out "could not switch Collie to the Dogr build"
expect_out "Collie 1.28.0-dogr.2 stays as it was"
expect_called "collie start"
expect_not_called "collie restart"
run_case "collie build update: nothing changed" STUB_COLLIE_VERSION=1.28.0-dogr.2 STUB_INSTALLER_KEEP_VERSION=1 -- --tailscale --collie 1.29.0-dogr.3 --yes
expect_rc 0
expect_out "Collie still says 1.28.0-dogr.2 after the switch, so it stays as it was."
expect_not_called "collie restart"
# The dry run names the update and changes nothing.
run_case "collie build update dry run" STUB_COLLIE_VERSION=1.28.0-dogr.2 -- --tailscale --collie 1.29.0-dogr.3 --dry-run
expect_rc 0
expect_out "It is updated to the Dogr build v1.29.0-dogr.3"
expect_out "Dry run: nothing was changed."
expect_not_called "download"
expect_not_called "installer ran"
# The dry run shows the build and changes nothing.
run_case "collie build dry run" COLLIE_INSTALLED=0 -- --tailscale --collie 1.29.0-dogr.3 --dry-run
expect_rc 0
expect_out "Install the Dogr build of Collie (v1.29.0-dogr.3 from mithyer/collie)"
expect_not_called "download"
# The value goes into the address of an installer that is run, so only the exact shape of a Dogr build is taken.
for bad in '1.29.0' 'latest' '1.29.0-dogr' '1.29.0-dogr.3;id' '../x' '1.29.0-dogr.3/../../x' 'v1.29.0-dogr.3 --yes' ''; do
    run_case "collie build that is not a dogr build: $bad" COLLIE_INSTALLED=0 -- --tailscale --collie "$bad" --yes
    expect_rc 1
    expect_out "unknown --collie value"
    expect_not_called "download"
    expect_not_called "installer ran"
done
run_case "collie without a value" -- --tailscale --collie
expect_rc 1
expect_out "--collie needs a value"
# The option from older builds of the app (--from iosv0.2) is read and dropped, in both spellings and in any place.
run_case "old from option" COLLIE_INSTALLED=0 -- --tailscale --from iosv0.2 --yes
expect_rc 0
expect_called "installer ran tag=v1.33.1-dogr.34 repo=mithyer/collie"
expect_no_out "Started by the Dogr app"
run_case "old from option with an equals sign" COLLIE_INSTALLED=0 -- --tailscale --from=iosv1.12.3-beta1 --yes
expect_rc 0
expect_no_out "unknown option"
run_case "old from option, then a collie build" COLLIE_INSTALLED=0 -- --tailscale --mux herdr-core --collie 1.29.0-dogr.3 --from iosv0.2 --yes
expect_rc 0
expect_called "installer ran tag=v1.29.0-dogr.3 repo=mithyer/collie"
# Without the option the pinned build is used.
run_case "no collie option" COLLIE_INSTALLED=0 -- --tailscale --yes
expect_rc 0
expect_called "installer ran tag=v1.33.1-dogr.34 repo=mithyer/collie"

# A Collie that is already a Dogr build is left as it is, even when the pin is another one.
run_case "dogr build is left alone" STUB_COLLIE_VERSION=1.28.0-dogr.2 -- --tailscale --yes
expect_rc 0
expect_out "Collie is already installed (1.28.0-dogr.2, a Dogr build); it is left as it is."
expect_not_called "installer ran"
expect_not_called "collie restart"

# An upstream Collie that is not newer than the pin is switched in place, restarted, and the way back is printed.
run_case "switch from upstream" STUB_COLLIE_VERSION=1.27.0 -- --tailscale --yes
expect_rc 0
expect_out "Collie 1.27.0 is installed. It is switched to the Dogr build of Collie (v1.33.1-dogr.34 from mithyer/collie)"
expect_out "==> Switching Collie to the Dogr build"
expect_called "download https://raw.githubusercontent.com/mithyer/collie/v1.33.1-dogr.34/scripts/install.sh"
expect_called "installer ran tag=v1.33.1-dogr.34 repo=mithyer/collie"
expect_out "Collie is now 1.33.1-dogr.34"
expect_out "COLLIE_UPDATE_REPO=AltanS/collie COLLIE_TAG=v1.27.0 sh"
expect_out "==> Restarting Collie so the Dogr build runs"
expect_order "installer ran" "collie restart"
expect_called "collie pair"

# A dry run says it, and changes nothing.
run_case "switch dry run" STUB_COLLIE_VERSION=1.27.0 -- --tailscale --dry-run
expect_rc 0
expect_out "It is switched to the Dogr build of Collie"
expect_out "Dry run: nothing was changed."
expect_not_called "download"
expect_not_called "installer ran"

# An upstream Collie that is newer than the pin is never replaced by an older build.
run_case "newer upstream is left alone" STUB_COLLIE_VERSION=1.34.0 -- --tailscale --yes
expect_rc 0
expect_out "Collie 1.34.0 is already installed. It is newer than the Dogr build (v1.33.1-dogr.34), so it is left as it is."
expect_not_called "installer ran"
expect_not_called "collie restart"

# A version that cannot be read is left as it is.
run_case "unreadable version is left alone" STUB_COLLIE_VERSION=unknown -- --tailscale --yes
expect_rc 0
expect_out "left as it is"
expect_not_called "installer ran"

# A switch that fails is a warning, not the end: the old Collie stays and the rest of the setup goes on with it.
run_case "switch: download fails" STUB_COLLIE_VERSION=1.27.0 STUB_DOWNLOAD=bad -- --tailscale --yes
expect_rc 0
expect_out "could not switch Collie to the Dogr build"
expect_out "Collie 1.27.0 stays as it was"
expect_not_called "installer ran"
expect_called "collie start"
expect_not_called "collie restart"

run_case "switch: installer fails" STUB_COLLIE_VERSION=1.27.0 STUB_INSTALLER_FAIL=1 -- --tailscale --yes
expect_rc 0
expect_out "could not switch Collie to the Dogr build"
expect_called "collie start"
expect_not_called "collie restart"

# An installer that succeeds but leaves the old version in place is noticed.
run_case "switch: nothing changed" STUB_COLLIE_VERSION=1.27.0 STUB_INSTALLER_KEEP_VERSION=1 -- --tailscale --yes
expect_rc 0
expect_out "after the switch, so it stays as it was"
expect_not_called "collie restart"

# A failing download stops before anything runs.
run_case "download fails" COLLIE_INSTALLED=0 STUB_DOWNLOAD=bad -- --tailscale --yes
expect_rc 5
expect_out "could not download"
expect_not_called "installer ran"
expect_not_called "collie start"

# A failing installer stops, and nothing starts.
run_case "installer fails" COLLIE_INSTALLED=0 STUB_INSTALLER_FAIL=1 -- --tailscale --yes
expect_rc 5
expect_out "installer failed"
expect_not_called "collie start"

# Collie names something that is missing: stop with exit 3 and never create a pairing code.
run_case "setup problems" STUB_SETUP="Tailscale is not signed in" -- --tailscale --yes
expect_rc 3
expect_out "setup: Tailscale is not signed in"
expect_out "fix: do the thing it says"
expect_out "run this command again"
expect_not_called "collie pair"

# Collie runs but cannot say its Tailscale address.
run_case "no phone address" STUB_PHONE_JSON=null -- --tailscale --yes
expect_rc 3
expect_out "Tailscale address"
expect_not_called "collie pair"

# Collie does not answer on this computer.
run_case "local health down" STUB_HEALTH_LOCAL=down -- --tailscale --yes
expect_rc 4
expect_out "collie logs"
expect_not_called "collie pair"

# Only the Tailscale address does not answer from here: a warning, and the pairing goes on.
run_case "front door unreachable from here" STUB_HEALTH_PHONE=down -- --tailscale --yes
expect_rc 0
expect_out "warning:"
expect_called "collie pair"

# `collie start` fails outright.
run_case "start fails" STUB_START_RC=3 -- --tailscale --yes
expect_rc 4
expect_out "'collie start' failed"
expect_not_called "collie pair"

# No QR code can be drawn: say so, keep the code on screen.
run_case "no qr" STUB_NO_QR=1 -- --tailscale --yes
expect_rc 0
expect_out "no QR code could be drawn"
expect_out "ABCD2345"

# Asking: answer yes to Tailscale, then yes to continuing.
run_case "ask both questions yes" ASK=y -- --yes
expect_rc 0
expect_called "collie pair"

# Asking: "no" to Tailscale leads to a second question; without an answer to it nothing happens.
run_case "not tailscale, no second answer" ASK=n --
expect_rc 1
expect_out "no answer"
expect_not_called "collie start"

# Declining at "Continue?" leaves everything as it was.
run_case "decline to continue" ASK=n -- --tailscale
expect_rc 6
expect_out "Nothing was changed."
expect_not_called "collie start"

# No terminal and no flag: refuse instead of guessing.
run_case "no terminal" -- --yes
expect_rc 1
expect_out "no terminal"
expect_not_called "collie start"

run_case "no terminal and no yes" -- --tailscale
expect_rc 1
expect_out "--yes"
expect_not_called "collie start"

# Wrong use.
run_case "unknown option" -- --nope
expect_rc 1
expect_out "unknown option: --nope"
expect_out "Usage:"

run_case "help" -- --help
expect_rc 0
expect_out "Usage: setup.sh"
expect_not_called "collie"

# ---- a tailnet without HTTPS certificates (Headscale) ----
# --http answers the question: the .env gets the line, Collie restarts, and the address shown is http://
run_case "no certificates, --http" STUB_NO_CERTS=1 -- --tailscale --http --yes
expect_rc 0
expect_out "no HTTPS certificates"
expect_env "COLLIE_SERVE_MODE=http"
expect_called "collie restart"
expect_called "health http://mb17.headnet.example:8787/api/health"
expect_order "collie start" "collie restart"
expect_order "collie restart" "collie status --json"
expect_order "collie restart" "collie pair"
expect_out "The address starts with http://"

# Asked at the terminal: Continue? yes, plain http? yes.
run_case "no certificates, agreed at the question" STUB_NO_CERTS=1 ASK=y,y -- --tailscale
expect_rc 0
expect_env "COLLIE_SERVE_MODE=http"
expect_called "collie pair"

# Asked at the terminal: Continue? yes, plain http? no. Nothing is written and nothing is paired.
run_case "no certificates, declined" STUB_NO_CERTS=1 ASK=y,n -- --tailscale
expect_rc 3
expect_out "Nothing was changed."
expect_no_env "COLLIE_SERVE_MODE"
expect_not_called "collie restart"
expect_not_called "collie pair"

# A bare Enter at that question means no (going down to http is never the default).
run_case "no certificates, bare Enter" STUB_NO_CERTS=1 ASK=y, -- --tailscale
expect_rc 3
expect_no_env "COLLIE_SERVE_MODE"
expect_not_called "collie pair"

# --yes alone is not enough to switch: it stops and names the option.
run_case "no certificates, --yes only" STUB_NO_CERTS=1 -- --tailscale --yes
expect_rc 3
expect_out "--http"
expect_no_env "COLLIE_SERVE_MODE"
expect_not_called "collie restart"
expect_not_called "collie pair"

# The .env is created private to the user.
run_case "no certificates, file mode" STUB_NO_CERTS=1 -- --tailscale --http --yes
if [ -n "$(find "$sandbox/home/.config/collie/.env" -perm 600)" ]; then ok; else bad ".env is not private (mode 600)"; fi

# An .env that already has other lines keeps them, and gets the new line after them.
run_case "no certificates, existing .env" STUB_NO_CERTS=1 ENVFILE=COLLIE_PORT=9999 -- --tailscale --http --yes
expect_rc 0
expect_env "COLLIE_PORT=9999"
expect_env "COLLIE_SERVE_MODE=http"

# A COLLIE_SERVE_MODE the person set already is not ours to change.
run_case "no certificates, serve mode already set" STUB_NO_CERTS=1 ENVFILE=COLLIE_SERVE_MODE=https -- --tailscale --http --yes
expect_rc 3
expect_out "already has a COLLIE_SERVE_MODE line"
expect_env "COLLIE_SERVE_MODE=https"
expect_not_called "collie restart"
expect_not_called "collie pair"

# Another problem next to the missing certificates: nothing is switched, the person fixes the other thing first.
run_case "no certificates and another problem" STUB_NO_CERTS=1 STUB_SETUP="Tailscale is not signed in" -- --tailscale --http --yes
expect_rc 3
expect_out "setup: Tailscale is not signed in"
expect_no_env "COLLIE_SERVE_MODE"
expect_not_called "collie restart"
expect_not_called "collie pair"

# Collie did not take the setting (it reads its settings elsewhere): say so instead of showing an https:// code.
run_case "setting not picked up" STUB_NO_CERTS=1 STUB_IGNORE_ENV=1 -- --tailscale --http --yes
expect_rc 3
expect_out "did not pick up COLLIE_SERVE_MODE=http"
expect_not_called "collie pair"

# --http on a tailnet that has certificates changes nothing.
run_case "--http with certificates" -- --tailscale --http --yes
expect_rc 0
expect_no_env "COLLIE_SERVE_MODE"
expect_not_called "collie restart"
expect_no_out "The address starts with http://"

# It also works the way people run it: the whole script arrives through a pipe.
run_case "through a pipe" PIPE=1 -- --tailscale --yes
expect_rc 0
expect_called "collie pair"

# A script cut off half way runs nothing: main() is only called on the last line.
run_case "cut off download" CUT=1 -- --tailscale --yes
expect_not_called "collie"
expect_not_called "curl"

# ---- the terminal program: herdr or herdr-core ------------------------------------------------------------------------------

# No --mux: the script asks, and says which of the two is installed. The answer decides; it is started, and Collie is told to
# drive it.
run_case "mux asked: herdr-core, the only one installed" MUXASK=1 ASK=2 -- --tailscale --yes
expect_out "(installed)"
expect_out "Which terminal program"
expect_rc 0
expect_called "hc server start"
expect_called "collie start [mux=herdr-core]"
expect_order "hc server start" "collie start"
expect_env_line "COLLIE_MUX=herdr-core"
expect_out "herdr-core"

# herdr is the answer and it runs: no start command is needed (herdr has none without a terminal), Collie drives it.
run_case "mux asked: herdr, the only one installed" MUXASK=1 ASK=1 HC_INSTALLED=0 HERDR_INSTALLED=1 STUB_HERDR_RUNNING=1 -- --tailscale --yes
expect_rc 0
expect_called "herdr status server"
expect_called "collie start [mux=herdr]"
expect_not_called "hc server start"
expect_env_line "COLLIE_MUX=herdr"

# --mux decides, also when the other one is installed too.
run_case "mux named: herdr while both are installed" HERDR_INSTALLED=1 STUB_HERDR_RUNNING=1 -- --tailscale --mux herdr --yes
expect_rc 0
expect_called "collie start [mux=herdr]"
expect_not_called "hc server start"
run_case "mux named: herdr-core while both are installed" HERDR_INSTALLED=1 -- --tailscale --mux herdr-core --yes
expect_rc 0
expect_called "collie start [mux=herdr-core]"
expect_not_called "herdr status"
run_case "mux named with an equals sign" HERDR_INSTALLED=1 STUB_HERDR_RUNNING=1 -- --tailscale --mux=herdr --yes
expect_rc 0
expect_called "collie start [mux=herdr]"

# herdr is installed but nobody has opened it: the script cannot do that without a terminal, so it says what to do and stops
# before Collie starts. Running it again afterwards is safe.
run_case "herdr not running" HC_INSTALLED=0 HERDR_INSTALLED=1 -- --tailscale --mux herdr --yes
expect_rc 3
expect_out "not running"
expect_out "herdr"
expect_out "Ctrl+b q"
expect_not_called "collie start"
expect_not_called "collie pair"

# A computer that has neither: the one that was asked for is installed with its own installer, after the plan names the address.
run_case "install herdr-core" HC_INSTALLED=0 -- --tailscale --mux herdr-core --yes
expect_rc 0
expect_called "download https://releases.herdr.dev/core/install.sh"
expect_called "hc installer ran"
expect_order "hc installer ran" "hc server start"
expect_order "hc server start" "collie start"
run_case "install herdr" HC_INSTALLED=0 STUB_HERDR_RUNNING=1 -- --tailscale --mux herdr --yes
expect_rc 0
expect_called "download https://herdr.dev/install.sh"
expect_called "herdr installer ran"
expect_order "herdr installer ran" "herdr status server"
expect_not_called "hc installer ran"
run_case "install herdr, then it must be opened" HC_INSTALLED=0 -- --tailscale --mux herdr --yes
expect_rc 3
expect_called "herdr installer ran"
expect_out "not running"
expect_not_called "collie start"

# The installer addresses can be replaced.
run_case "mux installer address" HC_INSTALLED=0 DOGR_HERDR_CORE_INSTALL_URL=https://example.test/core.sh -- --tailscale --mux herdr-core --yes
expect_rc 0
expect_called "download https://example.test/core.sh"

# A failing download or installer stops before anything else is touched.
run_case "mux download fails" HC_INSTALLED=0 STUB_DOWNLOAD=bad COLLIE_INSTALLED=1 -- --tailscale --mux herdr-core --yes
expect_rc 5
expect_out "could not download"
expect_not_called "collie start"
run_case "mux installer fails" HC_INSTALLED=0 STUB_MUX_INSTALLER_FAIL=1 -- --tailscale --mux herdr-core --yes
expect_rc 5
expect_out "installer failed"
expect_not_called "collie start"

# The core refuses to start.
run_case "hc server start fails" STUB_HC_START_RC=1 -- --tailscale --mux herdr-core --yes
expect_rc 4
expect_out "could not start"
expect_not_called "collie start"

# The plan names what would be installed and where it comes from; a dry run downloads nothing.
run_case "plan names the mux installer" HC_INSTALLED=0 -- --tailscale --mux herdr-core --dry-run
expect_rc 0
expect_out "Install herdr-core"
expect_out "https://releases.herdr.dev/core/install.sh"
expect_not_called "download"
run_case "plan with the mux already there" -- --tailscale --mux herdr-core --dry-run
expect_rc 0
expect_out "herdr-core is already installed"
expect_not_called "hc server start"

# Nothing says which one: the script asks, whatever is installed, and never guesses without a terminal.
run_case "ask: no terminal, one installed" MUXASK=1 -- --tailscale --yes
expect_rc 1
expect_out "--mux"
expect_not_called "collie start"
run_case "ask: no terminal, both installed" MUXASK=1 HERDR_INSTALLED=1 -- --tailscale --yes
expect_rc 1
expect_out "--mux"
expect_not_called "collie start"
run_case "ask: neither installed, no terminal" MUXASK=1 HC_INSTALLED=0 -- --tailscale --yes
expect_rc 1
expect_out "--mux"
run_case "ask: nothing installed is not marked" MUXASK=1 HC_INSTALLED=0 ASK=2 -- --tailscale --yes
expect_no_out "(installed)"
run_case "ask: second answer" MUXASK=1 HERDR_INSTALLED=1 ASK=2 -- --tailscale --yes
expect_rc 0
expect_called "collie start [mux=herdr-core]"
run_case "ask: first answer" MUXASK=1 HERDR_INSTALLED=1 STUB_HERDR_RUNNING=1 ASK=1 -- --tailscale --yes
expect_rc 0
expect_called "collie start [mux=herdr]"
run_case "ask: by name" MUXASK=1 HERDR_INSTALLED=1 ASK=herdr-core -- --tailscale --yes
expect_rc 0
expect_called "collie start [mux=herdr-core]"
run_case "ask: nonsense" MUXASK=1 HERDR_INSTALLED=1 ASK=maybe -- --tailscale --yes
expect_rc 1
expect_not_called "collie start"
run_case "ask: the route question comes first" MUXASK=1 ASK=y,2 -- --yes
expect_rc 0
expect_called "collie start [mux=herdr-core]"

# A wrong --mux value is refused, with the usage.
run_case "mux unknown value" -- --tailscale --mux tmux --yes
expect_rc 1
expect_out "herdr-core"
run_case "mux without a value" -- --tailscale --mux
expect_rc 1

# Collie's .env already names another program and --switch-mux asks for the old way: say so in the plan, and replace that line where
# it stands (Collie keeps the .env as its own record, and a second COLLIE_MUX line would silently lose to the first). Without
# --switch-mux the picked program gets a second Collie instead (see "a second Collie" below).
run_case "env names the other mux" ENVFILE="COLLIE_MUX=herdr" -- --tailscale --mux herdr-core --switch-mux --yes
expect_rc 0
expect_env_line "COLLIE_MUX=herdr-core"
expect_no_env_line "COLLIE_MUX=herdr"
expect_called "collie restart"
expect_order "collie start" "collie restart"
expect_out "COLLIE_MUX"
run_case "env names the other mux, other lines stay" ENVFILE="# mine
COLLIE_PORT=8790
COLLIE_MUX=herdr
COLLIE_X=1" -- --tailscale --mux herdr-core --switch-mux --yes
expect_rc 0
expect_env_line "# mine"
expect_env_line "COLLIE_PORT=8790"
expect_env_line "COLLIE_MUX=herdr-core"
expect_env_line "COLLIE_X=1"
run_case "env names the other mux, quoted" ENVFILE='COLLIE_MUX="herdr"' -- --tailscale --mux herdr-core --switch-mux --yes
expect_rc 0
expect_env_line "COLLIE_MUX=herdr-core"
run_case "env names the other mux, exported" ENVFILE="export COLLIE_MUX=herdr" -- --tailscale --mux herdr-core --switch-mux --yes
expect_rc 0
expect_env_line "COLLIE_MUX=herdr-core"
expect_no_env "export COLLIE_MUX"
run_case "env names the same mux" ENVFILE="COLLIE_MUX=herdr-core" -- --tailscale --mux herdr-core --yes
expect_rc 0
expect_env_line "COLLIE_MUX=herdr-core"
expect_not_called "collie restart"
run_case "env names the other mux, dry run" ENVFILE="COLLIE_MUX=herdr" -- --tailscale --mux herdr-core --switch-mux --dry-run
expect_rc 0
expect_out "from herdr to herdr-core"
expect_env_line "COLLIE_MUX=herdr"

# ---- Rex: the third terminal program (Collie's support for it is an experiment) ----------------------------------------------

# Rex is in ~/.local/bin, a place Collie looks into by itself: its server is started before Collie, Collie is told to drive it,
# and nothing is written about where rex is.
run_case "rex named, installed in ~/.local/bin" REX_INSTALLED=home -- --tailscale --mux rex --yes
expect_rc 0
expect_called "rex server start"
expect_called "collie start [mux=rex]"
expect_order "rex server start" "collie start"
expect_env_line "COLLIE_MUX=rex"
expect_no_env "COLLIE_REX_BIN"
expect_not_called "hc server start"
expect_not_called "herdr status"
expect_out "the Rex server runs"

# Rex is on PATH in a folder Collie does not search (a background service has no PATH of a shell): the .env names its full path.
run_case "rex on PATH, outside Collie's places" REX_INSTALLED=1 -- --tailscale --mux rex --yes
expect_rc 0
expect_called "rex server start"
expect_env_line "COLLIE_REX_BIN=$sandbox/path/rex"
expect_env_line "COLLIE_MUX=rex"
expect_order "rex server start" "collie start"
expect_out "Add COLLIE_REX_BIN"

# The person named the binary already: it is left as it is, in the plan too.
run_case "rex binary already named in the .env" REX_INSTALLED=1 ENVFILE="COLLIE_REX_BIN=/somewhere/rex" -- --tailscale --mux rex --yes
expect_rc 0
expect_env_line "COLLIE_REX_BIN=/somewhere/rex"
expect_no_out "Add COLLIE_REX_BIN"

# A path with characters the script does not write into the .env: it says so and leaves the line to the person.
run_case "rex path with odd characters" REX_INSTALLED=odd -- --tailscale --mux rex --yes
expect_rc 0
expect_called "collie start [mux=rex]"
expect_no_env "COLLIE_REX_BIN"
expect_out "Leave COLLIE_REX_BIN alone"
expect_out "warning: Collie will not find rex"

# Rex is not installed: Collie is installed (step 1), then the script stops and says where to get Rex; it never downloads it and
# never starts Collie. Running it again after the install is safe.
run_case "rex missing" COLLIE_INSTALLED=0 -- --tailscale --mux rex --yes
expect_rc 3
expect_called "installer ran"
expect_out "does not install it"
expect_out "https://www.superlogical.com/rex/docs/installation"
expect_not_called "rex server start"
expect_not_called "collie start"
expect_not_called "download https://releases.herdr.dev"
expect_not_called "download https://herdr.dev"
expect_not_called "superlogical"

# The plan says the same before anything happens, and a dry run changes nothing.
run_case "rex missing, dry run" -- --tailscale --mux rex --dry-run
expect_rc 0
expect_out "Rex is not installed, and this script does not install it"
expect_not_called "rex server start"
run_case "rex installed, dry run" REX_INSTALLED=home -- --tailscale --mux rex --dry-run
expect_rc 0
expect_out "rex is already installed"
expect_out "rex server start"
expect_not_called "rex server start"

# The server refuses to start: stop before Collie starts.
run_case "rex server start fails" REX_INSTALLED=home STUB_REX_START_RC=1 -- --tailscale --mux rex --yes
expect_rc 4
expect_out "could not start the Rex server"
expect_not_called "collie start"

# Collie's .env names another program: the line is replaced where it stands, as for the other two, and Collie is restarted.
run_case "env names herdr-core, rex is picked" REX_INSTALLED=home ENVFILE="COLLIE_MUX=herdr-core" -- --tailscale --mux rex --switch-mux --yes
expect_rc 0
expect_env_line "COLLIE_MUX=rex"
expect_no_env_line "COLLIE_MUX=herdr-core"
expect_called "collie restart"

# The question knows Rex as its third answer, by number or by name, and marks it when it is installed.
run_case "ask: third answer" MUXASK=1 REX_INSTALLED=home ASK=3 -- --tailscale --yes
expect_rc 0
expect_out "3) rex"
expect_out "(installed)"
expect_called "collie start [mux=rex]"
run_case "ask: rex by name" MUXASK=1 REX_INSTALLED=home ASK=rex -- --tailscale --yes
expect_rc 0
expect_called "collie start [mux=rex]"
# The question knows dogr-backend as its fourth answer, by number or by name, and marks it when it is installed.
run_case "ask: fourth answer" MUXASK=1 DGRN_INSTALLED=1 ASK=4 -- --tailscale --yes
expect_rc 0
expect_out "4) dogr-backend"
expect_out "(installed)"
expect_called "dgrn server start"
expect_called "collie start [mux=dogr-backend]"
run_case "ask: dogr-backend by name" MUXASK=1 DGRN_INSTALLED=1 ASK=dogr-backend -- --tailscale --yes
expect_rc 0
expect_called "collie start [mux=dogr-backend]"
run_case "ask: fifth answer does not exist" MUXASK=1 ASK=5 -- --tailscale --yes
expect_rc 1
expect_out "is not 1, 2, 3 or 4"
expect_not_called "collie start"
# dogr-backend missing, installed from DOGR_BACKEND_INSTALL_URL and started with dgrn server start
run_case "dogr-backend missing: installed and started" DOGR_BACKEND_INSTALL_URL=https://example.test/dgrn.sh -- --tailscale --mux dogr-backend --yes
expect_rc 0
expect_called "dgrn installer ran"
expect_called "dgrn server start"
expect_called "collie start [mux=dogr-backend]"
# Unrelated dgrn tool on PATH: ignored by find_dgrn (--version does not start with `dgrn `), and ~/.local/bin/dgrn wins
run_case "dogr-backend ignores unrelated dgrn when real binary sits in ~/.local/bin" DGRN_INSTALLED=other_home -- --tailscale --mux dogr-backend --yes
expect_rc 0
expect_not_called "dgrn installer ran"
expect_called "$sandbox/home/.local/bin/dgrn server start"
run_case "dogr-backend treats unrelated dgrn on PATH as missing" DGRN_INSTALLED=other -- --tailscale --mux dogr-backend --yes
expect_rc 0
expect_called "dgrn installer ran"
# dogr-backend binary name fallback and server start failure
run_case "dogr-backend binary name fallback" DGRN_INSTALLED=full -- --tailscale --mux dogr-backend --yes
expect_rc 0
expect_called "dogr-backend server start"
run_case "dogr-backend server start fails" DGRN_INSTALLED=1 STUB_DGRN_START_RC=1 -- --tailscale --mux dogr-backend --yes
expect_rc 4
expect_out "could not start dogr-backend"
expect_not_called "collie start"
run_case "env names the other mux, declined" ENVFILE="COLLIE_MUX=herdr" ASK=n -- --tailscale --mux herdr-core --switch-mux
expect_rc 6
expect_env_line "COLLIE_MUX=herdr"
expect_not_called "collie start"

# Collie ends up driving something else than what was asked for (a setting from somewhere the script cannot see): stop,
# before a phone is paired with the wrong thing.
run_case "collie reports another mux" STUB_MUX_REPORT=herdr -- --tailscale --mux herdr-core --yes
expect_rc 3
expect_out "herdr"
expect_out "not herdr-core"
expect_not_called "collie pair"

# ==== a second Collie: Collie's .env names another program than the one picked ===========================================================

# The Collie that is here keeps its program. The picked one gets a second Collie (an instance with its own folder, port and state
# folder, no front door) that joins the first one's crew, so the phone sees one address with two machines.
run_case "sibling: the usual road" ENVFILE="COLLIE_MUX=herdr" -- --tailscale --mux herdr-core --yes
expect_rc 0
expect_env_line "COLLIE_MUX=herdr"
expect_no_env_line "COLLIE_MUX=herdr-core"
expect_file ".config/herdr/plugins/config/herdr.collie-core/.env"
expect_file_has ".config/herdr/plugins/config/herdr.collie-core/.env" "COLLIE_INSTANCE=core"
expect_file_has ".config/herdr/plugins/config/herdr.collie-core/.env" "COLLIE_PORT=8788"
expect_file_has ".config/herdr/plugins/config/herdr.collie-core/.env" "COLLIE_SKIP_SERVE=1"
expect_file_has ".config/herdr/plugins/config/herdr.collie-core/.env" "COLLIE_MUX=herdr-core"
expect_file_has ".config/herdr/plugins/config/herdr.collie-core/.env" "COLLIE_STATE_DIR=$sandbox/home/.local/state/collie-core"
expect_file_lacks ".config/herdr/plugins/config/herdr.collie-core/.env" "COLLIE_PUBLIC_URL"
expect_mode ".config/herdr/plugins/config/herdr.collie-core/.env" 600
# the program that was picked runs, and the first Collie is started without a program of its own to force
expect_called "hc server start"
expect_called "collie start [mux=none]"
expect_not_called "collie start [mux=herdr-core]"
expect_called "collie start --instance collie-core"
expect_called "collie crew invite --address 127.0.0.1:8787"
expect_called "collie crew join --instance collie-core --insecure http://127.0.0.1:8787"
expect_called "--address 127.0.0.1:8788"
expect_called "join: token ok"
expect_order "collie start [mux=none]" "collie start --instance collie-core"
expect_order "collie start --instance collie-core" "collie crew invite"
expect_order "collie crew invite" "collie crew join"
expect_order "collie crew join" "collie restart"
expect_order "collie restart" "collie pair"
expect_count "collie restart" 1
expect_out "a second Collie (collie-core)"
expect_out "two machines"
expect_out "Terminal program to use"
expect_out "ABCD2345"
# the invite is a secret: it is never shown, and the folder that held it is gone
expect_no_out "sekrettoken"
expect_file_lacks ".config/herdr/plugins/config/herdr.collie-core/.env" "sekrettoken"

# The plan tells the person what happens, before anything does: nothing is changed in a dry run.
run_case "sibling: dry run" ENVFILE="COLLIE_MUX=herdr" -- --tailscale --mux herdr-core --dry-run
expect_rc 0
expect_out "Make a second Collie for herdr-core, named collie-core"
expect_out "port 8788"
expect_out "--switch-mux"
expect_out "Update the app first"
# the first Collie keeps driving the program it drives, not the one that gets the second Collie
expect_out "driving herdr"
expect_no_out "driving herdr-core"
expect_env_line "COLLIE_MUX=herdr"
expect_no_file ".config/herdr/plugins/config/herdr.collie-core"
expect_not_called "collie start"
expect_not_called "collie crew"

# --switch-mux is the old way: no second Collie, no crew.
run_case "sibling: --switch-mux makes none" ENVFILE="COLLIE_MUX=herdr" -- --tailscale --mux herdr-core --switch-mux --yes
expect_rc 0
expect_env_line "COLLIE_MUX=herdr-core"
expect_no_file ".config/herdr/plugins/config/herdr.collie-core"
expect_not_called "--instance"
expect_not_called "collie crew"
expect_no_out "second Collie"

# The same program as the one Collie drives, or no line at all: nothing is added.
run_case "sibling: same program makes none" ENVFILE="COLLIE_MUX=herdr-core" -- --tailscale --mux herdr-core --yes
expect_rc 0
expect_not_called "collie crew"
expect_no_file ".config/herdr/plugins/config/herdr.collie-core"
run_case "sibling: no program named in the .env makes none" ENVFILE="COLLIE_PORT=8787" -- --tailscale --mux herdr-core --yes
expect_rc 0
expect_not_called "collie crew"

# The person says no at the question: nothing is made.
run_case "sibling: declined" ENVFILE="COLLIE_MUX=herdr" ASK=n -- --tailscale --mux herdr-core
expect_rc 6
expect_no_file ".config/herdr/plugins/config/herdr.collie-core"
expect_not_called "collie start"

# The names follow the program: herdr is `herdr`, rex is `rex`.
run_case "sibling: herdr beside herdr-core" ENVFILE="COLLIE_MUX=herdr-core" HERDR_INSTALLED=1 STUB_HERDR_RUNNING=1 -- --tailscale --mux herdr --yes
expect_rc 0
expect_file_has ".config/herdr/plugins/config/herdr.collie-herdr/.env" "COLLIE_INSTANCE=herdr"
expect_file_has ".config/herdr/plugins/config/herdr.collie-herdr/.env" "COLLIE_MUX=herdr"
expect_called "collie start --instance collie-herdr"
expect_called "collie crew join --instance collie-herdr"
run_case "sibling: rex beside herdr-core" ENVFILE="COLLIE_MUX=herdr-core" REX_INSTALLED=home -- --tailscale --mux rex --yes
expect_rc 0
expect_file_has ".config/herdr/plugins/config/herdr.collie-rex/.env" "COLLIE_MUX=rex"
expect_file_lacks ".config/herdr/plugins/config/herdr.collie-rex/.env" "COLLIE_REX_BIN"
expect_env_line "COLLIE_MUX=herdr-core"
expect_called "rex server start"
expect_called "collie start --instance collie-rex"
# The second Collie for dogr-backend uses the short instance name `dgrn`.
run_case "sibling: dogr-backend beside herdr-core" ENVFILE="COLLIE_MUX=herdr-core" DGRN_INSTALLED=1 -- --tailscale --mux dogr-backend --yes
expect_rc 0
expect_file_has ".config/herdr/plugins/config/herdr.collie-dgrn/.env" "COLLIE_INSTANCE=dgrn"
expect_file_has ".config/herdr/plugins/config/herdr.collie-dgrn/.env" "COLLIE_MUX=dogr-backend"
expect_env_line "COLLIE_MUX=herdr-core"
expect_called "dgrn server start"
expect_called "collie start --instance collie-dgrn"
expect_called "collie crew join --instance collie-dgrn"
# rex outside the places Collie looks into: its path goes into the .env of the second Collie, never into the first one's
run_case "sibling: rex on PATH" ENVFILE="COLLIE_MUX=herdr-core" REX_INSTALLED=1 -- --tailscale --mux rex --yes
expect_rc 0
expect_file_has ".config/herdr/plugins/config/herdr.collie-rex/.env" "COLLIE_REX_BIN=$sandbox/path/rex"
expect_no_env "COLLIE_REX_BIN"
expect_out "Add COLLIE_REX_BIN"

# A port that something answers on, or that another Collie names, is skipped.
run_case "sibling: busy ports are skipped" ENVFILE="COLLIE_MUX=herdr" STUB_BUSY_PORTS=8788 SIBENV=other\|COLLIE_PORT=8789 -- --tailscale --mux herdr-core --yes
expect_rc 0
expect_file_has ".config/herdr/plugins/config/herdr.collie-core/.env" "COLLIE_PORT=8790"
expect_called "--address 127.0.0.1:8790"
BUSY=$(awk 'BEGIN { for (i = 8788; i <= 8827; i++) printf "%s%s", (i > 8788 ? "," : ""), i }')
run_case "sibling: no free port" ENVFILE="COLLIE_MUX=herdr" STUB_BUSY_PORTS="$BUSY" -- --tailscale --mux herdr-core --yes
expect_rc 3
expect_out "no free port"
expect_not_called "collie start"

# A second Collie from an earlier run is kept as it is, with its own port, and a member that has joined is not invited again.
run_case "sibling: earlier run, not joined" ENVFILE="COLLIE_MUX=herdr" SIBENV=core\|"COLLIE_INSTANCE=core
COLLIE_PORT=8799
COLLIE_MUX=herdr-core
COLLIE_X=mine" -- --tailscale --mux herdr-core --yes
expect_rc 0
expect_file_has ".config/herdr/plugins/config/herdr.collie-core/.env" "COLLIE_X=mine"
expect_called "collie start --instance collie-core"
expect_called "collie crew invite"
expect_called "--address 127.0.0.1:8799"
expect_out "was made by an earlier run"
run_case "sibling: earlier run, joined already" ENVFILE="COLLIE_MUX=herdr" SIB_JOINED=core SIBENV=core\|"COLLIE_INSTANCE=core
COLLIE_PORT=8799
COLLIE_MUX=herdr-core" -- --tailscale --mux herdr-core --yes
expect_rc 0
expect_called "collie start --instance collie-core"
expect_not_called "collie crew invite"
expect_not_called "collie crew join"
expect_out "in the crew already"
# a member of a crew listens for the crew only: no plain http health check may be made on its port
expect_out "listens for the crew only"
expect_not_called "health http://127.0.0.1:8799"
expect_called "collie pair"
# a folder with that name that is for another program, or has no port, is not ours to use
run_case "sibling: earlier folder for another program" ENVFILE="COLLIE_MUX=herdr" SIBENV=core\|"COLLIE_PORT=8799
COLLIE_MUX=herdr" -- --tailscale --mux herdr-core --yes
expect_rc 3
expect_out "does not say COLLIE_MUX=herdr-core"
expect_not_called "collie start"
run_case "sibling: earlier folder without a port" ENVFILE="COLLIE_MUX=herdr" SIBENV=core\|"COLLIE_MUX=herdr-core" -- --tailscale --mux herdr-core --yes
expect_rc 3
expect_out "no usable COLLIE_PORT"
expect_not_called "collie start"

# The first Collie is a member of another crew: it cannot lead this one, and nothing is joined.
run_case "sibling: the first Collie is a member already" ENVFILE="COLLIE_MUX=herdr" STUB_LEAD_CREW=peer -- --tailscale --mux herdr-core --yes
expect_rc 3
expect_out "member of another crew"
expect_not_called "collie crew invite"
expect_not_called "collie pair"

# Failures stop the script with a way forward, and none of them shows the invite.
run_case "sibling: the second Collie does not start" ENVFILE="COLLIE_MUX=herdr" STUB_SIB_START_RC=1 -- --tailscale --mux herdr-core --yes
expect_rc 4
expect_out "collie start --instance collie-core"
expect_not_called "collie crew"
expect_not_called "collie pair"
run_case "sibling: the second Collie drives another program" ENVFILE="COLLIE_MUX=herdr" STUB_SIB_MUX_REPORT=herdr -- --tailscale --mux herdr-core --yes
expect_rc 3
expect_out "drives herdr, not herdr-core"
expect_not_called "collie crew"
run_case "sibling: the invite fails" ENVFILE="COLLIE_MUX=herdr" STUB_INVITE_RC=1 -- --tailscale --mux herdr-core --yes
expect_rc 4
expect_out "'collie crew invite' failed"
expect_out "<hidden>"
expect_no_out "sekrettoken"
expect_not_called "collie crew join"
expect_not_called "collie pair"
run_case "sibling: the join fails" ENVFILE="COLLIE_MUX=herdr" STUB_JOIN_RC=1 -- --tailscale --mux herdr-core --yes
expect_rc 4
expect_out "'collie crew join' failed"
expect_no_out "sekrettoken"
expect_not_called "collie pair"

# ==== the reverse proxy route: --proxy --url https://... ====================================================================

# The usual road. The settings land in Collie's .env, Collie starts, the address Collie reports is the one given, and the
# proxy is described, not set up.
run_case "proxy: happy path" -- --proxy --url https://collie.example.com --yes
expect_rc 0
expect_env_line "COLLIE_SKIP_SERVE=1"
expect_env_line "COLLIE_PUBLIC_HOSTS=collie.example.com"
expect_env_line "COLLIE_ALLOWED_ORIGINS=https://collie.example.com"
expect_env_line "COLLIE_PUBLIC_URL=https://collie.example.com"
expect_not_called "tailscale"
expect_called "collie start"
expect_called "health http://127.0.0.1:8787/api/health"
expect_called "health https://collie.example.com/api/health"
expect_order "health https://collie.example.com" "collie pair"
expect_out "reverse_proxy 127.0.0.1:8787"
expect_out "ABCD2345"
expect_out "https://"
expect_no_out "tailnet"
if [ "$(find "$sandbox/home/.config/collie/.env" -perm 600 2>/dev/null)" ]; then ok; else bad ".env is not private to the user"; fi

# --url alone means the proxy route.
run_case "proxy: --url alone" -- --url https://collie.example.com --yes
expect_rc 0
expect_env_line "COLLIE_PUBLIC_URL=https://collie.example.com"

# A slash at the end is dropped, and the port 443 is the default one so it is not part of the host.
run_case "proxy: trailing slash" -- --proxy --url https://collie.example.com/ --yes
expect_rc 0
expect_env_line "COLLIE_PUBLIC_URL=https://collie.example.com"
run_case "proxy: port 443" -- --proxy --url https://collie.example.com:443 --yes
expect_rc 0
expect_env_line "COLLIE_PUBLIC_HOSTS=collie.example.com"
expect_env_line "COLLIE_PUBLIC_URL=https://collie.example.com"

# Another port stays: Collie compares the Host header as it arrives, port included.
run_case "proxy: own port" -- --proxy --url https://collie.example.com:8443 --yes
expect_rc 0
expect_env_line "COLLIE_PUBLIC_HOSTS=collie.example.com:8443"
expect_env_line "COLLIE_ALLOWED_ORIGINS=https://collie.example.com:8443"
expect_env_line "COLLIE_PUBLIC_URL=https://collie.example.com:8443"

# Addresses that cannot be right stop the script before anything changes.
run_case "proxy: plain http" -- --proxy --url http://collie.example.com --yes
expect_rc 1
expect_out "https://"
expect_not_called "collie start"
expect_no_env "COLLIE_SKIP_SERVE"
run_case "proxy: a path" -- --proxy --url https://collie.example.com/collie --yes
expect_rc 1
expect_out "path"
expect_not_called "collie start"
run_case "proxy: a user name" -- --proxy --url https://me@collie.example.com --yes
expect_rc 1
expect_not_called "collie start"
run_case "proxy: odd characters" -- --proxy --url 'https://collie.example.com;rm' --yes
expect_rc 1
expect_not_called "collie start"
run_case "proxy: no host" -- --proxy --url https:// --yes
expect_rc 1
expect_not_called "collie start"
run_case "proxy: --url without a value" -- --proxy --url
expect_rc 1
expect_out "--url needs a value"
run_case "proxy: no address and nobody to ask" -- --proxy --yes
expect_rc 1
expect_out "--url"
expect_not_called "collie start"

# Without --url the script asks for the address (and then for "Continue?").
run_case "proxy: asks for the address" ASK=https://collie.example.com,y -- --proxy
expect_rc 0
expect_env_line "COLLIE_PUBLIC_URL=https://collie.example.com"
expect_out "public address"

# The first question leads here too: not Tailscale, then the reverse proxy (1), then the address, then "Continue?".
run_case "proxy: through the route questions" ASK=n,2,https://collie.example.com,y --
expect_rc 0
expect_env_line "COLLIE_PUBLIC_URL=https://collie.example.com"
run_case "proxy: a second answer that is no choice" ASK=n,7 --
expect_rc 1
expect_not_called "collie start"

# One way at a time.
run_case "two routes" -- --tailscale --proxy --url https://collie.example.com --yes
expect_rc 1
expect_out "one way"
run_case "--url with the local network" -- --lan --url https://collie.example.com --yes
expect_rc 1
expect_out "one way"

# --dry-run says what would be written and writes nothing.
run_case "proxy: dry run" -- --proxy --url https://collie.example.com --dry-run
expect_rc 0
expect_out "COLLIE_PUBLIC_URL=https://collie.example.com"
expect_out "Dry run: nothing was changed."
expect_no_env "COLLIE_SKIP_SERVE"
expect_not_called "collie start"

# A setting that is there with another value is replaced where it stands; the other lines stay; Collie is restarted.
run_case "proxy: old address replaced" ENVFILE="OTHER=1
COLLIE_PUBLIC_URL=https://old.example.com" -- --proxy --url https://collie.example.com --yes
expect_rc 0
expect_env_line "COLLIE_PUBLIC_URL=https://collie.example.com"
expect_no_env "old.example.com"
expect_env_line "OTHER=1"
expect_out "change  COLLIE_PUBLIC_URL from https://old.example.com to https://collie.example.com"
expect_called "collie restart"
expect_order "collie start" "collie restart"

# A Collie that was set up for the local network binds to that address; behind a proxy it must be back on loopback.
run_case "proxy: wide bind from an earlier run" ENVFILE="COLLIE_HOST=192.168.1.20" -- --proxy --url https://collie.example.com --yes
expect_rc 0
expect_env_line "COLLIE_HOST=127.0.0.1"
run_case "proxy: loopback bind is left" ENVFILE="COLLIE_HOST=127.0.0.1" -- --proxy --url https://collie.example.com --yes
expect_rc 0
expect_env_line "COLLIE_HOST=127.0.0.1"

# Everything is in place already: nothing is written, nothing restarts.
run_case "proxy: already set up" ENVFILE="COLLIE_SKIP_SERVE=1
COLLIE_PUBLIC_HOSTS=collie.example.com
COLLIE_ALLOWED_ORIGINS=https://collie.example.com
COLLIE_PUBLIC_URL=https://collie.example.com" -- --proxy --url https://collie.example.com --yes
expect_rc 0
expect_not_called "collie restart"
expect_no_out "      add "
expect_no_out "      change "
expect_out "already"

# A new install has nothing to restart.
run_case "proxy: fresh install" COLLIE_INSTALLED=0 -- --proxy --url https://collie.example.com --yes
expect_rc 0
expect_not_called "collie restart"

# The address does not answer from here: the proxy is described, no code is made, and the way on is said.
run_case "proxy: front door does not answer" STUB_HEALTH_PHONE=down -- --proxy --url https://collie.example.com --yes
expect_rc 3
expect_out "https://collie.example.com"
expect_out "does not answer"
expect_out "reverse_proxy 127.0.0.1:8787"
expect_out "collie pair"
expect_not_called "collie pair"

# Collie itself does not answer: stop.
run_case "proxy: collie down" STUB_HEALTH_LOCAL=down -- --proxy --url https://collie.example.com --yes
expect_rc 4
expect_not_called "collie pair"

# Collie did not read the settings: it still gives another address.
run_case "proxy: settings not picked up" STUB_IGNORE_ENV=1 -- --proxy --url https://collie.example.com --yes
expect_rc 3
expect_out "did not pick up"
expect_not_called "collie pair"

# ==== the local network route: --lan [--host ADDRESS] ==========================================================================

# One address that a phone could reach: it is used without asking.
run_case "lan: happy path" STUB_LOCAL_URL=http://192.168.1.20:8787 -- --lan --yes
expect_rc 0
expect_env_line "COLLIE_HOST=192.168.1.20"
expect_env_line "COLLIE_ALLOW_NON_LOOPBACK_BIND=1"
expect_env_line "COLLIE_SKIP_SERVE=1"
expect_env_line "COLLIE_PUBLIC_HOSTS=192.168.1.20:8787"
expect_env_line "COLLIE_ALLOWED_ORIGINS=http://192.168.1.20:8787"
expect_env_line "COLLIE_PUBLIC_URL=http://192.168.1.20:8787"
expect_called "health http://192.168.1.20:8787/api/health"
expect_called "collie pair"
expect_order "health http://192.168.1.20:8787" "collie pair"
expect_not_called "tailscale"
expect_out "192.168.1.20"
expect_out "not encrypted"
expect_out "same network"
expect_out "ABCD2345"
if [ "$(find "$sandbox/home/.config/collie/.env" -perm 600 2>/dev/null)" ]; then ok; else bad ".env is not private to the user"; fi

# The plan says plainly what this opens up, before the one question.
run_case "lan: the plan names the risk" STUB_LOCAL_URL=http://192.168.1.20:8787 ASK=n -- --lan
expect_rc 6
expect_out "Anyone on your local network"
expect_out "plain http"
expect_not_called "collie start"
expect_no_env "COLLIE_HOST"

# Loopback, link-local, Tailscale and Docker addresses are never offered.
run_case "lan: only reachable addresses are offered" STUB_LOCAL_URL=http://192.168.1.20:8787 -- --lan --dry-run
expect_rc 0
expect_no_out "127.0.0.1:"
expect_no_out "169.254"
expect_no_out "100.64"
expect_no_out "172.17"

# Two addresses and nobody to ask: say how to choose.
run_case "lan: two addresses, no terminal" STUB_IFCONFIG_MODE=two -- --lan --yes
expect_rc 1
expect_out "--host"
expect_out "192.168.1.20"
expect_out "10.0.0.1"
expect_not_called "collie start"

# Two addresses and someone to ask: the second one (also with --yes: a choice is not a confirmation).
run_case "lan: choose the second" STUB_IFCONFIG_MODE=two STUB_LOCAL_URL=http://10.0.0.1:8787 ASK=2 -- --lan --yes
expect_rc 0
expect_env_line "COLLIE_HOST=10.0.0.1"
expect_env_line "COLLIE_PUBLIC_URL=http://10.0.0.1:8787"
run_case "lan: an answer that is no choice" STUB_IFCONFIG_MODE=two ASK=9 -- --lan --yes
expect_rc 1
expect_not_called "collie start"

# --host names the address and nothing is asked.
run_case "lan: --host" STUB_IFCONFIG_MODE=two STUB_LOCAL_URL=http://10.0.0.1:8787 -- --lan --host 10.0.0.1 --yes
expect_rc 0
expect_env_line "COLLIE_HOST=10.0.0.1"
run_case "lan: --host alone" STUB_LOCAL_URL=http://10.0.0.9:8787 -- --host 10.0.0.9 --yes
expect_rc 0
expect_env_line "COLLIE_HOST=10.0.0.9"
run_case "lan: --host=" STUB_LOCAL_URL=http://10.0.0.9:8787 -- --lan --host=10.0.0.9 --yes
expect_rc 0
expect_env_line "COLLIE_HOST=10.0.0.9"
run_case "lan: --host with the proxy" -- --proxy --url https://collie.example.com --host 10.0.0.9 --yes
expect_rc 1
expect_out "one way"

# An address that is none.
run_case "lan: --host too short" -- --lan --host 192.168.1 --yes
expect_rc 1
expect_not_called "collie start"
run_case "lan: --host out of range" -- --lan --host 192.168.1.300 --yes
expect_rc 1
run_case "lan: --host with a port" -- --lan --host 192.168.1.20:8787 --yes
expect_rc 1
run_case "lan: --host a name" -- --lan --host my-mac.local --yes
expect_rc 1
run_case "lan: --host without a value" -- --lan --host
expect_rc 1
expect_out "--host needs a value"

# Nothing a phone could reach.
run_case "lan: no address" STUB_IFCONFIG_MODE=none -- --lan --yes
expect_rc 3
expect_out "local-network address"
expect_out "--host"
expect_not_called "collie start"

# Collie's own port, when the .env sets one, goes into every address.
run_case "lan: another port" ENVFILE="COLLIE_PORT=9000" STUB_LOCAL_URL=http://192.168.1.20:9000 -- --lan --yes
expect_rc 0
expect_env_line "COLLIE_PUBLIC_HOSTS=192.168.1.20:9000"
expect_env_line "COLLIE_PUBLIC_URL=http://192.168.1.20:9000"

# A Linux computer lists its addresses with `ip`.
run_case "lan: linux" LINUX=1 STUB_LOCAL_URL=http://192.168.1.30:8787 -- --lan --yes
expect_rc 0
expect_env_line "COLLIE_HOST=192.168.1.30"

# Asked by the route questions: not Tailscale, then the local network (2).
run_case "lan: through the route questions" STUB_LOCAL_URL=http://192.168.1.20:8787 ASK=n,3,y --
expect_rc 0
expect_env_line "COLLIE_HOST=192.168.1.20"

# --dry-run writes nothing.
run_case "lan: dry run" STUB_LOCAL_URL=http://192.168.1.20:8787 -- --lan --dry-run
expect_rc 0
expect_out "COLLIE_HOST=192.168.1.20"
expect_out "Dry run: nothing was changed."
expect_no_env "COLLIE_HOST"
expect_not_called "collie start"

# Settings from an earlier proxy run are replaced where they stand.
run_case "lan: after a proxy run" STUB_LOCAL_URL=http://192.168.1.20:8787 ENVFILE="COLLIE_SKIP_SERVE=1
COLLIE_PUBLIC_HOSTS=collie.example.com
COLLIE_ALLOWED_ORIGINS=https://collie.example.com
COLLIE_PUBLIC_URL=https://collie.example.com" -- --lan --yes
expect_rc 0
expect_env_line "COLLIE_PUBLIC_URL=http://192.168.1.20:8787"
expect_env_line "COLLIE_PUBLIC_HOSTS=192.168.1.20:8787"
expect_no_env "collie.example.com"
expect_called "collie restart"

# Collie does not answer on that address: stop.
run_case "lan: collie down" STUB_LOCAL_URL=http://192.168.1.20:8787 STUB_HEALTH_LOCAL=down -- --lan --yes
expect_rc 4
expect_not_called "collie pair"

# Collie did not read the settings.
run_case "lan: settings not picked up" STUB_LOCAL_URL=http://192.168.1.20:8787 STUB_IGNORE_ENV=1 -- --lan --yes
expect_rc 3
expect_out "did not pick up"
expect_not_called "collie pair"

# ==== the Tailscale route refuses what an earlier proxy or local network run left behind ======================================

run_case "tailscale after the proxy" ENVFILE="COLLIE_SKIP_SERVE=1" -- --tailscale --yes
expect_rc 3
expect_out "COLLIE_SKIP_SERVE"
expect_out "$sandbox/home/.config/collie/.env"
expect_not_called "collie start"
run_case "tailscale after the local network" ENVFILE="COLLIE_HOST=192.168.1.20" -- --tailscale --yes
expect_rc 3
expect_out "COLLIE_HOST"
expect_not_called "collie start"
run_case "tailscale with a loopback host" ENVFILE="COLLIE_HOST=127.0.0.1" -- --tailscale --yes
expect_rc 0

# ---- the tailcat route ----------------------------------------------------------------------------------------------------

PLIST=Library/LaunchAgents/dev.dogr.tailcat.plist
UNIT=.config/systemd/user/dogr-tailcat.service
TCLOG=.local/state/dogr/tailcat.log

# macOS from nothing: Homebrew installs tailcat, a saved key is made, launchd runs the service, the settings go into the
# .env, and the pairing code comes last.
run_case "tailcat: macOS from nothing" STUB_OS=Darwin -- --tailcat --yes
expect_rc 0
expect_called "brew install tailcat"
expect_called "tailcat genkey --key=herdogr --fixed-region"
expect_called "launchctl bootstrap gui/"
expect_file "$PLIST"
expect_file_has "$PLIST" "<string>--key=herdogr</string>"
expect_file_has "$PLIST" "<string>8787</string>"
expect_file_has "$PLIST" "$TCLOG"
expect_plist_valid
expect_env_line "COLLIE_SKIP_SERVE=1"
expect_env_line "COLLIE_PUBLIC_HOSTS=127.0.0.1:8787"
expect_env_line "COLLIE_PUBLIC_URL=http://tailcat.invalid/$TC_ADDRESS"
expect_order "brew install tailcat" "tailcat genkey --key=herdogr"
expect_order "tailcat genkey --key=herdogr" "launchctl bootstrap"
expect_order "launchctl bootout" "launchctl bootstrap"
expect_order "launchctl bootstrap" "collie start"
expect_order "collie start" "collie pair"
expect_not_called "health http://tailcat.invalid"
expect_not_called "systemctl"
expect_out "ABCD2345"
expect_out "several seconds"
# The address is a secret: the script never prints it itself (only Collie's QR code does).
expect_no_out "$TC_ADDRESS"

# The plan says everything, changes nothing.
run_case "tailcat: dry run on macOS" STUB_OS=Darwin -- --tailcat --dry-run
expect_rc 0
expect_out "brew install tailcat"
expect_out "saved tailcat key"
expect_out "launchd"
expect_out "COLLIE_PUBLIC_URL"
expect_out "<your tailcat address>"
expect_out "secret"
expect_out "Dry run: nothing was changed."
expect_not_called "brew"
expect_not_called "launchctl"
expect_not_called "tailcat genkey --key"
expect_not_called "collie start"
expect_no_file "$PLIST"
expect_no_file ".config/collie/.env"

run_case "tailcat: dry run on Linux names the download" STUB_OS=Linux STUB_ARCH=x86_64 -- --tailcat --dry-run
expect_rc 0
expect_out "tailcat_0.7.0_linux_amd64.tar.gz"
expect_out "systemd"
expect_not_called "download"
expect_no_file ".local/bin/tailcat"

run_case "tailcat: declined at the question" STUB_OS=Darwin ASK=n -- --tailcat
expect_rc 6
expect_not_called "brew"
expect_not_called "launchctl"
expect_no_file "$PLIST"

# Linux from nothing: the release is downloaded and its checksum checked, systemd --user runs the service.
run_case "tailcat: Linux from nothing" STUB_OS=Linux STUB_ARCH=x86_64 -- --tailcat --yes
expect_rc 0
expect_called "download https://github.com/tailscale/tailcat/releases/download/v0.7.0/tailcat_0.7.0_linux_amd64.tar.gz"
expect_called "download https://github.com/tailscale/tailcat/releases/download/v0.7.0/checksums.txt"
expect_not_called "brew"
expect_not_called "launchctl"
expect_file ".local/bin/tailcat"
expect_called "tailcat genkey --key=herdogr --fixed-region"
expect_file "$UNIT"
expect_file_has "$UNIT" "serve --key=herdogr 8787"
expect_file_has "$UNIT" "$TCLOG"
expect_called "systemctl --user daemon-reload"
expect_called "systemctl --user enable dogr-tailcat.service"
expect_called "systemctl --user restart dogr-tailcat.service"
expect_order "systemctl --user restart" "collie start"
expect_env_line "COLLIE_PUBLIC_URL=http://tailcat.invalid/$TC_ADDRESS"
expect_out "enable-linger"
expect_no_out "$TC_ADDRESS"

run_case "tailcat: Linux arm64" STUB_OS=Linux STUB_ARCH=aarch64 -- --tailcat --yes
expect_rc 0
expect_called "tailcat_0.7.0_linux_arm64.tar.gz"

run_case "tailcat: Linux armv7" STUB_OS=Linux STUB_ARCH=armv7l -- --tailcat --yes
expect_rc 0
expect_called "tailcat_0.7.0_linux_armv7.tar.gz"

run_case "tailcat: a processor with no release" STUB_OS=Linux STUB_ARCH=i686 -- --tailcat --yes
expect_rc 5
expect_out "i686"
expect_not_called "download"
expect_not_called "collie start"

run_case "tailcat: the release address can be chosen" STUB_OS=Linux STUB_ARCH=x86_64 DOGR_TAILCAT_RELEASE_URL=https://example.test/tailcat -- --tailcat --yes
expect_rc 0
expect_called "download https://example.test/tailcat/tailcat_0.7.0_linux_amd64.tar.gz"
expect_called "download https://example.test/tailcat/checksums.txt"

run_case "tailcat: a version the checksum file does not list" STUB_OS=Linux STUB_ARCH=x86_64 DOGR_TAILCAT_VERSION=0.8.0 -- --tailcat --yes
expect_rc 5
expect_out "checksum"
expect_no_file ".local/bin/tailcat"
expect_not_called "collie start"

run_case "tailcat: the checksum does not match" STUB_OS=Linux STUB_ARCH=x86_64 STUB_TC_BAD_SUM=1 -- --tailcat --yes
expect_rc 5
expect_out "checksum"
expect_no_file ".local/bin/tailcat"
expect_not_called "systemctl"
expect_not_called "collie start"

run_case "tailcat: the download fails" STUB_OS=Linux STUB_ARCH=x86_64 STUB_DOWNLOAD=fail -- --tailcat --yes
expect_rc 5
expect_out "could not download"
expect_not_called "collie start"

# macOS needs Homebrew: the releases have no macOS file.
run_case "tailcat: macOS without Homebrew" STUB_OS=Darwin NO_BREW=1 -- --tailcat --yes
expect_rc 5
expect_out "Homebrew"
expect_not_called "collie start"

run_case "tailcat: Homebrew fails" STUB_OS=Darwin STUB_BREW_FAIL=1 -- --tailcat --yes
expect_rc 5
expect_out "brew install tailcat"
expect_not_called "tailcat genkey"
expect_not_called "collie start"

run_case "tailcat: already installed" STUB_OS=Darwin TAILCAT_INSTALLED=1 -- --tailcat --yes
expect_rc 0
expect_out "tailcat is already installed"
expect_not_called "brew"
expect_not_called "download"

# The key: made once, kept after that. Its relay region is baked into the address, which keeps the address the same.
run_case "tailcat: the key exists already" STUB_OS=Darwin TAILCAT_INSTALLED=1 TC_KEY=1 -- --tailcat --yes
expect_rc 0
expect_out "saved key"
expect_not_called "tailcat genkey --key"

run_case "tailcat: the key exists, a region is asked for" STUB_OS=Darwin TAILCAT_INSTALLED=1 TC_KEY=1 -- --tailcat --region fra --yes
expect_rc 0
expect_out "is kept"
expect_not_called "--region=fra"

run_case "tailcat: picking a region works on the third try" STUB_OS=Darwin TAILCAT_INSTALLED=1 STUB_GENKEY_FAILS=2 -- --tailcat --yes
expect_rc 0
expect_count "tailcat genkey --key=herdogr --fixed-region" 3

run_case "tailcat: picking a region never works" STUB_OS=Darwin TAILCAT_INSTALLED=1 STUB_GENKEY_FAILS=9 -- --tailcat --yes
expect_rc 4
expect_out "--region"
expect_not_called "launchctl"
expect_not_called "collie start"

run_case "tailcat: a region is named" STUB_OS=Darwin TAILCAT_INSTALLED=1 -- --tailcat --region fra --yes
expect_rc 0
expect_called "tailcat genkey --key=herdogr --region=fra"
expect_not_called "--fixed-region"

run_case "tailcat: a region is named with =" STUB_OS=Darwin TAILCAT_INSTALLED=1 -- --tailcat --region=nyc --yes
expect_rc 0
expect_called "tailcat genkey --key=herdogr --region=nyc"

run_case "tailcat: --region needs a value" -- --tailcat --region
expect_rc 1
expect_out "--region needs a value"

# A relay map (the phone's field for it): both ends must use the same one.
run_case "tailcat: a relay map" STUB_OS=Darwin TAILCAT_INSTALLED=1 -- --tailcat --derpmap-url https://relay.example.com/map.json --yes
expect_rc 0
expect_called "tailcat genkey --key=herdogr --derpmap-url=https://relay.example.com/map.json --fixed-region"
expect_file_has "$PLIST" "<string>--derpmap-url=https://relay.example.com/map.json</string>"

run_case "tailcat: a relay map on Linux, with = and a query" STUB_OS=Linux STUB_ARCH=x86_64 -- --tailcat '--derpmap-url=https://relay.example.com/map.json?a=1&b=2' --yes
expect_rc 0
expect_file_has "$UNIT" "--derpmap-url=https://relay.example.com/map.json?a=1&b=2"

run_case "tailcat: the & of a relay map is escaped in the plist" STUB_OS=Darwin TAILCAT_INSTALLED=1 -- --tailcat '--derpmap-url=https://relay.example.com/map.json?a=1&b=2' --yes
expect_rc 0
expect_file_has "$PLIST" "map.json?a=1&amp;b=2"
expect_plist_valid

run_case "tailcat: a relay map implies the route" STUB_OS=Darwin TAILCAT_INSTALLED=1 -- --derpmap-url https://relay.example.com/map.json --yes
expect_rc 0
expect_called "tailcat genkey --key=herdogr"

run_case "tailcat: a relay map must be https" -- --tailcat --derpmap-url http://relay.example.com/map.json
expect_rc 1
expect_out "https://"

run_case "tailcat: a relay map with no host" -- --tailcat --derpmap-url https://
expect_rc 1

run_case "tailcat: a relay map with a user name" -- --tailcat --derpmap-url https://me@relay.example.com/map.json
expect_rc 1
expect_out "user name"

# shellcheck disable=SC2016  # the dollar sign is the point: it must reach the script as it is
run_case "tailcat: a relay map with odd characters" -- --tailcat --derpmap-url 'https://relay.example.com/$HOME'
expect_rc 1
expect_out "characters"

run_case "tailcat: a relay map with a space" -- --tailcat --derpmap-url 'https://relay.example.com/a b'
expect_rc 1

run_case "tailcat: --derpmap-url needs a value" -- --tailcat --derpmap-url
expect_rc 1
expect_out "--derpmap-url needs a value"

run_case "tailcat: two ways at once" -- --tailcat --proxy --url https://collie.example.com
expect_rc 1
expect_out "choose one way"

# The service and its address.
run_case "tailcat: the service prints no address, an old log is not trusted" STUB_OS=Darwin TAILCAT_INSTALLED=1 STUB_TC_NO_ADDRESS=1 TC_OLDLOG=1 -- --tailcat --yes
expect_rc 4
expect_out "address"
expect_not_called "collie start"
expect_not_called "collie pair"
expect_no_env "tailcat.invalid"

run_case "tailcat: a new address replaces the one in an old log" STUB_OS=Darwin TAILCAT_INSTALLED=1 TC_OLDLOG=1 -- --tailcat --yes
expect_rc 0
expect_env_line "COLLIE_PUBLIC_URL=http://tailcat.invalid/$TC_ADDRESS"

run_case "tailcat: launchd cannot start the service" STUB_OS=Darwin TAILCAT_INSTALLED=1 STUB_LAUNCH_FAIL=1 -- --tailcat --yes
expect_rc 4
expect_out "launchctl"
expect_not_called "collie start"

run_case "tailcat: systemd cannot start the service" STUB_OS=Linux STUB_ARCH=x86_64 TAILCAT_INSTALLED=1 STUB_LAUNCH_FAIL=1 -- --tailcat --yes
expect_rc 4
expect_out "systemctl"
expect_not_called "collie start"

# What goes into Collie's .env.
run_case "tailcat: another Collie port" STUB_OS=Darwin TAILCAT_INSTALLED=1 ENVFILE="COLLIE_PORT=9000" -- --tailcat --yes
expect_rc 0
expect_file_has "$PLIST" "<string>9000</string>"
expect_env_line "COLLIE_PUBLIC_HOSTS=127.0.0.1:9000"
expect_env_line "COLLIE_PUBLIC_URL=http://tailcat.invalid:9000/$TC_ADDRESS"

run_case "tailcat: a wide bind is taken back" STUB_OS=Darwin TAILCAT_INSTALLED=1 ENVFILE="COLLIE_HOST=192.168.1.5" -- --tailcat --yes
expect_rc 0
expect_env_line "COLLIE_HOST=127.0.0.1"

# Measured with a real Collie bridge: a leftover COLLIE_ALLOWED_ORIGINS of the proxy route does not stop a phone that
# pairs from its own origin, so it is left alone.
run_case "tailcat: a leftover COLLIE_ALLOWED_ORIGINS is left alone" STUB_OS=Darwin TAILCAT_INSTALLED=1 ENVFILE="COLLIE_ALLOWED_ORIGINS=https://collie.example.com" -- --tailcat --yes
expect_rc 0
expect_env_line "COLLIE_ALLOWED_ORIGINS=https://collie.example.com"

run_case "tailcat: the same settings again change nothing" STUB_OS=Darwin TAILCAT_INSTALLED=1 TC_KEY=1 ENVFILE="COLLIE_SKIP_SERVE=1
COLLIE_PUBLIC_HOSTS=127.0.0.1:8787
COLLIE_PUBLIC_URL=http://tailcat.invalid/$TC_ADDRESS" -- --tailcat --yes
expect_rc 0
expect_not_called "collie restart"
expect_called "launchctl bootout"

run_case "tailcat: an older address is replaced and Collie restarted" STUB_OS=Darwin TAILCAT_INSTALLED=1 TC_KEY=1 ENVFILE="COLLIE_SKIP_SERVE=1
COLLIE_PUBLIC_HOSTS=127.0.0.1:8787
COLLIE_PUBLIC_URL=http://tailcat.invalid/tcOLD" -- --tailcat --yes
expect_rc 0
expect_env_line "COLLIE_PUBLIC_URL=http://tailcat.invalid/$TC_ADDRESS"
expect_called "collie restart"

run_case "tailcat: Collie ignores the settings" STUB_OS=Darwin TAILCAT_INSTALLED=1 STUB_IGNORE_ENV=1 -- --tailcat --yes
expect_rc 3
expect_out "did not pick up"
expect_not_called "collie pair"

# The questions: tailcat is the first of the three "other" ways.
run_case "tailcat: through the route questions" STUB_OS=Darwin TAILCAT_INSTALLED=1 ASK=n,1,y --
expect_rc 0
expect_called "tailcat genkey --key=herdogr"
expect_called "collie pair"

run_case "help names the tailcat route" -- --help
expect_rc 0
expect_out "--tailcat"
expect_out "--derpmap-url"
expect_out "--region"

# ---- the iroh route -------------------------------------------------------------------------------------------------------

PLIST=Library/LaunchAgents/dev.dogr.iroh.plist
UNIT=.config/systemd/user/dogr-iroh.service
IRDIRH=.config/dogr/iroh
# ir_url: the address Collie must be given, from the id of the stub ticket and the secret name the run made
ir_url() { printf 'http://iroh.invalid/ir%s%s' "$IR_ID" "$(cat "$sandbox/home/$IRDIRH/alpn" 2>/dev/null)"; }
IR_REL=https://github.com/n0-computer/dumbpipe/releases/download/v0.40.1

# macOS from nothing: the release is downloaded and checked, the keys are made, launchd runs the runner, the settings go into the
# .env, and the pairing code comes last.
run_case "iroh: macOS from nothing" STUB_OS=Darwin STUB_ARCH=arm64 -- --iroh --yes
expect_rc 0
expect_called "download $IR_REL/dumbpipe-v0.40.1-darwin-aarch64.tar.gz"
expect_file ".local/bin/dumbpipe"
expect_called "dumbpipe generate-ticket (key of 64 characters)"
expect_file "$IRDIRH/secret"
expect_file "$IRDIRH/alpn"
expect_file "$IRDIRH/run.sh"
expect_mode "$IRDIRH" 700
expect_mode "$IRDIRH/secret" 600
expect_mode "$IRDIRH/alpn" 600
expect_mode "$IRDIRH/run.sh" 700
expect_file_has "$IRDIRH/run.sh" "listen-tcp --host 127.0.0.1:8787 --custom-alpn"
expect_file_has "$IRDIRH/run.sh" ".local/bin/dumbpipe"
expect_file_lacks "$IRDIRH/run.sh" "$(cat "$sandbox/home/$IRDIRH/secret" 2>/dev/null)"
expect_file_lacks "$IRDIRH/run.sh" "$(cat "$sandbox/home/$IRDIRH/alpn" 2>/dev/null)"
expect_called "launchctl bootstrap gui/"
expect_file "$PLIST"
expect_file_has "$PLIST" "$IRDIRH/run.sh"
expect_file_has "$PLIST" ".local/state/dogr/iroh.log"
expect_plist_valid
expect_env_line "COLLIE_SKIP_SERVE=1"
expect_env_line "COLLIE_PUBLIC_HOSTS=127.0.0.1:8787"
expect_env_line "COLLIE_PUBLIC_URL=$(ir_url)"
expect_order "download $IR_REL" "dumbpipe generate-ticket"
expect_order "dumbpipe generate-ticket" "launchctl bootstrap"
expect_order "launchctl bootout" "launchctl bootstrap"
expect_order "launchctl bootstrap" "collie start"
expect_order "collie start" "collie pair"
expect_not_called "brew"
expect_not_called "systemctl"
expect_not_called "health http://iroh.invalid"
expect_out "ABCD2345"
expect_out "several seconds"
expect_out "relay"
# The address is a secret: the script never prints it itself (only Collie's QR code does), nor the key or the name.
expect_no_out "$IR_ID"
expect_no_out "$(cat "$sandbox/home/$IRDIRH/secret" 2>/dev/null)"
expect_no_out "$(cat "$sandbox/home/$IRDIRH/alpn" 2>/dev/null)"

# The plan says everything, changes nothing.
run_case "iroh: dry run on macOS" STUB_OS=Darwin STUB_ARCH=arm64 -- --iroh --dry-run
expect_rc 0
expect_out "Install dumbpipe 0.40.1"
expect_out "dumbpipe-v0.40.1-darwin-aarch64.tar.gz"
expect_out "secret key"
expect_out "launchd"
expect_out "COLLIE_PUBLIC_URL"
expect_out "<your iroh address>"
expect_out "public iroh relay"
expect_out "Dry run: nothing was changed."
expect_not_called "download"
expect_not_called "launchctl"
expect_not_called "dumbpipe"
expect_not_called "collie start"
expect_no_file "$PLIST"
expect_no_file "$IRDIRH"
expect_no_file ".config/collie/.env"

run_case "iroh: dry run on Linux names the download" STUB_OS=Linux STUB_ARCH=x86_64 -- --iroh --dry-run
expect_rc 0
expect_out "dumbpipe-v0.40.1-linux-x86_64.tar.gz"
expect_out "systemd"
expect_not_called "download"

run_case "iroh: dry run on Linux arm64" STUB_OS=Linux STUB_ARCH=aarch64 -- --iroh --dry-run
expect_rc 0
expect_out "dumbpipe-v0.40.1-linux-aarch64.tar.gz"

run_case "iroh: declined at the question" STUB_OS=Darwin STUB_ARCH=arm64 ASK=n -- --iroh
expect_rc 6
expect_not_called "download"
expect_not_called "launchctl"
expect_no_file "$PLIST"
expect_no_file "$IRDIRH"

# Linux from nothing: systemd --user runs the runner.
run_case "iroh: Linux from nothing" STUB_OS=Linux STUB_ARCH=x86_64 -- --iroh --yes
expect_rc 0
expect_called "download $IR_REL/dumbpipe-v0.40.1-linux-x86_64.tar.gz"
expect_not_called "launchctl"
expect_not_called "brew"
expect_file ".local/bin/dumbpipe"
expect_file "$UNIT"
expect_file_has "$UNIT" "$IRDIRH/run.sh"
expect_file_has "$UNIT" ".local/state/dogr/iroh.log"
expect_called "systemctl --user daemon-reload"
expect_called "systemctl --user enable dogr-iroh.service"
expect_called "systemctl --user restart dogr-iroh.service"
expect_order "systemctl --user restart" "collie start"
expect_env_line "COLLIE_PUBLIC_URL=$(ir_url)"
expect_out "enable-linger"
expect_no_out "$IR_ID"

run_case "iroh: a processor with no release" STUB_OS=Linux STUB_ARCH=armv7l -- --iroh --yes
expect_rc 5
expect_out "armv7l"
expect_not_called "download"
expect_not_called "collie start"

run_case "iroh: the release address can be chosen" STUB_OS=Linux STUB_ARCH=x86_64 DOGR_DUMBPIPE_RELEASE_URL=https://example.test/dp -- --iroh --yes
expect_rc 0
expect_called "download https://example.test/dp/dumbpipe-v0.40.1-linux-x86_64.tar.gz"

# Without a checksum override the file must have the digest the script carries: the stub does not.
run_case "iroh: the checksum does not match" STUB_OS=Linux STUB_ARCH=x86_64 DOGR_DUMBPIPE_SHA256= -- --iroh --yes
expect_rc 5
expect_out "checksum"
expect_no_file ".local/bin/dumbpipe"
expect_not_called "collie start"

run_case "iroh: the download fails" STUB_OS=Linux STUB_ARCH=x86_64 STUB_DOWNLOAD=fail -- --iroh --yes
expect_rc 5
expect_out "could not download"
expect_not_called "collie start"

# dumbpipe that is there already.
run_case "iroh: dumbpipe is installed already" STUB_OS=Darwin STUB_ARCH=arm64 IROH_INSTALLED=1 -- --iroh --yes
expect_rc 0
expect_not_called "download"
expect_no_file ".local/bin/dumbpipe"
expect_file_has "$IRDIRH/run.sh" "/path/dumbpipe"

run_case "iroh: a dumbpipe that is too old is passed over" STUB_OS=Darwin STUB_ARCH=arm64 IROH_INSTALLED=old -- --iroh --yes
expect_rc 0
expect_called "download $IR_REL/dumbpipe-v0.40.1-darwin-aarch64.tar.gz"
expect_file ".local/bin/dumbpipe"
expect_file_has "$IRDIRH/run.sh" ".local/bin/dumbpipe"

run_case "iroh: a dumbpipe without --custom-alpn is passed over" STUB_OS=Darwin STUB_ARCH=arm64 IROH_INSTALLED=1 STUB_IR_NO_ALPN=1 -- --iroh --yes
expect_rc 5
expect_called "download"

# The keys.
run_case "iroh: saved keys are used again" STUB_OS=Darwin STUB_ARCH=arm64 IROH_INSTALLED=1 IR_KEYS=1 -- --iroh --yes
expect_rc 0
expect_out "using the saved secret"
expect_out "using the saved alpn"
expect_file_has "$IRDIRH/secret" "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
expect_env_line "COLLIE_PUBLIC_URL=http://iroh.invalid/ir${IR_ID}bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

run_case "iroh: a saved key that is not a key is replaced" STUB_OS=Darwin STUB_ARCH=arm64 IROH_INSTALLED=1 IR_KEYS=bad -- --iroh --yes
expect_rc 0
expect_file_lacks "$IRDIRH/secret" "not a key"
expect_file_has "$IRDIRH/alpn" "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
expect_called "dumbpipe generate-ticket (key of 64 characters)"

run_case "iroh: a ticket that cannot be read" STUB_OS=Darwin STUB_ARCH=arm64 IROH_INSTALLED=1 STUB_IR_TICKET=endpointzzzz -- --iroh --yes
expect_rc 4
expect_out "cannot read"
expect_not_called "launchctl bootstrap"
expect_not_called "collie start"

# The service and its ticket.
run_case "iroh: the service prints no ticket, an old log is not trusted" STUB_OS=Darwin STUB_ARCH=arm64 IROH_INSTALLED=1 STUB_IR_NO_TICKET=1 IR_OLDLOG=1 -- --iroh --yes
expect_rc 4
expect_out "ticket"
expect_not_called "collie start"
expect_not_called "collie pair"
expect_no_env "iroh.invalid"

run_case "iroh: a new ticket replaces the one in an old log" STUB_OS=Darwin STUB_ARCH=arm64 IROH_INSTALLED=1 IR_OLDLOG=1 -- --iroh --yes
expect_rc 0
expect_env_line "COLLIE_PUBLIC_URL=$(ir_url)"

run_case "iroh: the running service has another endpoint id" STUB_OS=Darwin STUB_ARCH=arm64 IROH_INSTALLED=1 STUB_IR_LOG_TICKET=$IR_TICKET_OTHER -- --iroh --yes
expect_rc 4
expect_out "another endpoint id"
expect_not_called "collie start"
expect_no_env "iroh.invalid"

run_case "iroh: the relay cannot be reached" STUB_OS=Darwin STUB_ARCH=arm64 IROH_INSTALLED=1 STUB_IR_RELAY_WARN=1 -- --iroh --yes
expect_rc 0
expect_out "could not reach its relay"
expect_called "collie pair"

run_case "iroh: launchd cannot start the service" STUB_OS=Darwin STUB_ARCH=arm64 IROH_INSTALLED=1 STUB_LAUNCH_FAIL=1 -- --iroh --yes
expect_rc 4
expect_out "launchctl"
expect_not_called "collie start"

run_case "iroh: systemd cannot start the service" STUB_OS=Linux STUB_ARCH=x86_64 IROH_INSTALLED=1 STUB_LAUNCH_FAIL=1 -- --iroh --yes
expect_rc 4
expect_out "systemctl"
expect_not_called "collie start"

# A relay server of your own.
run_case "iroh relay: no relay asked, the service line is the old one" STUB_OS=Darwin STUB_ARCH=arm64 IROH_INSTALLED=1 -- --iroh --yes
expect_rc 0
expect_file_lacks "$IRDIRH/run.sh" "--relay"

run_case "iroh relay: a dumbpipe that has the option is used as it is" STUB_OS=Darwin STUB_ARCH=arm64 IROH_INSTALLED=relay -- --iroh --relay-url https://relay.example.com --yes
expect_rc 0
expect_not_called "cargo"
expect_not_called "download"
expect_file_has "$IRDIRH/run.sh" "listen-tcp --host 127.0.0.1:8787 --relay 'https://relay.example.com' --custom-alpn"
expect_out "your relay server (https://relay.example.com)"
expect_env_line "COLLIE_PUBLIC_URL=$(ir_url)"

run_case "iroh relay: the option alone means the iroh route" STUB_OS=Darwin STUB_ARCH=arm64 IROH_INSTALLED=relay -- --relay-url=https://relay.example.com:7842 --yes
expect_rc 0
expect_file_has "$IRDIRH/run.sh" "--relay 'https://relay.example.com:7842'"

run_case "iroh relay: no dumbpipe yet, it is built from the pinned commit" STUB_OS=Linux STUB_ARCH=x86_64 CARGO=1 -- --iroh --relay-url https://relay.example.com --yes
expect_rc 0
expect_called "cargo install --git https://github.com/n0-computer/dumbpipe --rev e2181df077ff --locked --force --root"
expect_not_called "download"
expect_file ".config/dogr/iroh/bin/dumbpipe"
expect_no_file ".local/bin/dumbpipe"
expect_file_has "$IRDIRH/run.sh" ".config/dogr/iroh/bin/dumbpipe"
expect_file_has "$IRDIRH/run.sh" "--relay 'https://relay.example.com'"

run_case "iroh relay: a released dumbpipe without the option is passed over" STUB_OS=Darwin STUB_ARCH=arm64 IROH_INSTALLED=1 CARGO=1 -- --iroh --relay-url https://relay.example.com --yes
expect_rc 0
expect_called "cargo install"
expect_file_has "$IRDIRH/run.sh" ".config/dogr/iroh/bin/dumbpipe"

run_case "iroh relay: the build needs cargo" STUB_OS=Linux STUB_ARCH=x86_64 -- --iroh --relay-url https://relay.example.com --yes
expect_rc 5
expect_out "needs Rust's cargo"
expect_not_called "systemctl"
expect_not_called "collie start"

run_case "iroh relay: a failed build changes nothing else" STUB_OS=Linux STUB_ARCH=x86_64 CARGO=1 STUB_CARGO_FAIL=1 -- --iroh --relay-url https://relay.example.com --yes
expect_rc 5
expect_out "could not build dumbpipe"
expect_not_called "systemctl"
expect_no_file "$IRDIRH/run.sh"

run_case "iroh relay: the pinned commit can be chosen" STUB_OS=Linux STUB_ARCH=x86_64 CARGO=1 DOGR_DUMBPIPE_GIT=https://example.test/dp.git DOGR_DUMBPIPE_REV=abc123 -- --iroh --relay-url https://relay.example.com --yes
expect_rc 0
expect_called "cargo install --git https://example.test/dp.git --rev abc123"

run_case "iroh relay: plain http is fine on the local network" STUB_OS=Darwin STUB_ARCH=arm64 IROH_INSTALLED=relay -- --iroh --relay-url http://192.168.1.20:3340 --yes
expect_rc 0
expect_file_has "$IRDIRH/run.sh" "--relay 'http://192.168.1.20:3340'"

run_case "iroh relay: plain http is refused on the internet" STUB_OS=Darwin STUB_ARCH=arm64 IROH_INSTALLED=relay -- --iroh --relay-url http://relay.example.com --yes
expect_rc 1
expect_out "plain http is allowed"
expect_not_called "launchctl"

run_case "iroh relay: another scheme is refused" STUB_OS=Darwin STUB_ARCH=arm64 IROH_INSTALLED=relay -- --iroh --relay-url ftp://relay.example.com --yes
expect_rc 1
expect_out "must start with https://"

run_case "iroh relay: a user name is refused" STUB_OS=Darwin STUB_ARCH=arm64 IROH_INSTALLED=relay -- --iroh --relay-url https://me:pw@relay.example.com --yes
expect_rc 1
expect_out "user name"

run_case "iroh relay: a query is refused" STUB_OS=Darwin STUB_ARCH=arm64 IROH_INSTALLED=relay -- --iroh --relay-url "https://relay.example.com/?k=v" --yes
expect_rc 1
expect_out "query or a fragment"

# shellcheck disable=SC2016  # the $( ) is meant to be passed on as it is, not expanded
run_case "iroh relay: odd characters are refused" STUB_OS=Darwin STUB_ARCH=arm64 IROH_INSTALLED=relay -- --iroh --relay-url 'https://relay.example.com/$(x)' --yes
expect_rc 1
expect_out "does not pass on"

run_case "iroh relay: the option needs a value" STUB_OS=Darwin STUB_ARCH=arm64 -- --iroh --relay-url
expect_rc 1
expect_out "--relay-url needs a value"

run_case "iroh relay: it does not mix with another route" STUB_OS=Darwin STUB_ARCH=arm64 -- --tailscale --relay-url https://relay.example.com --yes
expect_rc 1

run_case "iroh relay: dry run names the build and the relay" STUB_OS=Darwin STUB_ARCH=arm64 CARGO=1 -- --iroh --relay-url https://relay.example.com --dry-run
expect_rc 0
expect_out "Build a dumbpipe that can use your own relay server"
expect_out "relay server https://relay.example.com"
expect_not_called "cargo"
expect_not_called "launchctl"

run_case "iroh relay: the relay cannot be reached" STUB_OS=Darwin STUB_ARCH=arm64 IROH_INSTALLED=relay STUB_IR_RELAY_WARN=1 -- --iroh --relay-url https://relay.example.com --yes
expect_rc 0
expect_out "could not reach your relay server (https://relay.example.com)"

# What goes into Collie's .env.
run_case "iroh: another Collie port" STUB_OS=Darwin STUB_ARCH=arm64 IROH_INSTALLED=1 ENVFILE="COLLIE_PORT=9000" -- --iroh --yes
expect_rc 0
expect_file_has "$IRDIRH/run.sh" "127.0.0.1:9000"
expect_env_line "COLLIE_PUBLIC_HOSTS=127.0.0.1:9000"
expect_env_line "COLLIE_PUBLIC_URL=$(ir_url)"

run_case "iroh: a wide bind is taken back" STUB_OS=Darwin STUB_ARCH=arm64 IROH_INSTALLED=1 ENVFILE="COLLIE_HOST=192.168.1.5" -- --iroh --yes
expect_rc 0
expect_env_line "COLLIE_HOST=127.0.0.1"

run_case "iroh: the same settings again change nothing" STUB_OS=Darwin STUB_ARCH=arm64 IROH_INSTALLED=1 IR_KEYS=1 ENVFILE="COLLIE_SKIP_SERVE=1
COLLIE_PUBLIC_HOSTS=127.0.0.1:8787
COLLIE_PUBLIC_URL=http://iroh.invalid/ir${IR_ID}bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" -- --iroh --yes
expect_rc 0
expect_not_called "collie restart"
expect_called "launchctl bootout gui/"

run_case "iroh: an older address is replaced and Collie restarted" STUB_OS=Darwin STUB_ARCH=arm64 IROH_INSTALLED=1 IR_KEYS=1 ENVFILE="COLLIE_SKIP_SERVE=1
COLLIE_PUBLIC_HOSTS=127.0.0.1:8787
COLLIE_PUBLIC_URL=http://iroh.invalid/irOLD" -- --iroh --yes
expect_rc 0
expect_env_line "COLLIE_PUBLIC_URL=http://iroh.invalid/ir${IR_ID}bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
expect_called "collie restart"

run_case "iroh: Collie ignores the settings" STUB_OS=Darwin STUB_ARCH=arm64 IROH_INSTALLED=1 STUB_IGNORE_ENV=1 -- --iroh --yes
expect_rc 3
expect_out "did not pick up"
expect_not_called "collie pair"

# The questions: iroh is the fourth of the "other" ways.
run_case "iroh: through the route questions" STUB_OS=Darwin STUB_ARCH=arm64 IROH_INSTALLED=1 ASK=n,4,y --
expect_rc 0
expect_called "dumbpipe generate-ticket"
expect_called "collie pair"

run_case "iroh: the route question takes the word too" STUB_OS=Darwin STUB_ARCH=arm64 IROH_INSTALLED=1 ASK=n,iroh,y --
expect_rc 0
expect_called "dumbpipe generate-ticket"

run_case "iroh: two ways at once" -- --iroh --tailcat
expect_rc 1
expect_out "choose one way"

run_case "iroh: two ways at once, the other way round" -- --proxy --url https://collie.example.com --iroh
expect_rc 1
expect_out "choose one way"

run_case "help names the iroh route" -- --help
expect_rc 0
expect_out "--iroh"
expect_out "dumbpipe"

# ---- the SSH route --------------------------------------------------------------------------------------------------------

# The key of the phone (the base64 part of an ssh-ed25519 line), another one, the fingerprint the stub ssh-keygen prints and what the
# link carries of it (URL-safe), and the user the script logs the phone in as.
SSH_KEY=AAAAC3NzaC1lZDI1NTE5AAAAIGq4Z9mV0dPq3sT1uWx7YcRk2NfB8hLjAe5oIvDpXzQ1
SSH_KEY2=AAAAC3NzaC1lZDI1NTE5AAAAIPm3Zc8vKq1nXb5tR7yUe0hGjWd2LsA4oFiTxC6NuHk9
SSH_FP_LINK=Ab-cdEFgh_ijKLmnoPQrstUVwxYZ0123456789abcde
SSH_USER_NOW=$(id -un)
AUTH=.ssh/authorized_keys
ssh_line() { printf 'restrict,port-forwarding,permitopen="127.0.0.1:%s",command="false" ssh-ed25519 %s dogr-phone' "$1" "$2"; }
ssh_url() { printf 'http://ssh.invalid/%s:%s:%s:%s' "$1" "$2" "$3" "$SSH_USER_NOW"; }

# From nothing: no installer runs, the phone's key gets its one restricted line, the settings go into the .env, the pairing code comes last.
run_case "ssh: macOS with a key" STUB_OS=Darwin -- --ssh --ssh-key $SSH_KEY --yes
expect_rc 0
expect_called "nc -z 127.0.0.1 22"
expect_called "ssh-keygen -lf $sandbox/hostkey.pub -E sha256"
expect_file "$AUTH"
expect_file_has "$AUTH" "$(ssh_line 8787 $SSH_KEY)"
expect_mode "$AUTH" 600
expect_mode ".ssh" 700
expect_env_line "COLLIE_SKIP_SERVE=1"
expect_env_line "COLLIE_PUBLIC_HOSTS=127.0.0.1:8787"
expect_env_line "COLLIE_PUBLIC_URL=$(ssh_url 22 $SSH_FP_LINK 8787)"
expect_order "collie start" "collie pair"
expect_not_called "brew"
expect_not_called "launchctl"
expect_not_called "systemctl"
expect_not_called "dumbpipe"
expect_not_called "tailcat"
expect_not_called "download "
expect_out "ABCD2345"
expect_out "Letting the phone's key forward to Collie"
expect_out "through SSH"
expect_out "The link has no host name"
expect_no_out "$SSH_KEY"

# --ssh-key alone names the route; the plan says everything and changes nothing.
run_case "ssh: --ssh-key implies --ssh, dry run" STUB_OS=Darwin -- --ssh-key $SSH_KEY --dry-run
expect_rc 0
expect_out "Install nothing"
expect_out "Add one line to"
expect_out "127.0.0.1:8787"
expect_out "no shell, no other port"
expect_out "Dry run: nothing was changed."
expect_no_file "$AUTH"
expect_not_called "collie start"

# With no key the phone signs in with the password: authorized_keys stays untouched.
run_case "ssh: no key, the password" STUB_OS=Darwin -- --ssh --yes
expect_rc 0
expect_no_file "$AUTH"
expect_out "signs in with your account's password"
expect_env_line "COLLIE_PUBLIC_URL=$(ssh_url 22 $SSH_FP_LINK 8787)"

# Lines of the user stay; the new one goes at the end; a file of mode 644 becomes private.
run_case "ssh: other keys in authorized_keys stay" STUB_OS=Darwin AUTHKEYS="ssh-ed25519 AAAAOTHER me@laptop" -- --ssh --ssh-key $SSH_KEY --yes
expect_rc 0
expect_file_has "$AUTH" "ssh-ed25519 AAAAOTHER me@laptop"
expect_file_has "$AUTH" "$(ssh_line 8787 $SSH_KEY)"
expect_mode "$AUTH" 600

# Run again: the line is there already, so nothing is added twice.
run_case "ssh: the line is there already" STUB_OS=Darwin AUTHKEYS="$(ssh_line 8787 $SSH_KEY)" -- --ssh --ssh-key $SSH_KEY --yes
expect_rc 0
expect_out "has the line already"
if [ "$(grep -c "$SSH_KEY" "$sandbox/home/$AUTH")" = 1 ]; then ok; else bad "the line was added twice"; fi

# An earlier run for another port: its line is replaced, not kept next to the new one.
run_case "ssh: the line of an earlier run is replaced" STUB_OS=Darwin AUTHKEYS="ssh-ed25519 AAAAOTHER me@laptop
$(ssh_line 9999 $SSH_KEY)" -- --ssh --ssh-key $SSH_KEY --yes
expect_rc 0
expect_file_has "$AUTH" "ssh-ed25519 AAAAOTHER me@laptop"
expect_file_has "$AUTH" "$(ssh_line 8787 $SSH_KEY)"
expect_file_lacks "$AUTH" "127.0.0.1:9999"
if [ "$(grep -c "$SSH_KEY" "$sandbox/home/$AUTH")" = 1 ]; then ok; else bad "the old line is still there"; fi

# Another key of this script stays: each machine has its own.
run_case "ssh: the line for another key stays" STUB_OS=Darwin AUTHKEYS="$(ssh_line 8787 $SSH_KEY2)" -- --ssh --ssh-key $SSH_KEY --yes
expect_rc 0
expect_file_has "$AUTH" "$(ssh_line 8787 $SSH_KEY2)"
expect_file_has "$AUTH" "$(ssh_line 8787 $SSH_KEY)"

# A line of the user's own that lets the key in: left as it is, no second line.
run_case "ssh: a line of the user's own holds the key" STUB_OS=Darwin AUTHKEYS="ssh-ed25519 $SSH_KEY mine" -- --ssh --ssh-key $SSH_KEY --yes
expect_rc 0
expect_file_lacks "$AUTH" "dogr-phone"
expect_out "through a line of yours"

# The port of Collie and of the SSH server show in the line and in the link.
run_case "ssh: other ports" STUB_OS=Darwin ENVFILE="COLLIE_PORT=9000" -- --ssh-port 2222 --ssh-key $SSH_KEY --yes
expect_rc 0
expect_called "nc -z 127.0.0.1 2222"
expect_file_has "$AUTH" "$(ssh_line 9000 $SSH_KEY)"
expect_env_line "COLLIE_PUBLIC_HOSTS=127.0.0.1:9000"
expect_env_line "COLLIE_PUBLIC_URL=$(ssh_url 2222 $SSH_FP_LINK 9000)"

# A computer with no ed25519 host key (or no ssh-keygen): the link says "none" and the phone asks about the key itself.
run_case "ssh: no host key file" STUB_OS=Darwin NO_HOSTKEY=1 -- --ssh --yes
expect_rc 0
expect_not_called "ssh-keygen"
expect_env_line "COLLIE_PUBLIC_URL=$(ssh_url 22 none 8787)"
run_case "ssh: no ssh-keygen" STUB_OS=Darwin NO_KEYGEN=1 -- --ssh --yes
expect_rc 0
expect_env_line "COLLIE_PUBLIC_URL=$(ssh_url 22 none 8787)"
run_case "ssh: a fingerprint of the wrong length" STUB_OS=Darwin STUB_SSH_FP=short -- --ssh --yes
expect_rc 0
expect_env_line "COLLIE_PUBLIC_URL=$(ssh_url 22 none 8787)"

# Collie must listen on loopback for this route.
run_case "ssh: COLLIE_HOST is brought back to loopback" STUB_OS=Darwin ENVFILE="COLLIE_HOST=0.0.0.0" -- --ssh --yes
expect_rc 0
expect_env_line "COLLIE_HOST=127.0.0.1"

# No SSH server: a warning with the way to turn it on, never a stop (it may listen on one address only).
run_case "ssh: nothing answers on the port (macOS)" STUB_OS=Darwin STUB_SSHD=down -- --ssh --yes
expect_rc 0
expect_out "nothing answers on port 22"
expect_out "Remote Login"
expect_out "Remember: nothing answered"
run_case "ssh: nothing answers on the port (Linux)" STUB_OS=Linux STUB_SSHD=down LINUX=1 -- --ssh --yes
expect_rc 0
expect_out "systemctl enable --now ssh"
run_case "ssh: no nc, no check" STUB_OS=Darwin NO_NC=1 -- --ssh --yes
expect_rc 0
expect_no_out "nothing answers"

# Values that cannot be used stop the script before anything changes.
run_case "ssh: a key with the wrong start" STUB_OS=Darwin -- --ssh --ssh-key AAAAB3NzaC1yc2EAAAADAQABAAABAQC7abcdefghijklmnopqrstuvwx --yes
expect_rc 1
expect_out "ssh-ed25519"
expect_not_called "collie start"
run_case "ssh: a key with the wrong length" STUB_OS=Darwin -- --ssh --ssh-key AAAAC3NzaC1lZDI1NTE5AAAAIshort --yes
expect_rc 1
expect_out "68 characters"
run_case "ssh: a key with spaces in it" STUB_OS=Darwin -- --ssh --ssh-key "ssh-ed25519 $SSH_KEY" --yes
expect_rc 1
run_case "ssh: a key is never echoed back" STUB_OS=Darwin -- --ssh --ssh-key "secret-password-1234" --yes
expect_rc 1
expect_no_out "secret-password-1234"
run_case "ssh: port zero" STUB_OS=Darwin -- --ssh --ssh-port 0 --yes
expect_rc 1
expect_out "--ssh-port needs a number"
run_case "ssh: port too big" STUB_OS=Darwin -- --ssh --ssh-port 70000 --yes
expect_rc 1
run_case "ssh: port is not a number" STUB_OS=Darwin -- --ssh --ssh-port abc --yes
expect_rc 1
run_case "ssh: --ssh-port needs a value" -- --ssh --ssh-port
expect_rc 1
expect_out "--ssh-port needs a value"
run_case "ssh: --ssh-key needs a value" -- --ssh --ssh-key
expect_rc 1
expect_out "--ssh-key needs a value"
expect_no_file "$AUTH"

# One way at a time, the question takes the number and the word, and the help names the route.
run_case "ssh: two ways at once" -- --ssh --iroh
expect_rc 1
expect_out "choose one way"
run_case "ssh: two ways at once, the other way round" -- --proxy --url https://collie.example.com --ssh-port 22
expect_rc 1
expect_out "choose one way"
run_case "ssh: the route question takes 5" STUB_OS=Darwin ASK=n,5,y --
expect_rc 0
expect_out "5) through SSH"
expect_env_line "COLLIE_PUBLIC_URL=$(ssh_url 22 $SSH_FP_LINK 8787)"
run_case "ssh: the route question takes the word too" STUB_OS=Darwin ASK=n,ssh,y --
expect_rc 0
expect_env_line "COLLIE_SKIP_SERVE=1"
run_case "help names the ssh route" -- --help
expect_rc 0
expect_out "--ssh-key"
expect_out "authorized_keys"
expect_out "--ssh-port"

# ---- download progress ----------------------------------------------------------------------------------------------------
# The installers (Collie's, herdr's, herdr-core's) download quietly. setup.sh puts a small `curl` in front of them that draws
# "12.3 / 45.6 MB" while a file comes in, but only on a terminal (or when DOGR_PROGRESS=always asks for it).

# No terminal (a log, a pipe): nothing is drawn and the installer's call reaches curl as it was.
run_case "progress: no terminal, no bar" COLLIE_INSTALLED=0 STUB_INSTALLER_BIG=1 -- --tailscale --yes
expect_rc 0
expect_called "download https://example.test/big.bin"
expect_not_called "curl -D"
expect_no_out " MB"

# Asked for: the installer's download is drawn with its size, its total and the percentage, and ends in 100%.
run_case "progress: drawn when asked, URL before -o" COLLIE_INSTALLED=0 STUB_INSTALLER_BIG=2 DOGR_PROGRESS=always -- --tailscale --yes
expect_rc 0
expect_called "curl -D"
expect_out "3.0 / 3.0 MB"
expect_out "(100%)"
expect_out "big.bin"
run_case "progress: drawn when asked, -o before URL" COLLIE_INSTALLED=0 STUB_INSTALLER_BIG=1 DOGR_PROGRESS=always -- --tailscale --yes
expect_rc 0
expect_out "3.0 / 3.0 MB"

# The size is rounded to a tenth of a megabyte and counted in millions of bytes, as Finder counts.
run_case "progress: megabytes" COLLIE_INSTALLED=0 STUB_INSTALLER_BIG=1 STUB_BIG_BYTES=47080721 DOGR_PROGRESS=always -- --tailscale --yes
expect_out "47.1 / 47.1 MB"

# A server that does not say how long the file is: only what has come in.
run_case "progress: no length" COLLIE_INSTALLED=0 STUB_INSTALLER_BIG=1 STUB_NO_LENGTH=1 DOGR_PROGRESS=always -- --tailscale --yes
expect_rc 0
expect_out "3.0 MB"
expect_no_out "/ 3.0 MB"

# A small file (a script, a checksum) is not worth a bar.
run_case "progress: small files are quiet" COLLIE_INSTALLED=0 STUB_INSTALLER_BIG=1 STUB_BIG_BYTES=5000 DOGR_PROGRESS=always -- --tailscale --yes
expect_rc 0
expect_no_out " MB"

# DOGR_PROGRESS=never switches it off even on a terminal.
run_case "progress: never" COLLIE_INSTALLED=0 STUB_INSTALLER_BIG=1 DOGR_PROGRESS=never -- --tailscale --yes
expect_rc 0
expect_not_called "curl -D"
expect_no_out " MB"

# A download that fails still ends the run the way it did before: the installer stops, the script says so.
run_case "progress: a failing download" COLLIE_INSTALLED=0 STUB_INSTALLER_BIG=1 STUB_BIG_FAIL=1 DOGR_PROGRESS=always -- --tailscale --yes
expect_rc 5
expect_out "installer failed"

# The script's own download (the tailcat release on Linux) goes through the same wrapper.
run_case "progress: the iroh download" STUB_OS=Linux STUB_ARCH=x86_64 DOGR_PROGRESS=always -- --iroh --yes
expect_rc 0
run_case "progress: the tailcat download" STUB_OS=Linux STUB_ARCH=x86_64 DOGR_PROGRESS=always -- --tailcat --yes
expect_rc 0
expect_called "curl -D"
expect_called "download https://github.com/tailscale/tailcat/releases/download/v0.7.0/tailcat_0.7.0_linux_amd64.tar.gz"

# ---- the push keys ------------------------------------------------------------------------------------------------------
# Collie's push is off until its .env holds a key pair. The script makes them with `collie push-keys` before the first start.

# A new install: the keys are written before Collie ever runs, so nothing needs a restart. The "Next:" steps are not repeated.
run_case "push keys: made before the first start" COLLIE_INSTALLED=0 STUB_PUSH_KEYS=new -- --tailscale --yes
expect_rc 0
expect_out "Make Collie's push keys with 'collie push-keys'"
expect_out "wrote COLLIE_VAPID_PUBLIC"
expect_no_out "Next:"
expect_no_out "collie push test"
expect_env_line "COLLIE_VAPID_PUBLIC=stub-public"
expect_order "collie push-keys" "collie start"
expect_not_called "collie restart"

# A Collie that is installed may be running without the keys: it is restarted once, after they are written.
run_case "push keys: an installed Collie is restarted" STUB_PUSH_KEYS=new -- --tailscale --yes
expect_rc 0
expect_env_line "COLLIE_VAPID_PRIVATE=stub-private"
expect_order "collie push-keys" "collie restart"
expect_count "collie restart" 1
expect_out "Restarting Collie so it reads the changed settings"

# Another route that changes the .env as well still restarts only once.
run_case "push keys: with the settings of a route, one restart" STUB_PUSH_KEYS=new -- --lan --host 192.168.1.20 --yes
expect_rc 0
expect_env_line "COLLIE_VAPID_PUBLIC=stub-public"
expect_env_line "COLLIE_SKIP_SERVE=1"
expect_count "collie restart" 1

# Keys that are there are never replaced and never asked for again: no call, no restart.
run_case "push keys: already in the .env" STUB_PUSH_KEYS=new ENVFILE="COLLIE_VAPID_PUBLIC=old-public
COLLIE_VAPID_PRIVATE=old-private" -- --tailscale --yes
expect_rc 0
expect_out "push keys are already in"
expect_not_called "collie push-keys"
expect_not_called "collie restart"
expect_env_line "COLLIE_VAPID_PRIVATE=old-private"

# Only half a pair is not a pair: Collie's own command decides what to do with it.
run_case "push keys: half a pair" STUB_PUSH_KEYS=new ENVFILE="COLLIE_VAPID_PUBLIC=old-public" -- --tailscale --yes
expect_rc 0
expect_out "Make Collie's push keys with 'collie push-keys'"
expect_called "collie push-keys"

# Keys that sit in a .env the script cannot see (Herdr-managed installs): Collie refuses, the script says so and goes on.
run_case "push keys: Collie says they are there" -- --tailscale --yes
expect_rc 0
expect_called "collie push-keys"
expect_out "Collie already has push keys; they are left as they are."
expect_no_out "were not made"
expect_not_called "collie restart"

# A failure is not fatal: the rest of the setup works without notifications, and the warning says how to finish.
run_case "push keys: a failure only warns" STUB_PUSH_KEYS=fail -- --tailscale --yes
expect_rc 0
expect_out "could not write"
expect_out "warning: the push keys were not made (exit 1)"
expect_out "run 'collie push-keys' and then 'collie restart'"
expect_called "collie pair"
expect_not_called "collie restart"

# --no-push leaves Collie's push alone, and the plan does not mention it.
run_case "push keys: --no-push" STUB_PUSH_KEYS=new -- --tailscale --no-push --yes
expect_rc 0
expect_not_called "collie push-keys"
expect_no_out "push keys"
expect_no_env_line "COLLIE_VAPID_PUBLIC=stub-public"
expect_not_called "collie restart"

# A dry run says what would happen and writes nothing.
run_case "push keys: dry run" STUB_PUSH_KEYS=new -- --tailscale --dry-run
expect_rc 0
expect_out "Make Collie's push keys with 'collie push-keys'"
expect_not_called "collie push-keys"
expect_no_env_line "COLLIE_VAPID_PUBLIC=stub-public"

# The usage text names the option.
run_case "push keys: usage" -- --help
expect_rc 0
expect_out "--no-push"


# ---- shellcheck, when it is there -----------------------------------------------------------------------------------------
if command -v shellcheck >/dev/null 2>&1; then
    CASE="shellcheck"
    OUT=$(shellcheck -s sh "$SETUP" "$HERE/run.sh" 2>&1)
    LOG=/dev/null
    if [ -z "$OUT" ]; then ok; else bad "shellcheck has findings"; fi
else
    echo "(shellcheck not found: skipped)"
fi

echo ""
echo "passed: $PASS   failed: $FAIL"
[ "$FAIL" = 0 ]
