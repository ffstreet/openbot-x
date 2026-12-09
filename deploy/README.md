# Native Linux install for s0

`deploy/s0-install.sh` installs this fork as a native Linux
server, without Docker, and shares its port with the tailnet through
Tailscale serve.

    sudo bash deploy/s0-install.sh

It builds the Linux AppImage from the current branch, installs it with
`resources/hosting/openbot-server-setup` from that build (the same installer
the official `scripts/install-server.sh` uses), starts `openbot.service`, and
then shares the local API port with the tailnet.

The build takes 30 to 60 minutes: it downloads the voice runtime, the remote
desktop runtime and the cua driver, then builds the Electron app. The script
needs 10 GB free on `/` and runs as root.

After the script finishes, sign the server in to the account:

    sudo openbot login --name openbot-s0

That step needs a one-time code from your email, so the script stops before
it. Settings are read from the environment; see the header of the script.