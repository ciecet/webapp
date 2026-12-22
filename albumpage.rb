require 'json'
require 'rack'

# The /album page. The photo and its text fill the window; a panel shows up
# while the mouse moves or a key steps, to step through the kept photos and
# to allow or revoke devices. It makes the same requests as a device
# (ALBUM-PROTOCOL.md), with the login cookie instead of a token. A browser
# paired as a device (devices.rb) gets the page too, with a button to
# unpair instead of the device lists.
#
# The script is in a Ruby heredoc, which would turn a backslash into an
# escape: keep backslashes out of it.
module AlbumPage
    module_function

    # base: the album's path without a trailing slash, e.g. "/album" (""
    # at the root); login: Session's login link; device: SESSION_DEVICE of
    # a paired browser
    def html base, login, device: nil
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
        #photo { position: fixed; inset: 0; width: 100%; height: 100%;
                object-fit: contain; }
        #text { position: fixed; left: 0; right: 0; bottom: 0;
                padding: 6px 12px; text-align: center;
                text-shadow: 0 0 3px #000, 0 0 6px #000; }
        .panel { display: none; }
        body.ui .panel { display: block; }
        .panel button { font: inherit; padding: 6px 12px; }
        .side { position: fixed; top: 35%; height: 30%; width: 64px;
                font-size: 32px; color: #fff; border: 0;
                background: rgba(0, 0, 0, 0.4); }
        .side:disabled { opacity: 0.2; }
        #prev { left: 0; }
        #next { right: 0; }
        /* Two boxes side by side, or the device box below the other when
           both do not fit; clicks between them pass through */
        #top { position: fixed; top: 0; left: 0; right: 0;
                pointer-events: none; }
        #top > div { padding: 8px 14px; background: rgba(0, 0, 0, 0.75);
                pointer-events: auto; }
        #view { float: left; }
        #view label, #view a { margin-left: 12px; }
        #fullscreen svg { width: 16px; height: 16px; vertical-align: -3px;
                fill: none; stroke: currentColor; stroke-width: 2.5; }
        #devices { float: right; max-width: 440px; max-height: 70vh;
                overflow: auto; }
        #account { text-align: right; }
        #devices summary { margin: 10px 0 4px; font-weight: bold; }
        #devices details[open] .count { display: none; }
        #devices ul { margin: 0; padding-left: 18px; }
        #devices b { font-size: 16px; letter-spacing: 1px; }
        #devices .name { padding: 0; border: 0; color: inherit;
                background: none; text-decoration: underline dotted;
                cursor: pointer; }
        #moves { position: fixed; left: 0; right: 0; bottom: 36px;
                text-align: center; }
        #remain { margin-bottom: 6px;
                text-shadow: 0 0 3px #000, 0 0 6px #000; }
        #range button, #newest { min-width: 32px; margin: 0 1px;
                padding: 6px 3px; border: 0; color: #eee;
                background: rgba(0, 0, 0, 0.6); }
        #newest { margin-left: 12px; padding: 6px 10px; }
        #range .on { color: #000; background: #8cf; }
        #range .wait { opacity: 0.5; }
        </style>
        </head><body>
        <img id="photo" alt="">
        <div id="text"></div>
        <button id="prev" class="panel side">&#9664;</button>
        <button id="next" class="panel side">&#9654;</button>
        <div id="top" class="panel">
          <div id="view">
            <button id="fullscreen" title="전체 화면"><svg viewBox="0 0 24 24">
              <path d="M3 9V3h6M15 3h6v6M21 15v6h-6M9 21H3v-6"/></svg></button>
            <label><input type="checkbox" id="original"> 원본 그대로</label>
            #{config_link(base) unless device}
          </div>
          <div id="devices">
            <div id="account">#{login}</div>
            #{device ? unpair_part(device) : lists_part}
          </div>
        </div>
        <div id="moves" class="panel">
          <div id="remain"></div>
          <span id="range"></span><button id="newest">최신</button>
        </div>
        <script>
        const base = #{JSON.generate(base)};
        const paired = #{device ? "true" : "false"};   // a browser as a device
        const IDLE = 5000;      // ms after an input before the photos move on
        const SHOWN = 3000;     // ms the panel stays after the mouse stops
        const ORIGINAL = "album.original";  // localStorage: "1" for originals
        const OPEN = "album.open.";     // + list id, localStorage: "1" if open
        const SEEN = "album.seen.";     // + list id, localStorage: its ids

        const $ = (id) => document.getElementById(id);
        let wanted = null;      // number to show, set by input and by time
        let loaded = null;      // number whose photo is on the screen
        let loading = false;
        let current = null;     // {number, remain, kept} as last answered
        let nextAt = null;      // when the next number comes, in ms
        let lastInput = 0;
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
        // no longer kept: then on to one that is.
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
                    answered(info.current);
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
            try {
                const info = await get("/current");
                if (!info) return false;
                answered(info.current);
                return keep();
            } catch (e) {
                return false;
            }
        }

        // Into the kept range: after a server restart, the numbers start
        // over below wanted
        function keep ()
        {
            if (wanted > current.number) {
                want(current.number);
            } else if (wanted < oldest()) {
                want(oldest());
            } else return false;
            return true;
        }

        function answered (c)
        {
            current = c;
            nextAt = Date.now() + c.remain * 1000;
            countDown();
        }

        // Until the next number, counted down each second
        function countDown ()
        {
            if (nextAt === null) return;
            const s = Math.max(Math.ceil((nextAt - Date.now()) / 1000), 0);
            $("remain").textContent = "다음 사진까지 " +
                    (s < 60 ? "" : Math.floor(s / 60) + "분 ") + s % 60 + "초";
        }

        setInterval(countDown, 1000);

        // The kept numbers, oldest to newest, with the wanted one marked;
        // dimmed until its photo is on the screen
        function redraw ()
        {
            if (!current || wanted === null) return;
            $("prev").disabled = wanted <= oldest();
            $("next").disabled = wanted >= current.number;
            const cells = [];
            for (let n = oldest(); n <= current.number; n++) {
                const b = document.createElement("button");
                b.textContent = n;
                if (n === wanted) b.className = loaded === n ? "on" : "on wait";
                b.onclick = () => go(n);
                cells.push(b);
            }
            $("range").replaceChildren(...cells);
        }

        // No photo to show: the one on the screen, perhaps just turned off,
        // goes too
        function clear ()
        {
            wanted = null;
            loaded = null;
            current = null;
            nextAt = null;
            const old = $("photo").src;
            $("photo").removeAttribute("src");
            if (old.startsWith("blob:")) URL.revokeObjectURL(old);
            $("text").textContent = "사진이 아직 없습니다";
            $("remain").textContent = "";
            $("range").replaceChildren();
            $("prev").disabled = true;
            $("next").disabled = true;
        }

        // Asks for the current number whenever remain runs out, and keeps
        // wanted in the kept range. Unless there was input in the last 5
        // seconds, moves one step on from the number wanted.
        async function check ()
        {
            let delay = 30;
            try {
                const info = await get("/current");
                if (info) {
                    answered(info.current);
                    if (wanted === null) {
                        want(current.number);
                    } else if (!keep() && Date.now() - lastInput >= IDLE &&
                            wanted < current.number) {
                        want(wanted + 1);
                    }
                    redraw();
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

        function go (number)
        {
            lastInput = Date.now();
            showPanel();
            if (!current || number < oldest() || number > current.number) {
                return;
            }
            want(number);
        }

        $("prev").onclick = () => go(wanted - 1);
        $("next").onclick = () => go(wanted + 1);
        $("newest").onclick = () => go(current?.number);
        document.onkeydown = (e) =>
        {
            if (e.key === "ArrowLeft") go(wanted - 1);
            if (e.key === "ArrowRight") go(wanted + 1);
        };

        // The panel shows while the mouse moves, and stays while it is over
        // the device list
        function showPanel ()
        {
            if (!document.body.classList.contains("ui")) loadDevices();
            document.body.classList.add("ui");
            clearTimeout(panelTimer);
            panelTimer = setTimeout(hidePanel, SHOWN);
        }

        function hidePanel ()
        {
            if ($("devices").matches(":hover")) {
                panelTimer = setTimeout(hidePanel, SHOWN);
            } else document.body.classList.remove("ui");
        }

        document.onmousemove = showPanel;
        document.ontouchstart = showPanel;
        setInterval(() =>
        {
            if (document.body.classList.contains("ui")) loadDevices();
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
            if (!list.waiting.length) $("waiting").append(item(["없음"]));
            if (!list.mine.length) $("mine").append(item(["없음"]));
            for (const id of ["waiting", "mine"]) {
                const details = $(id).closest("details");
                details.querySelector(".count").textContent =
                        "(" + list[id].length + ")";
                openIfJoined(details, id, list[id].map(d => d.id));
            }
        }

        // A folded list opens by itself when a device joins it, also while
        // the page was closed: the ids each list showed are kept in this
        // browser, and none kept yet means none joined. A device that
        // leaves does not open it: nothing in the list would show why.
        function openIfJoined (details, id, ids)
        {
            const seen = localStorage.getItem(SEEN + id)?.split(" ");
            if (seen && ids.some(k => !seen.includes(k))) details.open = true;
            localStorage.setItem(SEEN + id, ids.join(" "));
        }

        // Each list starts folded, or as it was left in this browser
        for (const details of document.querySelectorAll("#devices details")) {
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
            if (!label) return li;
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
        %(<details><summary>허용을 기다리는 기기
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
