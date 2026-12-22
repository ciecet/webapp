# The checkbox of a page for what a file or folder is set to
# (foldersettings.rb), inside a label. It is solid for a setting of its own,
# and hollow for what only follows the folder above. A click turns it on or
# off, which leaves no setting when that is as the folder above; with Shift,
# a click keeps on or off as it is and makes that a setting of its own, or
# drops the setting.
module SettingBox
    STYLE = <<~CSS
        .setting { cursor: pointer; user-select: none; }
        .setting input { appearance: none; position: relative;
                box-sizing: border-box; width: 22px; height: 22px; margin: 0;
                vertical-align: middle; border: 2px solid #bbb;
                border-radius: 4px; background: rgba(0, 0, 0, 0.6);
                box-shadow: 0 0 0 1px rgba(0, 0, 0, 0.6); cursor: pointer; }
        .setting input:checked::before { content: ""; position: absolute;
                left: 5px; top: 0; width: 5px; height: 11px;
                border: solid #ddd; border-width: 0 3px 3px 0;
                transform: rotate(45deg); }
        .setting.own input { border-color: #fff; background: #fff; }
        .setting.own input:checked { background: #07f; }
        .setting.own input:checked::before { border-color: #fff; }
    CSS

    # above: a function that tells whether the folder above is on, or null
    # for the root, which has none. change: called with the new setting:
    # true, false, or null for none.
    SCRIPT = <<~JS
        function showSetting (box, on, own)
        {
            const label = box.closest("label");
            box.checked = on;
            label.classList.toggle("own", own);
            label.title = own ? "직접 설정함" : "위 폴더를 따름";
        }

        function onSetting (box, above, change)
        {
            const label = box.closest("label");
            box.onclick = (e) =>
            {
                const on = !box.checked;    // before this click
                const own = label.classList.contains("own");
                if (e.shiftKey && above() === null) {
                    box.checked = on;
                    return;
                }
                let setting = !on;
                if (e.shiftKey) {
                    setting = own ? null : on;
                } else if (setting === above()) setting = null;
                showSetting(box, setting ?? above(), setting !== null);
                change(setting);
            };

            // Some browsers do not pass a click with Shift on to the box
            label.onclick = (e) =>
            {
                if (!e.shiftKey || e.target === box) return;
                e.preventDefault();
                clickSetting(box, e);
            };
        }

        // As a click on the box, with Shift if e, an event, has it
        function clickSetting (box, e)
        {
            box.dispatchEvent(new MouseEvent("click",
                    {shiftKey: e.shiftKey, cancelable: true}));
        }
    JS
end
