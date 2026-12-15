--[[
Author: WaterRun
Date: 2026-12-15
File: tabs.lua
Description: Document strip for the Win32 shell. Each page owns its child windows, focus and callbacks. A narrow window scrolls the strip without destroying hidden documents.
]]

local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local t = require("yaca.i18n").t
local M = { height = 38 }

-- Return the position of a live page, or nil for an already closed page.
--@param deck table Tab controller.
--@param tab table|nil Page descriptor.
--@return integer|nil Current position.
local function index(deck, tab)
    for i, item in ipairs(deck.items) do
        if item == tab then return i end
    end
end

-- Resolve a return target by actual visit order, independently of dragging or closing tabs.
--@param deck table Live document strip.
--@param chats boolean True restricts the result to open conversations.
--@return table|nil Last visited qualifying tab, excluding Settings and retired conversations.
function M.recent(deck, chats)
    local best
    for _, tab in ipairs(deck.items) do
        if tab.visited and tab.key ~= "options" and (not chats or tab.chat) and not (tab.chat and tab.chat.closed)
            and (not best or tab.visited > best.visited) then best = tab end
    end
    return best
end

-- Synchronize the icon, enabled state and tooltip with the panel that is actually on screen.
--@param deck table Live document strip with its cache of action states.
--@param button integer Permanent strip command.
--@param symbol string Native icon name.
--@param active boolean Whether this action's destination is currently shown.
--@param enabled boolean Whether the command has a usable destination.
--@param tip string Description of what a click would do in this context.
--@return nil No return value.
--@effect Updates only changed properties, without repainting on every splitter movement.
function M.action(deck, button, symbol, active, enabled, tip)
    local old = deck.actions[button]
    if old and old.active == active and old.enabled == enabled and old.tip == tip then return end
    if not old or old.active ~= active then native.ui_tab(button, active, symbol) end
    if not old or old.enabled ~= enabled then native.ui_enable(button, enabled) end
    if not old or old.tip ~= tip then native.ui_tip(button, tip) end
    deck.actions[button] = { active = active, enabled = enabled, tip = tip }
end

