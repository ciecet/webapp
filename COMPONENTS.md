# Writing a component

A component is any object with `call(ctx)`. One `ctx` is made per request.
Put the component in its own file next to `run.rb`, then wire it up in an
instance's `etc/site.rb`, which requires it by name.

```ruby
# hello.rb
class Hello
    def call ctx
        name = ctx.queries["name"] || "world"
        ctx.reply 200, "Content-Type: text/html"
        ctx.io.puts "<p>hello #{name.to_html}</p>"
    end
end

# etc/site.rb
require 'hello'
WebApp::AppMap.new(
    ...
    "/hello" => Hello.new,                       # /hello/... → Hello
    "/secret" => Session.new(Hello.new, users:), # same, login required
)
```

## Request

| | |
|---|---|
| `ctx.queries` | `{name => String}`. `+` is a space; the last value wins; names without `=` are left out |
| `ctx.cookies` | `{name => String}` |
| `ctx.content` | request body (String), or nil when there is none |
| `ctx.env` | the Rack env (`REQUEST_METHOD`, `HTTP_*` headers, ...) |
| `ctx.vars['APP_PATH']` | path below the mount point, decoded, as segments: `/hello/a/b` → `["a", "b"]`. `..` is removed |
| `ctx.vars['BASE_PATH']` | the mount point: `["hello"]` |
| `ctx.vars['HOST_ADDR']` | the Host header, e.g. `ciecet.net` |

Before changing anything for a logged-in user, call
`ctx.require_same_site`. It answers 403 unless the request comes from a page
of this site; a link (GET) never does, so make changes with POST, PUT or
DELETE.

## Response

Call `ctx.reply status, "Name: value", ...` **once**. Then give the body
in **one** of two ways:

- `ctx.io.write` / `ctx.io.puts`. The output is buffered and Content-Length is set for you.
- `ctx.stream body`. Use this for large or open-ended output. `body` responds to
  `each` (yielding Strings) and may respond to `close`.

There are no guards: a second `reply` merges into the first, and `stream`
discards what was written to `io`. Returning without `reply` gives a 500.
Hop-by-hop headers (Connection, Keep-Alive, Transfer-Encoding) are dropped.

Ready-made bodies and responders:

| | |
|---|---|
| `WebApp::File.new(path, type = nil).call(ctx)` | send a file: Range, Last-Modified/304, type guessed unless given; 404 if missing |
| `WebApp::PipeBody.new(cmd, input: nil, env: {})` | stream a shell command's stdout, with `input` fed to its stdin; killed if the client goes away |

## Errors

`raise WebApp::BadRequest / Forbidden / NotFound / BadGateway, "message"`
answers with a 400/403/404/502 page. Any other exception answers with a 500 page. The message
and the backtrace go to the log only.

`ctx.log "line"` writes a line to the same log (for the service: its
journal), e.g. what a client sent and what it got.

## Shared keys in `ctx.vars`

Set by wrappers. Read them; write only the keys your own component owns.

| key | set by | meaning |
|---|---|---|
| `SESSION_USER` | `Session` | logged-in e-mail; unset when anonymous. For a paired device, the account that allowed it |
| `SESSION_DEVICE` | `Devices.grant` and `grant_cookie` (called by `Session`) | the request comes from a paired device, or a browser paired by its cookie: `{id:, name:, width:, height:, format:, user:}` as it paired; unset for logged-in browsers |
| `SESSION_HTML` | `Session` | login/logout link to put on pages |
| `LINK_GRANTED` | `SignedLink.grant` (called by `Session`) | the request carries a valid signed link for exactly this path and `o=`; skip your own access checks |

## Building blocks

