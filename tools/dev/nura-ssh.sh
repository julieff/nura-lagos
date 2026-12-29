# Shared by the checks on the installed Nura system. Source it from the
# repository root.

# phone <command>: run a command on the phone over SSH and print its output.
phone() {
    ssh -i work/ssh/id_ed25519 -o BatchMode=yes -o ConnectTimeout=8 \
        -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
        user@172.16.42.1 "$1"
}