-- Allocate visible tab widths in logical pixels. Preserve the active title first.
--@param width integer Client width.
--@param count integer Number of open pages.
--@param selected integer One-based active index.
--@param first integer Previous leading tab.
--@param pages table|nil Optional page descriptors with native caption measurements.
--@param elevated boolean|nil Reserve one shield only for an elevated process.
--@param workers boolean|nil Reserve the optional subagent toggle next to Settings.
--@return table Strip geometry, including the selected tab even when the strip overflows.
function M.measure(width, count, selected, first, pages, elevated, workers)
    local compact = width < 810
    local actions = 38 + (elevated and 34 or 0) + (workers and 38 or 0)
    local available = width - actions - 102
    local minimum = 112
    local overflow = count * minimum > available
    if overflow then available = available - 60 end
    local visible = math.min(count, math.max(1, available // minimum))
    first = math.min(math.max(1, first, selected - visible + 1), selected, math.max(1, count - visible + 1))
    local last = first + visible - 1
    local widths, spare, demand = {}, available - visible * minimum, 0
    for i = first, last do
        local text = pages and pages[i].measured or 116
        widths[i] = math.max(0, math.min(392, text + 78) - minimum)
        if i ~= selected then demand = demand + widths[i] end
    end
    local extra = math.min(spare, widths[selected])
    spare = spare - extra
    local x = overflow and 68 or 38
    local slots = {}
    for i = first, last do
        local amount = i == selected and extra or math.min(widths[i], widths[i] * spare // math.max(1, demand))
        local size = minimum + amount
        slots[i] = { x = x, width = size }
        x = x + size
    end
    return { slots = slots, first = first, overflow = overflow, compact = compact, actions = width - actions,
        plus = x + (overflow and 30 or 0), arrow = x }
end

-- Update one tab caption and state icon, keeping the outer caption tied to the selected page.
--@param tab table Open page.
--@param title string Current title without status decorations.
--@param symbol string Native symbol or live activity mark.
--@param attention boolean|nil Whether a pending approval needs attention.
--@return nil No return value.
--@effect Repaints the affected button and updates its accessible name.
function M.caption(tab, title, symbol, attention)
    local selected = tab.deck.active == tab
    local text = title:gsub("%c", " ")
    local resized = tab.title ~= nil and tab.title ~= text
    if tab.title ~= text then
        tab.title = text
        native.ui_text(tab.page, text)
        native.ui_text(tab.button, text)
        tab.measured = native.ui_caption_width(tab.button)
        native.ui_text(tab.close, t("close_tab") .. "  " .. text)
        native.ui_tip(tab.button, text .. "   ·   " .. t("tip_tab"))
        native.ui_tip(tab.close, t("close_tab") .. "  " .. text)
    end
    if tab.selected ~= selected or tab.symbol ~= symbol or tab.attention ~= attention then
        tab.selected, tab.symbol, tab.attention = selected, symbol, attention
        native.ui_tab(tab.button, selected, symbol, attention)
        native.ui_tab(tab.close, selected, "close")
    end
    if selected and tab.deck.caption ~= text then
        tab.deck.caption = text
        native.ui_text(tab.root, text .. "  -  yaca")
    end
    if resized then M.layout(tab.deck) end
end

-- Position the strip and selected page without resizing hidden controls unnecessarily.
--@param deck table Active tab controller.
--@return nil No return value.
--@effect Reflows the active viewport and updates overflow navigation.
local function arrange(deck)
    local w, h = native.ui_size(deck.root)
    if w <= 0 or h <= 0 or not deck.active then return end
    local dpi = kit.px(96)
    if deck.measured_dpi ~= dpi then
        for _, tab in ipairs(deck.items) do tab.measured = native.ui_caption_width(tab.button) end
        deck.measured_dpi = dpi
    end
    local width = w * 96 // dpi
    local g = M.measure(width, #deck.items, index(deck, deck.active), deck.first, deck.items, deck.badge ~= nil, deck.children ~= nil)
    deck.first = g.first
    local height = M.height
    native.ui_frame(deck.root, kit.px(height), 0)
    for i, tab in ipairs(deck.items) do
        local slot = g.slots[i]
        if slot then
            kit.place(tab.button, slot.x, 0, slot.width - 30, height)
            kit.place(tab.close, slot.x + slot.width - 30, 0, 30, height)
        end
        native.ui_show(tab.button, slot ~= nil)
        native.ui_show(tab.close, slot ~= nil)
    end
    native.ui_show(deck.prev, g.overflow)
    native.ui_show(deck.next, g.overflow)
    kit.place(deck.toggle, 0, 0, 38, height)
    kit.place(deck.prev, 38, 0, 30, height)
    kit.place(deck.next, g.arrow, 0, 30, height)
    kit.place(deck.add, g.plus, 0, 36, height)
    kit.place(deck.more, g.plus + 36, 0, 24, height)
    local x = g.actions
    if deck.badge then kit.place(deck.badge, x, 0, 34, height) x = x + 34 end
    if deck.children then kit.place(deck.children, x, 0, 38, height) x = x + 38 end
    kit.place(deck.settings, x, 0, 38, height)
    local settings = deck.active.key == "options"
    local destination = settings and M.recent(deck, false)
    M.action(deck, deck.settings, "settings", settings, not settings or destination ~= nil,
        destination and t("strip_return", destination.title) or t("options"))
    local below = math.max(1, h - kit.px(height))
    local panel = deck.workers and deck.workers.place(deck.active.chat, width, height, below * 96 // dpi) or 0
    local offset = deck.dock and native.ui_layout(deck.dock.page, deck.dock.layout,
        width - panel, below * 96 // dpi, height, settings) or 0
    if deck.dock then
        local hint = settings and "nav_in_settings" or not deck.dock.available and "nav_narrow"
            or deck.dock.visible and "nav_hide" or "nav_show"
        M.action(deck, deck.toggle, "panel", deck.dock.visible, deck.dock.available, t(hint))
    end
    local covered = panel == width
    local switched = deck.workers and deck.workers.showing
    local body = switched and deck.workers.editor.page or deck.active.page
    native.ui_show(deck.active.page, not switched and not covered)
    native.ui_move(body, covered and -w or kit.px(offset), kit.px(height),
        covered and w or w - kit.px(offset) - kit.px(panel), below)
end

-- Commit the tab strip and its selected page in one native window operation.
--@param deck table Active document host.
--@return nil No return value.
--@effect Keeps the navigation controls in their own sibling batch.
function M.layout(deck)
    native.ui_layout(deck.root, arrange, deck)
end

-- Switch documents without sending a message, saving settings or stealing another tab's task.
--@param tab table Existing page to bring forward.
--@return nil No return value.
--@effect Remembers the previous focus, swaps child windows and activates the selected controller.
function M.select(tab)
    local deck = tab.deck
    local old = deck.active
    if not index(deck, tab) then return end
    if old == tab then return end
    if old then
        kit.conceal(old.current and old.current.page or old.page)
        local focus = native.ui_focus_id()
        if kit.belongs(focus, old.page) then old.focus = focus end
        deck.leave(old)
        native.ui_show(old.page, false)
    end
    deck.active = tab
    deck.visits = (deck.visits or 0) + 1
    tab.visited = deck.visits
    if old then M.caption(old, old.title, old.symbol, old.attention) end
    M.caption(tab, tab.title, tab.symbol, tab.attention)
    M.layout(deck)
    local focus = tab.focus
    if deck.workers and deck.workers.full then native.ui_focus(deck.workers.focus)
    elseif deck.workers and deck.workers.showing then native.ui_focus(deck.workers.editor.input)
    elseif focus and kit.belongs(focus, tab.page) then native.ui_focus(focus)
    else native.ui_focus(tab.button) end
    deck.enter(tab)
end

-- Cycle through all open documents, wrapping on both ends.
--@param deck table Tab controller.
--@param delta integer Signed page count.
--@return nil No return value.
--@effect Shows the destination document.
function M.cycle(deck, delta)
    local i = index(deck, deck.active)
    if i then M.select(deck.items[(i - 1 + delta) % #deck.items + 1]) end
end

-- Move a live document to an absolute one-based position, preserving its page, focus and work.
--@param deck table Shared tab controller.
--@param from integer Current position.
--@param to integer Final position after removal.
--@return boolean True for a valid request, including an unchanged position.
--@effect Relays out the strip once. No page activation, destruction or conversation restart occurs.
function M.move(deck, from, to)
    if not deck.items[from] or not deck.items[to] then return false end
    if from ~= to then
        table.insert(deck.items, to, table.remove(deck.items, from))
        M.layout(deck)
    end
    return true
end

-- Return the current visual position of a document.
--@param tab table Attached document.
--@return integer|nil Position in the live strip, or nil after closure.
function M.position(tab)
    return index(tab.deck, tab)
end

-- Remove a committed or discarded page after its controller has detached any active work.
--@param tab table Page to release.
--@return nil No return value.
--@effect Destroys its controls, reactivating the previous document or requesting a fresh start page.
function M.remove(tab)
    local deck = tab.deck
    local at = index(deck, tab)
    if not at then return end
    local current = deck.active == tab
    if current then
        deck.leave(tab)
        deck.active = nil
    end
    table.remove(deck.items, at)
    for _, other in ipairs(deck.items) do
        if other.back == tab then other.back = tab.back end
    end
    kit.destroy(tab.page)
    kit.destroy(tab.close)
    kit.destroy(tab.button)
    if not current then M.layout(deck)
    elseif #deck.items == 0 then deck.empty()
    else M.select(tab.back or deck.items[math.min(at, #deck.items)]) end
end

-- Find an existing singleton page so a second invocation preserves its draft and selection.
--@param deck table Tab controller.
--@param key string Singleton page key.
--@return table|nil Matching page.
function M.find(deck, key)
    for _, item in ipairs(deck.items) do if item.key == key then return item end end
end

-- Allocate native caption, close control and a hidden page. The caller installs content before selection.
--@param deck table Shell tab controller.
--@param key string Document kind or singleton identity.
--@param title string Initial caption.
--@param symbol string Native line icon.
--@param editable boolean|nil Track unsaved preference changes.
--@return table New descriptor, initially hidden.
--@effect Adds the document and routes clicks through its identity, independent of tab position.
function M.add(deck, key, title, symbol, editable)
    local tab = { root = deck.root, deck = deck, key = key, back = deck.active, editable = editable }
    tab.page = kit.create("page", deck.root, { text = title })
    tab.button = kit.create("button", deck.root, { tab = 1 })
    tab.close = kit.create("button", deck.root, { tab = 2, peer = tab.button })
    deck.items[#deck.items + 1] = tab
    -- Show the associated page.
    --@param event table Native button event.
    --@return nil No return value.
    --@effect Selects this document by reference.
    kit.on(tab.button, "click", function(event) M.select(tab) end)
    -- Resolve the destination against the current strip after the pointer has been released.
    --@param event table Negative title id for insertion before the target, positive after it.
    --@return nil No return value.
    --@effect Moves only an attached source to a still-attached target.
    kit.on(tab.button, "tabdrop", function(event)
        local at = index(deck, tab)
        if not at then return end
        for i, other in ipairs(deck.items) do
            if other.button == math.abs(event.number) and tab ~= other then
                M.move(deck, at, i + (event.number > 0 and 1 or 0) - (at < i and 1 or 0))
                return
            end
        end
    end)
    -- Request closing from the cross or middle mouse button.
    --@param event table Click notification.
    --@return nil No return value.
    --@effect Checks for pending edits or running tasks before removal.
    local function close(event) deck.close(tab) end
    kit.on(tab.button, "middle", close)
    kit.on(tab.close, "click", close)
    kit.on(tab.close, "middle", close)
    -- A form has finished its own Save or Cancel path.
    --@param none Uses the current tab.
    --@return nil No return value.
    --@effect Retires the page once its caller has completed cleanup.
    tab.done = function() M.remove(tab) end
    M.caption(tab, title, symbol)
    return tab
end

-- Create the permanent commands at the edge of the document strip.
--@param root integer Outer Win32 frame.
--@param callbacks table Controller callbacks enter, leave, close, empty and menu.
--@param menu table Shared command ids.
--@return table Document controller with no pages yet.
--@effect Creates native command buttons and installs the outer resize handler.
function M.create(root, callbacks, menu)
    local deck = { root = root, items = {}, first = 1, actions = {}, enter = callbacks.enter,
        leave = callbacks.leave, close = callbacks.close, empty = callbacks.empty }
    -- Create a command that retains its full accessible name when drawn icon-only.
    --@param label string Translation key.
    --@param symbol string Drawn command icon.
    --@param command integer Command id in the common menu.
    --@return integer Native button handle.
    --@effect Registers the button click with the shared menu dispatcher.
    local function button(label, symbol, command)
        local id = kit.create("button", root, { text = t(label), tab = 3, symbol = symbol })
        -- Execute the corresponding menu action.
        --@param event table Button click.
        --@return nil No return value.
        --@effect Dispatches the command to the application.
        kit.on(id, "click", function(event) callbacks.menu(command) end)
        return id
    end
    deck.toggle = button("navigation", "panel", menu.toggle)
    deck.add = button("new", "plus", menu.new)
    deck.more = button("new_page", "down", menu.more)
    deck.prev = button("previous_tab", "prev", menu.previous)
    deck.next = button("next_tab", "next", menu.next)
    if native.sys_admin() == true then
        deck.badge = kit.create("button", root, { tab = 3, symbol = "uac" })
        native.ui_tip(deck.badge, t("admin_running"))
        -- Explain what running as administrator means for the tools.
        --@param event table Click on the shield.
        --@return nil No return value.
        --@effect Shows an information box.
        kit.on(deck.badge, "click", function(event)
            native.ui_message(root, t("admin_running"), t("admin_running_detail"), "info")
        end)
    end
    native.ui_menu_enable(root, menu.admin, deck.badge == nil)
    if callbacks.workers then
        deck.children = button("multi_panel", "agents", menu.children)
    end
    deck.settings = button("options", "settings", menu.settings_toggle)
    native.ui_tip(deck.more, t("new_page"))
    native.ui_tip(deck.add, t("new"))
    -- Fit the active document when the frame changes size.
    --@param event table Resize notification.
    --@return nil No return value.
    --@effect Repositions strip and active page.
    kit.on(root, "resize", function(event) M.layout(deck) end)
    return deck
end

return M