| | |
|---|---|
| `WebApp::AppMap.new("/a" => app, ...)` | route by leading path segments; moves the matched part from APP_PATH to BASE_PATH |
| `Session.new(app, users: nil, devices: nil)` | Google login, shared by all paths. `Session.new` alone, without an app, goes to the redirect URI's path: it passes each login Google returns there on to the page that started it. With `users`, only those e-mails get in, checked on every request (one not listed gets a page to log out); without, anonymous visitors pass through. With `devices`, a request with a device's token gets in as that device, before anything else; a browser's device cookie is answered the same way unless the browser is logged in, or asks for the app's page (its root, for people: see devices.rb); and anonymous visitors pass through even with `users`, for the app to offer pairing besides the login |
| `Devices.new(name, formats: [])` | devices paired by a code, each with a name and optionally a width, height and format (one of `formats`), saved as `<name>.devices.json` in the state directory. Mount it at `<app>/pair`, ahead of `<app>` (`GET <app>/pair` is a page that pairs the browser itself, by a cookie); give it to `Session` as `devices:`; call `manage(ctx, user, path)` for requests of the app's pages, `path` being what follows the app's own path for them |
| `SignedLink.query(path, op = nil)` | `"o=..&exp=..&sig=.."`: a link that opens `path` (decoded, no leading `/`) without login for 24h |
| `WebApp.state_dir` | private directory for state that must survive restarts |
| `ImageConverter.new.convert(path, width:, height:, format:)` | `[data, type]`: the image turned upright, shrunk to fit (a missing side is free), in a format (`jpeg`, `png`, ...; missing: its own). The last 10 results stay in memory |
| `FolderTree.new(root)` | the folders below `root` in memory: `files` (folder => names of its files) and `records(name)` (folder => account => text of `.webapp/<name>/<account>`), kept as on the disk by inotify. Make one for a media tree and give it to all that use it; `below(folder)` is the same tree seen from a folder in it. It can be a moment behind the disk: use it to find and to count, and look at the disk before handing something out. After changing a folder, call `reread(folder)`, so that the next answer has it. A name that is not UTF-8 is left out, as no URL can have it, and told in the log. The first answers wait until all has been read once |
| `Access.new(tree, admins:)` | who may read what in a `FolderTree` or a part of one: `readable?(user, path)` reads the settings from the disk each time; `visible?` (also folders on the way to something readable) and `select(user, folder, files)` use what the tree has in memory. Admins may read all. `MediaBrowser` and `Album` each make one, for the tree they serve |
| `FolderSettings.new(tree, name, default:)` | what is on or off in a tree of folders, per account; the nearest setting counts, looking up from a file to the top of the `FolderTree`, also above a part of it. `folder_on?` and `file_on?` read from the disk each time, the others from the tree. Kept in `.webapp/<name>/`, see below |
| `SettingBox::STYLE`, `SettingBox::SCRIPT` | the checkbox pages show such a setting with |
| `Thumbnail.of(path)` | path of the image's thumbnail, at most 128x128, made if it has none yet or the image changed since. `Thumbnail::IMAGE` matches the names of what counts as an image |
| `WebApp::Dir.new(dir)`, `WebApp::CGI.new(cmd)`, `WebApp::Dump.new` | components: directory listing, CGI program, request dump |

## Data kept in the media tree

Each folder may hold `.webapp/`, for what goes along with the folder when it
is moved. Components share it as an agreement on the file system, not by
calling each other. None of them lists or serves it as media. `FolderTree`
holds all of it in memory but `thumb/`, so keep other bulky things out.

| in `.webapp/` | kept by | |
|---|---|---|
| `access/<account>` | `Access` (`FolderSettings`) | JSON, e.g. `{".": true, "a.jpg": false}`: whether the account may read this folder (`.`) and files in it; what is not named is as the folder it is in, and nothing is readable until turned on. The account `anyone` stands for everybody |
| `thumb/<name>` | `Thumbnail` | thumbnail of the image `<name>`, at most 128x128 |
| `lock` | `Thumbnail` | locked while a thumbnail is made |
| `album/<account>` | `Album` (`FolderSettings`) | JSON, e.g. `{".": true, "a.jpg": false}`: whether the account's album shows this folder (`.`) and photos in it; what is not named is as the folder it is in |

## HTML helpers (`util.rb`)

| | |
|---|---|
| `str.to_html` | escape text for HTML. Also turns spaces into `&nbsp;` and `\n` into `<br/>`, so don't use it for attribute values |
| `Rack::Utils.escape_html(str)` | escape attribute values |
| `str.to_http` | percent-encode a path for a URL. `?` and `&` are left as they are |

## Run and test

- `etc/site.rb`: one `require` line and one map line per component.
  Unused components stay there as commented lines.
- `tools/test` runs every test. Its golden test replays `test/capture.rb`
  against `test/test_app.rb` on every server.
  - To test a new component, mount it in `test_app.rb`, add requests to
    `capture.rb` (and data to `test/fixtures.rb`), then run
    `tools/test ruby test/golden.rb --update puma` and check the diff.
  - Use made-up data only, never real media.
