# Setup changes

What `bin/setup` creates outside ROOT, by version. Read the entries
between two versions before moving from one to the other.

## v2026.12.20.2

- Use of the unit is recorded as `SYSTEMD=yes` in `etc/service.env`, and
  its name is always `NAME.service`. To move an instance set up with
  v2026.12.20: add `SYSTEMD=yes` to `etc/service.env`, deploy, then
  remove `etc/systemd`.

## v2026.12.20

- First version: the user unit `NAME.service`, recorded in `etc/systemd`.
