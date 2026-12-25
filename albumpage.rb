require 'digest'
require 'json'
require 'rack'

# The /album page. The photo and its text fill the window; a panel shows up
# while the mouse moves or a key steps, to step through the kept photos and
# to allow or revoke devices. While it plays, the page keeps a slot, so many
# places behind the newest photo, and photos pass through it. A photo picked
# is pinned instead, for as long as the server keeps it; then the page plays
# on from there. It makes the same requests as a device
# (ALBUM-PROTOCOL.md), with the login cookie instead of a token. A browser
# paired as a device (devices.rb) gets the page too, with a button to
# unpair instead of the device lists.
#
# The script is in a Ruby heredoc, which would turn a backslash into an
# escape: keep backslashes out of it.
module AlbumPage
    DIGEST = Digest::SHA256.file(__FILE__).hexdigest[0, 12]

    module_function

    # base: the album's path without a trailing slash, e.g. "/album" (""
    # at the root); login: Session's login link; kept: how many numbers the
    # album keeps at most; device: SESSION_DEVICE of a paired browser
    def html base, login, kept:, device: nil
        <<~HTML
        <!DOCTYPE html>
        <html lang="ko"><head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>album</title>
        <style>
        html, body { margin: 0; height: 100%; background: #000;
                overflow: hidden; }
        body { color: #eee; font: 14px sans-serif; cursor: none; }
        body.ui { cursor: auto; }
        a { color: #8cf; }
        /* A double click or tap is for the page: no selection, no zoom */
        #photo { position: fixed; inset: 0; width: 100%; height: 100%;
                object-fit: contain; user-select: none;
                touch-action: manipulation; }
        #bottom { position: fixed; left: 0; right: 0; bottom: 0;
                text-align: center; }
        #text { padding: 6px 12px; }
        #text, #status { text-shadow: 0 0 3px #000, 0 0 6px #000; }
        .panel, #status { display: none; }
        body.ui .panel, body.ui #status, body.pinned #status {
                display: block; }
        .panel button { font: inherit; padding: 6px 12px; }
        .side { position: fixed; top: 35%; height: 30%; width: 64px;
                font-size: 32px; color: #fff; border: 0;
                background: rgba(0, 0, 0, 0.4); }
        .side:disabled { opacity: 0.2; }
        #prev { left: 0; }
        #next { right: 0; }
        /* Two boxes side by side, or the menu below the status when both
           do not fit; clicks between them pass through */
        #top { position: fixed; top: 0; left: 0; right: 0;
                pointer-events: none; }
        #top > div { padding: 8px 14px; pointer-events: auto; }
        body.ui #top > div { background: rgba(0, 0, 0, 0.75); }
        #status { float: left; }
        #pin { width: 20px; height: 20px; margin-right: 4px;
                vertical-align: -4px; fill: #fc6; stroke: #000; }
        body:not(.pinned) #pin { display: none; }
        #menu { float: right; max-width: 440px; max-height: 70vh;
                overflow: auto; text-align: right; }
        #fullscreen, #menu > label, #menu > a { display: block;
                margin: 10px 0 10px auto; }
        #fullscreen svg { width: 16px; height: 16px; vertical-align: -3px;
                fill: none; stroke: currentColor; stroke-width: 2.5; }
        #account { margin-bottom: 28px; }
        #menu details:first-of-type { margin-top: 28px; }
        #menu summary { margin: 10px 0 4px; font-weight: bold;
                list-style: none; }
        #menu summary::-webkit-details-marker { display: none; }
        /* The mark of a list folded or open, right of its title */
        #menu summary::after { content: ""; display: inline-block;
                margin-left: 6px; border: 5px solid transparent;
                border-right-color: currentColor; }
        #menu details[open] summary::after { vertical-align: -3px;
                border-color: currentColor transparent transparent; }
        #menu details[open] .count { display: none; }
        #menu ul { margin: 0; padding-left: 0; padding-right: 16px;
                list-style: none; }
        #menu b { font-size: 16px; letter-spacing: 1px; }
        #menu .name { padding: 0; border: 0; color: inherit;
                background: none; text-decoration: underline dotted;
                cursor: pointer; }
        #moves { margin-bottom: 6px; }
        #moves button { min-width: 32px; margin: 0 1px;
                padding: 6px 3px; border: 0; color: #eee;
                background: rgba(0, 0, 0, 0.6); }
        #moves #mode { margin-right: 12px; padding: 6px 10px; }
        #moves #newest { margin-left: 12px; padding: 6px 10px; }
        #moves .on { color: #000; background: #8cf; }
        #moves .wait { opacity: 0.5; }
        </style>
        </head><body>
        <img id="photo" alt="">
        <button id="prev" class="panel side">&#9664;</button>
        <button id="next" class="panel side">&#9654;</button>
        <div id="top">
          <div id="status"><svg id="pin" viewBox="0 0 24 24"><path
            transform="rotate(40 12 12)"
            d="M7 2h10v2l-2 1v6l4 4v2H5v-2l4-4V5L7 4zM11 17h2v5l-1 2-1-2z"
            /></svg><span id="message"></span></div>
          <div id="menu" class="panel">
            <div id="account">#{login}</div>
            <button id="fullscreen" title="전체 화면"><svg viewBox="0 0 24 24">
              <path d="M3 9V3h6M15 3h6v6M21 15v6h-6M9 21H3v-6"/></svg></button>
            <label><input type="checkbox" id="original"> 원본 그대로</label>
            #{config_link(base) unless device}
            #{device ? unpair_part(device) : lists_part}
          </div>
        </div>
        <div id="bottom">
          <div id="moves" class="panel">
            <button id="mode" title="space 키"></button><span
              id="range"></span><button id="newest">최신</button>
          </div>
          <div id="text"></div>
        </div>
        <script>
        const base = #{JSON.generate(base)};
        const paired = #{device ? "true" : "false"};   // a browser as a device
        const VERSION = "#{version(kept)}";
        const KEPT = #{kept};      // numbers the server keeps at most
        const SHOWN = 10000;    // ms the panel stays after the mouse stops
        const ORIGINAL = "album.original";  // localStorage: "1" for originals
        const OPEN = "album.open.";     // + list id, localStorage: "1" if open
        const SEEN = "album.seen.";     // + list id, localStorage: its ids

        const $ = (id) => document.getElementById(id);
        let playing = true;     // photos pass by; if not, one is pinned
        let wanted = null;      // number to show, set by input and by time
        let loaded = null;      // number whose photo is on the screen
        let loading = false;
        let current = null;     // {number, remain, kept} as last answered
        let nextAt = null;      // when the next number comes, in ms
        let outdated = false;   // the server has another page by now
        let checkTimer = null;
        let panelTimer = null;

        // When this browser may no longer have what it shows, the page gives
        // way: one whose pairing ended (revoked from elsewhere) to the
        // pairing page, for a new code, and one no longer logged in to what
        // the album shows then, the way to log in
        function checkAccess (res)
        {
            if (paired && res.status === 401) location.replace(base + "/pair");
            if (!paired && res.status === 403) location.replace(base);
            return res;
        }

        async function get (path)
        {
            const res = checkAccess(await fetch(base + path));
            if (res.status === 404) return null;
            if (!res.ok) throw new Error(path + ": " + res.status);
            outdated = res.headers.get("Album-Page") !== VERSION;
            return res.json();
        }

        function oldest ()
        {
            return current.number - current.kept + 1;
        }

        // At the window's size, or as the file is when this browser says so
        async function photo (number)
        {
            let url = base + "/" + number + "/photo";
            if (!$("original").checked) {
                const w = Math.round(innerWidth * devicePixelRatio);
                const h = Math.round(innerHeight * devicePixelRatio);
                url += "?width=" + w + "&height=" + h;
            }
            const res = checkAccess(await fetch(url));
            if (!res.ok) throw new Error("photo " + number + ": " + res.status);
            return res.blob();
        }

        // The choice stays with this browser; the photo on the screen is
        // fetched again the new way
        $("original").checked = localStorage.getItem(ORIGINAL) === "1";
        $("original").onchange = () =>
        {
            if ($("original").checked) {
                localStorage.setItem(ORIGINAL, "1");
            } else localStorage.removeItem(ORIGINAL);
            loaded = null;
            load();
        };

        // What to show changes at once; the photo follows
        function want (number)
        {
            wanted = number;
            redraw();
            load();
        }

        // One request at a time, then on to wherever wanted went meanwhile:
        // a photo passed by on the way is not shown. One that fails shows
        // as failed, and the numbers go on as usual, unless the number is
        // no longer kept: then on to one that is. The answer's current is
        // left to check: it is old by the time a slow photo has come.
        async function load ()
        {
            if (loading) return;
            loading = true;
            while (wanted !== null && loaded !== wanted) {
                const n = wanted;
                let url = null;
                try {
                    const [info, blob] = await Promise.all([get("/" + n),
                            photo(n)]);
                    if (!info) throw new Error(n + " is not kept");
                    url = URL.createObjectURL(blob);
                    const img = new Image();
                    img.src = url;
                    await img.decode();
                    if (n !== wanted) continue;
                    const old = $("photo").src;
                    $("photo").src = url;
                    url = null;
                    if (old.startsWith("blob:")) URL.revokeObjectURL(old);
                    $("text").textContent = info.text;
                    loaded = n;
                } catch (e) {
                    console.error(e);
                    if (n !== wanted || await gone()) continue;
                    $("photo").removeAttribute("src");
                    $("text").textContent = n + "번 사진을 불러오지 못했습니다";
                    loaded = n;
                } finally {
                    if (url) URL.revokeObjectURL(url);
                }
            }
            loading = false;
            redraw();
        }

        // After a failed photo: true when wanted moved, as it was not kept
        async function gone ()
        {
            const failed = wanted;
            try {
                const info = await get("/current");
                if (info) answered(info.current);
            } catch (e) {
                console.error(e);
            }
            return wanted !== failed;
        }

        // Playing, the slot stays and wanted moves along with the numbers.
        // Pinned, wanted stays until its number is no longer kept. Either
        // way it ends up on a kept number: after a server restart, the
        // numbers start over below wanted.
        function answered (c)
        {
            const slot = current ? current.number - wanted : 0;
            current = c;
            nextAt = Date.now() + c.remain * 1000;
            if (playing) wanted = c.number - slot;
            if (wanted < oldest() || wanted > c.number) {
                playing = true;
                wanted = wanted > c.number ? c.number : oldest();
            }
            redraw();
            load();
        }

        // The number shown. When the next one pushes a pinned photo out of
        // those kept, also the time until then, counted down each second.
        function tellStatus ()
        {
            let message = current ? wanted + "번" : "";
            if (!playing && current.number - wanted === KEPT - 1) {
                message += " (재생까지 " + left() + ")";
            }
            $("message").textContent = message;
        }

        // Until the next number
        function left ()
        {
            const s = Math.max(Math.ceil((nextAt - Date.now()) / 1000), 0);
            return (s < 60 ? "" : Math.floor(s / 60) + "분 ") + s % 60 + "초";
        }

        setInterval(tellStatus, 1000);

        // The kept numbers, oldest to newest, with the wanted one marked;
        // dimmed until its photo is on the screen
        function redraw ()
        {
            document.body.classList.toggle("pinned", !playing);
            $("mode").textContent = playing ? "고정" : "재생";
            tellStatus();
            if (!current) return;
            $("prev").disabled = wanted <= oldest();
            $("next").disabled = playing && wanted >= current.number;
            const cells = [];
            for (let n = oldest(); n <= current.number; n++) {
                const b = document.createElement("button");
                b.textContent = n;
                if (n === wanted) b.className = loaded === n ? "on" : "on wait";
                b.onclick = () => pin(n);
                cells.push(b);
            }
            $("range").replaceChildren(...cells);
        }

        // No photo to show: the one on the screen, perhaps just turned off,
        // goes too
        function clear ()
        {
            playing = true;
            wanted = null;
            loaded = null;
            current = null;
            nextAt = null;
            redraw();
            const old = $("photo").src;
            $("photo").removeAttribute("src");
            if (old.startsWith("blob:")) URL.revokeObjectURL(old);
            $("text").textContent = "사진이 아직 없습니다";
            $("range").replaceChildren();
            $("prev").disabled = true;
            $("next").disabled = true;
        }

        // Loads the page anew once the server has another one. It waits
        // while someone looks at a pinned photo, and while in full screen,
        // which a page cannot go back to by itself.
        function renew ()
        {
            if (outdated && playing && !document.fullscreenElement) {
                location.reload();
            }
        }

        // Asks for the current number whenever remain runs out
        async function check ()
        {
            let delay = 30;
            try {
                const info = await get("/current");
                if (info) {
                    answered(info.current);
                    renew();
                    delay = current.remain + 1;
                } else {
                    clear();
                    delay = 60;
                }
            } catch (e) {
                console.error(e);
            }
            clearTimeout(checkTimer);
            checkTimer = setTimeout(check, delay * 1000);
        }

        // The photo picked stays on the screen
        function pin (number)
        {
            showPanel();
            if (!current || number < oldest()) return;
            playing = false;
            want(number);
        }

        function playNewest ()
        {
            showPanel();
            if (!current) return;
            playing = true;
            want(current.number);
        }

        // Pins the photo shown, or plays on from it
        function switchMode ()
        {
            showPanel();
            if (!current) return;
            playing = !playing;
            redraw();
        }

        function previous ()
        {
            pin(wanted - 1);
        }

        // Past the newest there is nothing to pin: from there on it plays
        function next ()
        {
            if (wanted < current?.number) {
                pin(wanted + 1);
            } else playNewest();
        }

        $("prev").onclick = previous;
        $("next").onclick = next;
        $("newest").onclick = playNewest;
        $("mode").onclick = switchMode;
        $("photo").ondblclick = switchMode;
        document.onkeydown = (e) =>
        {
            if (e.key === "ArrowLeft") previous();
            if (e.key === "ArrowRight") next();
            if (e.key === " ") {
                // not also a click on the button clicked last
                e.preventDefault();
                document.activeElement.blur();
                if (!e.repeat) switchMode();
            }
        };

        // The panel shows while the mouse moves, and stays while it is over
        // the menu
        function showPanel ()
        {
            if (!document.body.classList.contains("ui")) loadDevices();
            document.body.classList.add("ui");
            clearTimeout(panelTimer);
            panelTimer = setTimeout(hidePanel, SHOWN);
        }

        function hidePanel ()
        {
            if ($("menu").matches(":hover")) {
                panelTimer = setTimeout(hidePanel, SHOWN);
            } else document.body.classList.remove("ui");
        }

        document.onmousemove = showPanel;
        document.ontouchstart = showPanel;

        // Also without the panel, which a device that joins brings up. Not
        // while hidden: another tab would then not hear of that device.
        setInterval(() =>
        {
            if (!document.hidden) loadDevices();
        }, 5000);

        async function loadDevices ()
        {
            if (paired) return;
            const res = await fetch(base + "/devices");
            if (res.ok) listDevices(await res.json());
        }

        // path: a device's id, and what to do with it after a slash; body:
        // what to send, if anything
        async function changeDevices (method, path, body)
        {
            const res = await fetch(base + "/devices/" + path, {
                method,
                headers: {"Content-Type": "application/json"},
                body: body && JSON.stringify(body),
            });
            if (res.ok) {
                listDevices(await res.json());
            } else alert(method + " " + path + ": " + res.status);
        }

        // Names come from the devices themselves: text only, never HTML
        function listDevices (list)
        {
            $("waiting").replaceChildren(...list.waiting.map(d => item(
                    [d.id, named(d), spec(d)],
                    "허용", () => changeDevices("POST", d.id + "/allow"))));
            $("mine").replaceChildren(...list.mine.map(d => item(
                    [named(d), spec(d), ago(d.last)],
                    "해제", () => revoke(d))));
            for (const id of ["waiting", "mine"]) {
                const details = $(id).closest("details");
                details.querySelector(".count").textContent =
                        "(" + list[id].length + ")";
                showJoined(details, id, list[id].map(d => d.id));
            }
        }

        // When a device joins a list, the panel comes up with the list open,
        // also when it joined while the page was closed: the ids each list
        // showed are kept in this browser, and none kept yet means none
        // joined. A device that leaves does not do so: nothing in the list
        // would show why.
        function showJoined (details, id, ids)
        {
            const seen = localStorage.getItem(SEEN + id)?.split(" ");
            localStorage.setItem(SEEN + id, ids.join(" "));
            if (seen && ids.some(k => !seen.includes(k))) {
                details.open = true;
                showPanel();
            }
        }

        // Each list starts folded, or as it was left in this browser
        for (const details of document.querySelectorAll("#menu details")) {
            const key = OPEN + details.querySelector("ul").id;
            details.open = localStorage.getItem(key) === "1";
            details.ontoggle = () =>
            {
                if (details.open) {
                    localStorage.setItem(key, "1");
                } else localStorage.removeItem(key);
            };
        }

        function revoke (d)
        {
            if (confirm(d.name + " 기기를 해제할까요?")) {
                changeDevices("DELETE", d.id);
            }
        }

        // The name the device sent, or the one given here; a click on it
        // asks for a new one
        function named (d)
        {
            const b = document.createElement("button");
            b.className = "name";
            b.textContent = d.name;
            b.title = "이름 바꾸기";
            b.onclick = () => rename(d);
            return b;
        }

        function rename (d)
        {
            const name = prompt("새 이름", d.name)?.trim();
            if (name && name !== d.name) {
                changeDevices("PUT", d.id + "/name", {name});
            }
        }

        // parts: text or elements, the first in bold, then the button
        function item (parts, label, action)
        {
            const li = document.createElement("li");
            const b = document.createElement("b");
            b.append(parts[0]);
            li.append(b);
            for (const p of parts.slice(1)) if (p) li.append(" ", p);
            const button = document.createElement("button");
            button.textContent = label;
            button.onclick = action;
            li.append(" ", button);
            return li;
        }

        function spec (d)
        {
            const size = d.width || d.height ?
                    (d.width || "") + "x" + (d.height || "") : "";
            return [size, d.format].filter(s => s).join(" ");
        }

        // Only a device unused for an hour or more says so
        function ago (time)
        {
            const hours = Math.floor((Date.now() / 1000 - time) / 3600);
            if (hours < 1) return "";
            return (hours < 24 ? hours + "시간" : Math.floor(hours / 24) + "일") +
                    " 미사용";
        }

        function unpair ()
        {
            if (!confirm("이 브라우저의 페어링을 끊을까요?")) return;
            fetch(base + "/pair", {method: "DELETE"}).then(() =>
                    location.replace(base + "/pair"));
        }

        // The page fills the screen, and the same button leaves it again. A
        // browser that cannot do it gets no button.
        $("fullscreen").onclick = () =>
        {
            if (document.fullscreenElement) {
                document.exitFullscreen();
            } else document.documentElement.requestFullscreen();
        };
        if (!document.fullscreenEnabled) $("fullscreen").remove();

        // Keeps the screen on while the page is shown. The browser drops the
        // lock each time the page is hidden, so it is asked for again when
        // the page shows. Browsers offer it only on https and localhost.
        async function keepScreenOn ()
        {
            if (!navigator.wakeLock || document.hidden) return;
            try {
                await navigator.wakeLock.request("screen");
            } catch (e) {
                console.error(e);
            }
        }

        document.addEventListener("visibilitychange", keepScreenOn);
        keepScreenOn();
        check();
        </script>
        </body></html>
        HTML
    end

    # Differs whenever the page does, apart from what is each user's own.
    # The answers with a number carry it, for the pages already open.
    def version kept
        "#{DIGEST}-#{kept}"
    end

    # For a browser neither logged in nor paired: the way to either
    def entrance base, login
        message "앨범을 보려면 로그인하세요 #{login}",
                "이 브라우저를 액자로 쓰려면 " +
                        %(<a href="#{base}/pair">페어링</a>하세요)
    end

    # For an account that may read no photo; login has the way out
    def no_photos user, login
        message "볼 수 있는 사진이 없습니다",
                "#{Rack::Utils.escape_html(user)} #{login}"
    end

    def message *lines
        <<~HTML
        <!DOCTYPE html>
        <html lang="ko"><head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>album</title>
        <style>
        body { margin: 0; height: 100vh; display: flex; align-items: center;
                justify-content: center; text-align: center;
                background: #000; color: #eee; font: 16px sans-serif; }
        a { color: #8cf; }
        </style>
        </head><body><div>
        #{lines.map { |line| "<p>#{line}</p>" }.join("\n")}
        </div></body></html>
        HTML
    end

    # To albumconfigpage.rb
    def config_link base
        %(<a href="#{base}/config">사진 고르기</a>)
    end

    def lists_part
        %(<details><summary>연결 대기중
              <span class="count"></span></summary>
            <ul id="waiting"></ul></details>
          <details><summary>내 기기 <span class="count"></span></summary>
            <ul id="mine"></ul></details>)
    end

    # The name comes from the device itself: escaped
    def unpair_part device
        %(<p>이 브라우저는 기기
          "#{Rack::Utils.escape_html(device[:name])}"로 페어링되어 있습니다
          <button onclick="unpair()">페어링 끊기</button></p>)
    end
end
