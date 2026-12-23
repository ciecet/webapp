# Setup changes

What `bin/setup` creates outside ROOT, and what else has to change in an
instance and its media tree, by version. Read the entries between two
versions before moving from one to the other.

## v2026.12.22

- `MediaBrowser` and `Album` take a `FolderTree` instead of a path. In
  `etc/site.rb`, make one for the media tree and give it to both, as the
  template does.
- Every folder of the media tree is watched by inotify. Where the tree has
  more folders than `sysctl fs.inotify.max_user_watches` allows, raise that.

## v2026.12.21.6

- Who may read what in the media tree is kept in a new form: settings that
  go for all below a folder, instead of a mark for each file. To move a
  media tree and the instances on it, stop them all, then run
  `tools/convert-access MEDIA BACKUP.tgz`. Every account can read the same
  files as before.
- In `etc/site.rb`, `Album` takes the list of users after its folder, as
  `MediaBrowser` does, and the `Session` of `/album` takes no `users:`
  anymore. Take the lines from the template.
- Google returns logins to `https://ciecet.net/oauth` instead of
  `/media`. Register it for the client in the Google console, and take the
  `/oauth` line of the template into `etc/site.rb`.
- To go back, stop the instances, delete the files (not folders) in every
  `.webapp/access` of the media tree, unpack the backup there, and put the
  old `etc/site.rb` back. Access given in between is lost.

## v2026.12.20.2

- Use of the unit is recorded as `SYSTEMD=yes` in `etc/service.env`, and
  its name is always `NAME.service`. To move an instance set up with
  v2026.12.20: add `SYSTEMD=yes` to `etc/service.env`, deploy, then
  remove `etc/systemd`.

## v2026.12.20

- First version: the user unit `NAME.service`, recorded in `etc/systemd`.
