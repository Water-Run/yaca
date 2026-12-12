--[[
Author: WaterRun
Date: 2026-12-13
File: guards.lua
Description: Verify that the native close and restart paths examine live editor content even when the deferred syntax pass has not run. No restart is accepted and no elevation is requested.
]]

package.path = "src/?.lua;" .. package.path
local f = require("test.fixture")
local op = f.op

-- Obtain one expected message box and reject the proposed operation without any desktop input.
--@param title string Expected caption of the child-owned prompt.
--@param marker string Required sentence or fragment in the prompt.
--@param answer integer Standard native command to reject or dismiss the prompt.
--@return nil No return value.
--@effect Sends only No or OK to the matching child-owned prompt.
--@error Fails if an unrelated prompt or implicit restart was presented.
local function dismiss(title, marker, answer)
    local box = f.control(nil, "#32770", title)
    local found = false
    for _, child in ipairs(op(box, "children")) do
        if op(child, "class") == "Static" and op(child, "text"):find(marker, 1, true) then found = true end
    end
    assert(found and (answer == 7 or answer == 1), "unexpected close prompt")
    if answer == 1 then
        local button = f.control(box, "Button")
        assert(not f.find(box, "Button", nil, 2), "expected an informational guard")
        -- Older Windows creates dialog controls before the final default-button placement.
        --@param none Captures the sole standard acknowledgement button.
        --@return boolean True once it is unobscured and can receive an actual click.
        f.until_ready(function() return op(button, "point") == 1 end, "guard pointer target")
        assert(op(button, "point", 1) == 1, "guard button outside the dialog")
    else op(box, "menu", answer) end
    -- Wait until returning to the owning document before editing it again.
    --@param none Captures the modal handle.
    --@return boolean Whether that handle is gone.
    f.until_ready(function() return not op(box, "exists") end, "dismiss guard")
end

-- Race close against the delayed source analyzer on both types of editor, then hold a model request.
--@param root string Disposable installation.
--@param data string Fixture configuration with a loopback endpoint.
--@return nil No return value.
--@effect Changes and reverts generated text, refuses close and restart, and finishes a synthetic request.
--@error Rejects a false prompt, an absent guard, lost text or an unguarded busy chat.
f.case("Close and restart with a pending editor event", function(root, data)
    f.configure(data, f.wire.listen())
    f.start(root, root)
    local main = f.control(nil, nil, "New chat  -  yaca")
    for _, spec in ipairs({ {1212, "Lua", "Settings"}, {1022, "Code editor", "Code editor"} }) do
        local form = f.menu(main, spec[1], spec[2])
        local source = f.rich(form)
        local original = op(source, "text")
        op(source, "text", "print(42)")
        op(main, "menu", 1006)
        dismiss(spec[3], "Discard unsaved changes", 7)
        assert(op(source, "text") == "print(42)")
        op(main, "menu", 1029)
        dismiss("Restart application", "Unsaved drafts or settings: " .. spec[3], 7)
        op(source, "text", original)
        op(main, "menu", 1006)
        -- A reverted edit should close immediately without a new prompt.
        --@param none Uses the original form handle.
        --@return boolean Whether the form has gone away.
        --@error Fails if the close guard treats a native edit notification as a real change.
        f.until_ready(function()
            assert(not f.find(0, "#32770"), "spurious prompt after revert")
            return not op(form, "exists")
        end, "reverted source close")
    end
    op(f.control(main, "Edit"), "text", "Synthetic active job")
    f.click(main, "Send")
    local peer = f.request()
    f.menu(main, 1206, "General")
    op(main, "menu", 1029)
    dismiss("Restart application", "Finish or stop the following work", 1)
    f.answer(peer, f.stream("openai", "BUSY_DONE"))
    f.menu(main, 1008)
    f.expect(main, "BUSY_DONE")
    op(main, "close")
    f.exit(0)
end)
