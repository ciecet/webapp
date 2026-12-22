require 'json'
require_relative 'settingbox'

# The /album/config pages, where a user turns folders and photos on or off
# for their album (foldersettings.rb). There is one page per folder, with the
# subfolders and photos in it as a grid of thumbnails, each with a checkbox.
# A click on a photo shows it large, to step through the folder and decide
# there.
#
# The script is in a Ruby heredoc, which would turn a backslash into an
# escape: keep backslashes out of it.
module AlbumConfigPage
    module_function

    # base, login: as for AlbumPage.html; folder: what Album#listing tells
    def html base, login, folder
        # "<" would let a file name end the script
        data = JSON.generate(folder).gsub("<", "\\u003c")
        <<~HTML
        <!DOCTYPE html>
        <html lang="ko"><head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>사진 고르기</title>
        <style>
        body { margin: 0; background: #111; color: #eee;
                font: 15px sans-serif; }
        a { color: #8cf; text-decoration: none; }
        #{SettingBox::STYLE}
        #head { position: sticky; top: 0; z-index: 1; padding: 10px 14px;
                background: rgba(17, 17, 17, 0.95);
                border-bottom: 1px solid #333; }
        #links { display: flex; justify-content: space-between; }
        #path { margin: 10px 0; font-size: 20px; font-weight: bold;
                overflow-wrap: anywhere; }
        #all label { margin-right: 14px; }
        .count { color: #999; }
        .some { color: #fc6; }
        .grid { display: grid; gap: 10px; padding: 12px 14px;
                grid-template-columns: repeat(auto-fill, minmax(140px, 1fr)); }
        .cell { position: relative; border-radius: 6px; overflow: hidden;
                background: #222; }
        .cell img { display: block; width: 100%; height: 130px;
                object-fit: contain; cursor: pointer; }
        #folders img { object-fit: cover; }
        .cell label { position: absolute; top: 0; left: 0; padding: 8px; }
        .cell .name { padding: 6px 8px; font-size: 13px;
                overflow-wrap: anywhere; }
        #photos .name { overflow: hidden; white-space: nowrap;
                text-overflow: ellipsis; color: #999; }
        .off img { opacity: 0.2; }
        #viewer { position: fixed; inset: 0; z-index: 2; display: none;
                background: #000; }
        #viewer.open { display: block; }
        #viewer img { position: absolute; inset: 0; width: 100%;
                height: 100%; object-fit: contain; }
        #viewer.off img { opacity: 0.35; }
        #bar { position: absolute; top: 0; left: 0; right: 0; display: flex;
                gap: 16px; align-items: center; padding: 10px 14px;
                background: rgba(0, 0, 0, 0.6); }
        #bar label { white-space: nowrap; }
        #title { flex: 1; overflow: hidden; white-space: nowrap;
                text-overflow: ellipsis; }
        #bar button, .side { border: 0; color: #fff; cursor: pointer;
                background: rgba(0, 0, 0, 0.4); }
        #bar button { font-size: 20px; padding: 4px 12px; }
        .side { position: absolute; top: 35%; height: 30%; width: 64px;
                font-size: 32px; }
        .side:disabled { opacity: 0.2; }
        #prev { left: 0; }
        #next { right: 0; }
        </style>
        </head><body>
        <div id="head">
          <div id="links"><a href="#{base}/">&#9664; 앨범</a>
            <span>#{login}</span></div>
          <div id="path"></div>
          <div id="all"><label class="setting"><input type="checkbox" id="here">
            <span id="hereName"></span></label>
            <span id="hereCount"></span></div>
        </div>
        <div id="folders" class="grid"></div>
        <div id="photos" class="grid"></div>
        <div id="viewer">
          <img id="small" alt=""><img id="large" alt="">
          <button id="prev" class="side">&#9664;</button>
          <button id="next" class="side">&#9654;</button>
          <div id="bar">
            <label class="setting"><input type="checkbox" id="shown">
              보여주기</label>
            <span id="title"></span>
            <button id="close">&#10005;</button>
          </div>
        </div>
        <script>
        #{SettingBox::SCRIPT}
        const base = #{JSON.generate(base)} + "/config";
        const SETTLED = 300;    // ms on a photo before it is fetched large
        const FETCHES = 4;      // thumbnails asked for at a time

        const $ = (id) => document.getElementById(id);
        let folder = #{data};   // as the server last told
        const cells = new Map();    // name => its element in a grid
        let saving = Promise.resolve();
        let unsaved = 0;        // changes the server has not answered yet
        let viewed = null;      // index in folder.photos of the one shown large
        let largeTimer = null;
        const inView = new Set();   // thumbnails to fetch, on or near the screen
        let fetching = 0;

        // Of a folder or photo, by its names from the top
        function url (names)
        {
            return [base, ...names.map(encodeURIComponent)].join("/");
        }

        function urlIn (name)
        {
            return url([...folder.path, ...name.split("/")]);
        }

        function element (tag, props, ...children)
        {
            const e = Object.assign(document.createElement(tag), props);
            e.append(...children);
            return e;
        }

        // The server may have to make it first, which takes a while. A
        // browser has few connections to a server (6 with HTTP/1.1), and a
        // change waits while thumbnails hold them all: so only a few are
        // asked for at a time, and only those near the screen.
        function thumbnail (name)
        {
            const img = element("img", {alt: ""});
            img.dataset.src = urlIn(name) + "?o=thumbnail";
            observer.observe(img);
            return img;
        }

        const observer = new IntersectionObserver((entries) =>
        {
            for (const e of entries) {
                if (e.isIntersecting) {
                    inView.add(e.target);
                } else inView.delete(e.target);
            }
            fetchThumbnails();
        }, {rootMargin: "200px"});

        function fetchThumbnails ()
        {
            for (const img of inView) {
                if (fetching >= FETCHES) return;
                fetching++;
                inView.delete(img);
                observer.unobserve(img);
                img.onload = img.onerror = () =>
                {
                    fetching--;
                    fetchThumbnails();
                };
                img.src = img.dataset.src;
            }
        }

        function checkbox (name)
        {
            const box = element("input", {type: "checkbox"});
            const label = element("label", {className: "setting"}, box);
            onSetting(box, () => folder.on, (on) => turn(name, on));
            return label;
        }

        function count (e, f)
        {
            e.textContent = f.chosen + " / " + f.total + "장";
            const some = 0 < f.chosen && f.chosen < f.total;
            e.className = some ? "count some" : "count";
        }

        // Once: what is in the folder does not change while its page is open
        function build ()
        {
            const top = element("a", {href: base, textContent: "전체"});
            $("path").append(top, ...folder.path.flatMap((name, i) => [" / ",
                    element("a", {href: url(folder.path.slice(0, i + 1)),
                            textContent: name})]));
            $("hereName").textContent = folder.path.length ?
                    "이 폴더 보여주기" : "전체 보여주기";

            for (const f of folder.folders) {
                const link = element("a", {href: urlIn(f.name)},
                        thumbnail(f.cover),
                        element("div", {className: "name"}, f.name,
                                element("br"), element("span")));
                cells.set(f.name, element("div", {}, link, checkbox(f.name)));
                $("folders").append(cells.get(f.name));
            }
            folder.photos.forEach((p, i) =>
            {
                const img = thumbnail(p.name);
                img.onclick = () => view(i);
                cells.set(p.name, element("div", {title: p.name}, img,
                        checkbox(p.name),
                        element("div", {className: "name"}, p.name)));
                $("photos").append(cells.get(p.name));
            });
            if (!folder.folders.length) $("folders").remove();
        }

        // What is on, everywhere on the page. A folder's box tells what the
        // folder is set to; it is dimmed when none of its photos are on.
        function redraw ()
        {
            showSetting($("here"), folder.on, folder.own);
            count($("hereCount"), folder);
            for (const f of folder.folders) {
                const cell = cells.get(f.name);
                cell.className = f.chosen ? "cell" : "cell off";
                showSetting(cell.querySelector("input"), f.on, f.own);
                count(cell.querySelector("span"), f);
            }
            for (const p of folder.photos) {
                const cell = cells.get(p.name);
                cell.className = p.on ? "cell" : "cell off";
                showSetting(cell.querySelector("input"), p.on, p.own);
            }
            if (viewed !== null) {
                const p = folder.photos[viewed];
                showSetting($("shown"), p.on, p.own);
                $("viewer").className = p.on ? "open" : "open off";
            }
        }

        // name: a subfolder or photo in this folder, or "." for itself; on:
        // true, false, or null to follow the folder above. Changes go out
        // one by one, and the page follows the last answer.
        function turn (name, on)
        {
            unsaved++;
            saving = saving.then(async () =>
            {
                try {
                    const res = await fetch(url(folder.path), {
                        method: "PATCH",
                        headers: {"Content-Type": "application/json"},
                        body: JSON.stringify({[name]: on}),
                    });
                    if (!res.ok) throw new Error(res.status);
                    folder = await res.json();
                } catch (e) {
                    alert("저장하지 못했습니다: " + e.message);
                }
                if (--unsaved === 0) redraw();
            });
        }

        // The thumbnail at once, and the photo at the window's size when it
        // stays: making one takes the server a second or so
        function view (i)
        {
            viewed = i;
            const p = folder.photos[i];
            $("title").textContent = (i + 1) + " / " + folder.photos.length +
                    "  " + p.name;
            $("small").src = urlIn(p.name) + "?o=thumbnail";
            $("large").removeAttribute("src");
            $("prev").disabled = i === 0;
            $("next").disabled = i === folder.photos.length - 1;
            redraw();
            clearTimeout(largeTimer);
            largeTimer = setTimeout(() =>
            {
                const w = Math.round(innerWidth * devicePixelRatio);
                const h = Math.round(innerHeight * devicePixelRatio);
                $("large").src = urlIn(p.name) + "?width=" + w + "&height=" + h;
            }, SETTLED);
        }

        function step (by)
        {
            if (folder.photos[viewed + by]) view(viewed + by);
        }

        function close ()
        {
            clearTimeout(largeTimer);
            cells.get(folder.photos[viewed].name).
                    scrollIntoView({block: "nearest"});
            viewed = null;
            $("viewer").className = "";
        }

        onSetting($("here"), () => folder.above, (on) => turn(".", on));
        onSetting($("shown"), () => folder.on,
                (on) => turn(folder.photos[viewed].name, on));
        $("prev").onclick = () => step(-1);
        $("next").onclick = () => step(1);
        $("close").onclick = close;
        document.onkeydown = (e) =>
        {
            if (viewed === null) return;
            if (e.key === "ArrowLeft") step(-1);
            if (e.key === "ArrowRight") step(1);
            if (e.key === "Escape") close();
            if (e.key === " ") {
                e.preventDefault();
                clickSetting($("shown"), e);
            }
        };

        // Back from a subfolder, the browser may show the page as it was left
        window.onpageshow = (e) =>
        {
            if (e.persisted) location.reload();
        };

        build();
        redraw();
        </script>
        </body></html>
        HTML
    end
end
