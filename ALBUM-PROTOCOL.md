# /album protocol for devices

What a photo-frame device needs to talk to the album at
`https://ciecet.net/album`. The server picks the photos. The device pairs
once, then shows what the server picked, and can look back through the
recent ones.

Everything above "Notes for device makers" describes the server. That
last section is reference only: one way a device could behave, not a rule.

## How it works

- For each account the server keeps a numbered sequence of photos. When the
  account's change interval has passed, it picks a new photo and appends it.
  The newest photo is the *current* one.
- Every device of an account gets the same sequence. It has only photos the
  account may read, and of those the ones the user has turned on for it, at
  /album/config in a browser.
- Numbers start at 1 and grow by one with each new photo. When the server
  restarts, the sequence starts over from 1.
- The server answers only for the most recent numbers (today the last 10).
  `current.kept` in every answer tells how many.
- The sequence moves on time alone, except that when the user turns the
  current photo off, a new one follows at once. A photo that cannot be sent
  keeps its number, and a failed photo request changes nothing in the
  sequence.
- When the user turns a kept photo off, or the account may no longer read it,
  the server no longer answers for its number, nor for those before it.
- Each photo comes with a text to show with it.
- Looking back through the kept numbers changes nothing on the server or on
  other devices.
- The web page at /album uses the same requests, with the login cookie
  instead of a token.

## Connection

- HTTPS only. The certificate comes from Let's Encrypt (roots: ISRG Root X1
  and ISRG Root X2).
- A token is good only at the server that issued it.
- JSON is UTF-8. A request with a JSON body needs
  `Content-Type: application/json`.
- Answers may gain new fields later.

## Pairing

```
  +------------- 401 from any request, or DELETE /album/pair --------------+
  v                                                                        |
[no token] -- POST /album/pair --> [waiting] -- 200 or 404 --> [paired] ---+
```

1. The device sends `POST /album/pair` without a token. The answer holds a
   token and a code.
2. The device shows the code. The user opens /album in a browser, logs in,
   moves the mouse to bring up the list of waiting devices, and clicks 허용
   (allow) on the line with the same code.
3. Until then, `GET /album/current` with the token answers 403 with the
   code. Once the user allows the device, it answers 200, or 404 while the
   album has no photo yet: either way the device is paired.

The code is valid for about 10 minutes. After that, or if the server
restarts in between, requests answer 401, and a new `POST /album/pair`
starts over. Every `POST /album/pair` makes a new waiting entry with a new
code; an entry nobody allows expires by itself.

A paired device stays paired until the user revokes it on /album, or the
device unpairs itself with `DELETE /album/pair`. After that, requests answer
401: the token is no longer valid, and pairing again gives a new one.

A web browser can pair as well, to serve as a photo frame without a login:
opening /album/pair in it shows a code to allow in the same way, then
/album. That page is the server's own and does not change anything above:
the token is kept in a cookie instead, and gets the same answers.

## Requests

Every request except `POST /album/pair` carries
`Authorization: Bearer <token>`. The server checks the token before anything
else, so 401 and 403 mean the same for every request.

### POST /album/pair

Starts pairing. Sent without a token.

| field | | |
|---|---|---|
| `name` | required | shown to the user with the code, e.g. "living room frame", until the user gives the device another name on /album; 1 to 40 characters (Unicode code points) |
| `width`, `height` | optional | positive integers in pixels: the largest photo the device wants (see "Photo size and format") |
| `format` | optional | `jpeg`, `png` or `webp`; the default format of every photo |

Answer 200:

```json
{"token": "6f1c0e9b…", "code": "K7QF2M"}
```

- `token`: a secret of at most 64 ASCII characters. Its form may change.
- `code`: exactly 6 characters, capital letters and digits.

### GET /album/current

The current photo. Answer 200:

```json
{
  "number": 43,
  "text": "examples/2020/sea.jpg",
  "types": ["photo"],
  "current": {"number": 43, "remain": 312, "kept": 10}
}
```

