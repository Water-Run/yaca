--[[
Author: WaterRun
Date: 2026-12-23
File: scrollback.lua
Description: Page the visible conversation by complete messages without changing Context facts, tool batches or the model view.
]]

local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local t = require("yaca.i18n").t
local M = {}
local records, bytes = 96, 16384

-- Find a bounded suffix ending at a given message, including the owner of each tool result.
--@param messages table Full chronological history.
--@param last integer Inclusive end of the page.
--@return integer First message to render. One message and its tools may exceed either budget.
function M.first(messages, last)
    local first, used = last + 1, 0
    while first > 1 do
        local start, cost = first - 1, 0
        while start > 1 and messages[start].role == "tool" do
            cost = cost + math.min(1024, #messages[start].content) + 160
            start = start - 1
        end
        local message = messages[start]
        cost = cost + #(message.content or "") + 128 + #(message.images or {}) * 2048
        if message.role == "assistant" and start > 1 and messages[start-1].role == "user" then
            start = start - 1
            cost = cost + #messages[start].content + 128 + #(messages[start].images or {}) * 2048
        end
        if first <= last and (last - start + 1 > records or cost + used > bytes) then break end
        first, used = start, used + cost
    end
    return first
end

-- Show the current range and the available directions without adding text to the transcript.
--@param view table Chat containing the optional pager.
--@return nil No value.
--@effect Updates localized labels, tooltips and navigation permissions.
local function update(view)
    local p = view.pager
    if not p then return end
    local range = t("history_range", p.first, p.last, #p.messages)
    native.ui_text(p.label, ("%d–%d / %d"):format(p.first, p.last, #p.messages))
    native.ui_tip(p.label, range)
    native.ui_enable(p.before, not view.busy and p.first > 1)
    native.ui_enable(p.after, not view.busy and #p.forward > 0)
    native.ui_enable(p.tail, not view.busy and #p.forward > 0)
end

-- Allocate navigation only once a conversation actually spans multiple pages.
--@param view table Main chat with a native document and editor.
--@param render function Replaces only the transcript with the requested slice.
--@return table Local state of the native page controls.
--@effect Creates child controls and binds page changes without reading the model or closing the draft.
local function mount(view, render)
    local p = {label = kit.create("label", view.page, {small=true, muted=true, center=true, ellipsis=true})}
    for _, key in ipairs({"before", "after", "tail"}) do
        local button = kit.create("button", view.page, {text = t("history_" .. key), flat = true, tab = 3})
        p[key] = button
        -- Navigate a single view. Store only indices so a return never requires replaying skipped pages.
        --@param event table Native activation of this direction button.
        --@return nil No value.
        --@effect Renders the selected range and moves to its reading edge.
        kit.on(button, "click", function(event)
            if view.busy or view.stream then return end
            local last, start
            if key == "before" and p.first > 1 then
                p.forward[#p.forward + 1] = p.last
                last = p.first - 1
            elseif key == "after" and #p.forward > 0 then
                start, last = p.last + 1, table.remove(p.forward)
            elseif key ~= "tail" then return end
            native.ui_rich_top(view.transcript)
            render(view, p.messages, last, start)
            if key == "after" then native.ui_rich_top(view.transcript)
            else native.ui_chat(view.transcript, "tail") end
        end)
    end
    return p
end

-- Record the navigation state before replay. Opening the latest page starts a new return stack.
--@param view table Main chat being rendered.
--@param messages table Original messages in chronological order.
--@param last integer|nil Inclusive end, nil to follow the newest message.
--@param render function Renderer used for subsequent navigation.
--@param start integer|nil Known start on a forward jump, preserving the boundary of a grown live page.
--@return integer First index of the requested page.
--@return integer Last index of the requested page.
--@effect Initializes the optional pager and updates its range.
function M.range(view, messages, last, render, start)
    local stop = last or #messages
    local first = start or M.first(messages, stop)
    if not view.pager and first > 1 then
        view.pager = mount(view, render)
        view.reflow()
    end
    local p = view.pager
    if p then
        if not last then p.forward = {} end
        p.first, p.last, p.messages = first, stop, messages
        update(view)
    end
    return first, stop
end

-- Position paging controls above the transcript with large independent click targets.
--@param view table Chat page.
--@param left integer Left logical margin.
--@param top integer Top logical coordinate.
--@param width integer Available logical width.
--@param visible boolean Whether enough room remains for reading.
--@return integer Height taken by the strip, or zero when absent.
--@effect Moves and hides or shows the four reserved controls.
function M.layout(view, left, top, width, visible)
    local p = view.pager
    if not p then return 0 end
    local button = math.min(96, width // 4)
    kit.place(p.before, left, top, button, 32)
    kit.place(p.label, left + button, top + 5, math.max(1, width - 3*button), 22)
    kit.place(p.after, left + width - 2*button, top, button, 32)
    kit.place(p.tail, left + width - button, top, button, 32)
    for _, id in ipairs({p.before, p.label, p.after, p.tail}) do native.ui_show(id, visible) end
    return visible and 36 or 0
end

-- Return to the live conversation before sending and periodically release old rendered blocks.
--@param view table Conversation with a complete session bound to its editor.
--@param render function Renderer for the newest page.
--@param boundary boolean True on entry into a task or after a fully resolved tool batch.
--@return nil No value.
--@effect Preserves live text until a safe boundary and never rolls a stream or a pending tool line.
function M.sync(view, render, boundary)
    if not view.session or view.welcome then return end
    local messages = view.session.facts or view.session.messages
    local p = view.pager
    local browsing = p and #p.forward > 0
    local count = #messages - (p and p.first or 1) + 1
    if boundary and not view.stream and not view.step and (browsing or
        not view.detached and (count > records * 2 or count > 4 and native.ui_rich_length(view.transcript) > bytes * 3)) then
        if browsing then native.ui_rich_top(view.transcript) end
        render(view, messages)
        native.ui_chat(view.transcript, "tail")
    elseif p then
        p.messages = messages
        if not browsing then p.last = #messages end
        update(view)
    end
end

return M
