# Setup

`app/bin/setup` lets the user's systemd manage an instance. Without it,
`app/bin/service` runs the container by itself, and nothing starts it at
boot.

For NAME in `etc/service.env`, setup:

- writes the user unit `~/.config/systemd/user/NAME.service` (under
  `$XDG_CONFIG_HOME` if set). It holds ROOT's absolute path and runs
  `app/bin/service container-start` and `container-stop`.
- runs `systemctl --user daemon-reload` and
  `systemctl --user enable NAME.service`.
- sets `SYSTEMD=yes` in `etc/service.env`, changing no other line. From
  then on `app/bin/service start` and `stop` go through
  `systemctl --user`.

It refuses while the instance runs; stop it first. The unit starts at
boot only if the user's systemd runs without a login
(`loginctl enable-linger`).

After moving ROOT, run setup again: the unit holds the old path.

To undo it:

    systemctl --user disable --now NAME.service
    rm ~/.config/systemd/user/NAME.service
    systemctl --user daemon-reload

and set `SYSTEMD=no` in `etc/service.env`.
