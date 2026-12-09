# Native Linux install for s0

`deploy/s0-install.sh` installs this fork as a native Linux server, without
Docker, and shares its port with the tailnet through `tailscale serve`.

    sudo bash deploy/s0-install.sh

It builds the Linux AppImage from the current branch, installs it with
`scripts/hosting/openbot-server-setup` (the same installer the official
`scripts/install-server.sh` uses), starts `openbot.service`, and then shares the
local API port with the tailnet.

After the script finishes, sign the server in to the account:

    sudo openbot login --name openbot-s0

Settings are read from the environment; see the header of the script.