| field | |
|---|---|
| `number` | this photo's number; fits in a signed 32-bit integer |
| `text` | text to show with the photo, at most 1024 bytes of UTF-8, in any language. Today it is the photo's path in the album; it may become other text later |
| `types` | what can be fetched for this number, each at `/album/<number>/<type>`. Today always `["photo"]`; more types may come later |
| `current.number` | the newest number |
| `current.remain` | seconds until the next photo, counted from this answer; at least 1, fits in a signed 32-bit integer |
| `current.kept` | how many numbers the server answers for: `current.number - kept + 1` up to `current.number`. When the next photo comes, or the user turns photos off, the oldest of them may drop out |

A JSON answer is at most 8 KB.

### GET /album/\<number>

The same answer as `GET /album/current`, for the given number. 404 if the
number is no longer kept or does not exist yet.

### GET /album/\<number>/photo

The photo of that number, with its `Content-Type` and a `Content-Length`: a
converted photo is `image/jpeg`, `image/png` or `image/webp`, an original
keeps its own type. Optional query: `width`, `height`, `format`, with the
same meaning as in `POST /album/pair`. Example:
`/album/43/photo?width=800&height=400&format=jpeg`.

404 if the number is no longer kept, or its file is gone.

### DELETE /album/pair

Unpairs this device, or cancels a pairing that is still waiting. Answers 204
(401 if the token was already unknown). Either way the token is no longer
valid.

## Status codes

| status | meaning |
|---|---|
| 200, 204 | done |
| 400 | bad JSON, field or query |
| 401 | the token is not valid: revoked, unpaired, or the pairing expired. Pair again |
| 403 | waiting for the user to allow the device; body `{"code": "K7QF2M"}` |
| 404 | `/album/current`: paired, but the album has no photo yet, or the user has turned all of them off. `/album/<number>`: the number is not kept. A photo: the number is not kept, or its file is gone |
| 5xx | server trouble |

## Photo size and format

- `format` comes from the query. If the query lacks it, it comes from
  `POST /album/pair`; if that lacks it too, it is the photo's own format.
- `width` and `height` each come from the query, or else from
  `POST /album/pair`. They are the largest size the device wants; a side
  given by neither has no limit.
- If none of the three is given, the original file is sent as is. It can be
  large, a progressive JPEG, or rotated by an EXIF tag.
- Otherwise the photo is converted. It is first turned upright (the EXIF
  rotation is applied). Then, if it is wider than `width` or taller than
  `height`, it is scaled down until it fits, keeping its shape. It is never
  enlarged and never cropped, so it can be smaller than the screen on both
  sides. Metadata is removed. A JPEG always comes out as baseline, not
  progressive, with three color components (Y, Cb, Cr) and 4:2:0 chroma
  subsampling.

The server keeps recent conversions in memory, so asking again for the same
photo with the same settings, e.g. after a reboot, is cheap.

## Example

```sh
BASE=https://ciecet.net/album

curl -s -X POST $BASE/pair -H 'Content-Type: application/json' \
     -d '{"name": "test frame", "width": 800, "height": 400, "format": "jpeg"}'
# {"token": "6f1c0e9b…", "code": "K7QF2M"}

curl -s -w ' %{http_code}\n' $BASE/current -H 'Authorization: Bearer 6f1c0e9b…'
# {"code": "K7QF2M"} 403          (until the user allows it on /album)
# {"number": 43, …} 200

curl -s -o 43.jpg $BASE/43/photo -H 'Authorization: Bearer 6f1c0e9b…'
```

## Notes for device makers

Reference only: one way a device could behave. The server does not depend
on any of it.

- Timing: ask `GET /album/current` again `current.remain` seconds, plus
  one, after its answer. While waiting for the user, every 5 seconds; while
  the album has no photo, every 60 seconds. When an info request fails
  (5xx or no connection), again after 30 seconds, doubling up to 10
  minutes. A failed photo request can be retried or skipped; the sequence
  goes on either way.
- Token: keep it in persistent storage, don't show it, and don't send it to
  another server. Making the base URL a setting of the device helps here.
  On start-up with a stored token, `GET /album/current` tells the state at
  once.
- Moving through photos: advance with `current.remain`; let the user step
  back and forth (number - 1, number + 1) within the kept range; after a few
  seconds without input, go on advancing with `current.remain` again.
- Showing: change the photo and its text together, once the new image has
  been decoded. Draw as much of the text as the device can.
- Format: a device that decodes only some formats can give `format` when
  pairing, since the original may be in any format.
