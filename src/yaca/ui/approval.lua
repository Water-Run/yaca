--[[
Author: WaterRun
Date: 2026-12-15
File: approval.lua
Description: Conversation-local approval strip, a deadline indicator supplied by the independent reviewer and an optional read-only inspection of the complete proposed action.
]]

local native = require("yaca.native")
local kit = require("yaca.ui.kit")
local ink = require("yaca.ui.ink")
local window = require("yaca.ui.window")
local util = require("yaca.util")
local t = require("yaca.i18n").t
local M = {}

-- Inspect complete text as inert Unicode, never as executable markup or an interactive log.
--@param panel table Current pending operation, including the owning view.
--@return nil No return value.
--@effect Opens an owned read-only window. Closing it leaves the decision pending in the chat.
local function inspect(panel)
    local request = panel.request
    local owner = panel.view.window
    local form = kit.create("dialog", owner, { text = t("approval_title_full"), resize = true,
        width = 710, height = 498, min_width = 390, min_height = 300 })
    panel.inspector = form
    local title = kit.create("label", form, { text = panel.caption, heading = true, end_ellipsis = true })
    local folder = kit.create("label", form, { text = request.workspace, muted = true, ellipsis = true, tip = request.workspace })
    local body = kit.create("rich", form)
    local close = kit.create("button", form, { text = t("close"), primary = true })
    local note = kit.create("label", form, { text = t("approve_once"), small = true, rail = true, muted = true })
    -- Leave the full text scrollable above a fixed close action, including at the minimum size.
    --@param w integer Logical client width.
    --@param h integer Logical client height.
    --@return nil No return value.
    --@effect Sizes the preview and footer without selecting or copying the text.
    kit.reflow(form, function(w, h)
        native.ui_frame(form, 0, kit.px(h - 56))
        kit.place(title, 18, 10, w - 36, 28)
        kit.place(folder, 18, 41, w - 36, 22)
        kit.place(body, 18, 71, w - 36, h - 138)
        kit.place(note, 18, h - 46, w - 157, 40)
        kit.place(close, w - 126, h - 44, 108, 32)
    end)
    local runs = { { text = panel.reason .. "\n", style = { color = ink.orange, bold = true } } }
    -- Keep both the readable description and the exact model arguments available for comparison.
    --@param key string Localized section heading.
    --@param value string|nil Full content, omitted only for unavailable sections.
    --@return nil No return value.
    --@effect Extends the local list of inert text spans.
    local function section(key, value)
        if not value or value == "" then return end
        runs[#runs + 1] = { text = "\n" .. t(key) .. "\n", style = { bold = true, color = ink.indigo } }
        runs[#runs + 1] = { text = util.lf(value) .. "\n", style = { mono = true } }
    end
    section("approval_targets", table.concat(request.paths or {}, "\n"))
    section("approval_before", request.description)
    if request.arguments ~= request.description then section("approval_args", request.arguments) end
    native.ui_reading(body, true)
    window.append_runs({ transcript = body }, runs)
    native.ui_reading(body, false, 0)
    -- Closing an inspection has no authorizing effect, even when Enter is pressed repeatedly.
    --@param event table Close, Escape or OK notification.
    --@return nil No return value.
    --@effect Drops the transient modal and restores focus to the originating Details command.
    local function dismiss(event)
        if panel.inspector ~= form then return end
        panel.inspector = nil
        kit.close_modal(form)
        if panel.view.approval == panel then native.ui_focus(panel.details) end
    end
    kit.on(close, "click", dismiss)
    for _, name in ipairs({ "close", "ok", "cancel" }) do kit.on(form, name, dismiss) end
    kit.show_modal(form, owner)
    native.ui_focus(body)
end

-- Arrange only the panel's own children, keeping its action row independent of long message text.
--@param panel table Approval panel and local child ids.
--@param w integer Logical content width.
--@param h integer Logical height after reserving the transcript and composer.
--@return nil No return value.
--@effect Shows an additional explanation when space permits and leaves all decisions reachable.
local function arrange(panel, w, h)
    local compact = w < 465
    local status = math.min(340, w - (compact and 112 or 226))
    local unit = math.min(107, (w - 40) // 3)
    if compact ~= panel.compact then
        panel.compact = compact
        native.ui_text(panel.heading, compact and panel.request.tool or panel.caption)
    end
    native.ui_frame(panel.id, kit.px(34), 0)
    kit.place(panel.heading, 12, 8, w - status - 32, 23)
    kit.place(panel.status, w - status - 12, 9, status, 22)
    kit.place(panel.summary, 12, 39, w - 24, 22)
    local explain = h >= 126
    native.ui_show(panel.explain, explain)
    kit.place(panel.explain, 12, 63, w - 24, 22)
    kit.place(panel.details, 10, h - 38, unit, 30)
    kit.place(panel.deny, w - 18 - 2 * unit, h - 38, unit, 30)
    kit.place(panel.allow, w - 10 - unit, h - 38, unit, 30)
end

-- Insert one approval in the conversation above its editor without taking keyboard focus.
--@param view table Existing chat page with its own composer and transcript.
--@param request table Immutable tool description, resolved paths, reason and original arguments.
--@param answer function Bound to the waiting agent and its one-use request identity.
--@param takeover function Takes the pending action out of automatic review before showing details.
--@return table|nil Panel with per-request callbacks or nil when there are not enough native handles.
--@effect Creates a child page only. A top-level inspection is created exclusively by Details.
function M.show(view, request, answer, takeover)
    if view.approval or native.ui_available() < 16 then return nil end
    local root = kit.create("page", view.page, { text = t("approval_title"), approval = true })
    local panel = { id = root, view = view, request = request }
    local role = ({ yaca = "approval_app", rdp = "approval_rdp", delete = "approval_delete" })[request.tool]
    if request.desktop_view then role = "approval_rdp_view" end
    panel.caption = t(role or "approval_kind_" .. request.kind) .. "  ·  " .. request.tool
    if request.worker then panel.caption = request.worker .. "  ·  " .. panel.caption end
    panel.reason = t(role and request.reason ~= "repeated" and role .. "_note" or "reason_" .. request.reason)
    if request.desktop_auto and request.reason ~= "repeated" then panel.reason = t("rdp_auto_note") end
    local description = util.lf(request.description)
    local preview = util.truncate(description:match("^%s*([^\n]+)") or description, 550):gsub("%c", " ")
    if description:find("\n%s*%S") then preview = preview .. "  …" end
    panel.heading = kit.create("label", root, { strong = true, rail = true, end_ellipsis = true, tip = panel.caption })
    panel.status = kit.create("label", root, { text = t("waiting_approval"), small = true, rail = true, right = true, end_ellipsis = true })
    panel.summary = kit.create("label", root, { text = preview, mono = true, end_ellipsis = true, tip = preview })
    panel.explain = kit.create("label", root, { text = panel.reason, muted = true, small = true, end_ellipsis = true, tip = panel.reason })
    panel.details = kit.create("button", root, { text = t("approval_detail"), symbol = "next", flat = true, tip = t("approval_tip") })
    panel.deny = kit.create("button", root, { text = t("deny"), danger = true })
    panel.allow = kit.create("button", root, { text = t("allow"), tip = t("approve_once") })
    -- Lay out this strip beneath the visible message area in a single placement operation.
    --@param w integer Chat pane width inside margins.
    --@param h integer Strip height in device-independent pixels.
    --@return nil No return value.
    --@effect Updates child positions only on an actual dimension or DPI change.
    function panel.layout(w, h)
        local dpi = kit.px(96)
        if w == panel.width and h == panel.height and dpi == panel.dpi then return end
        panel.width, panel.height, panel.dpi = w, h, dpi
        native.ui_layout(root, arrange, panel, w, h)
    end
    -- Adjust the remaining fraction without rebuilding the text or changing the scroll position.
    --@param phase string Checking, manual escalation, takeover or timeout state.
    --@param seconds integer|nil Rounded seconds left during model review.
    --@param fraction integer|nil Remaining thousandths of the original time.
    --@return nil No return value.
    --@effect Invalidates only the meter band between whole-second changes.
    function panel.progress(phase, seconds, fraction)
        if view.approval ~= panel then return end
        if phase ~= panel.phase or seconds ~= panel.seconds then
            panel.phase, panel.seconds = phase, seconds
            local label = phase == "checking" and t("review_checking", seconds)
                or t(phase == "timeout" and "review_timeout" or phase == "taken" and "review_taken" or "review_manual")
            native.ui_text(panel.status, label)
            native.ui_tip(panel.status, label)
        end
        native.ui_flag(root, phase == "checking" and fraction or -1)
    end
    -- Detach controls and timers once, even on stop or a late HTTP callback.
    --@param none Uses the panel still attached to this chat.
    --@return nil No return value.
    --@effect Restores the transcript's full space without dispatching a decision.
    function panel.close()
        if view.approval ~= panel then return end
        view.approval = nil
        if panel.cancel then panel.cancel() panel.cancel = nil end
        if panel.inspector then kit.close_modal(panel.inspector) panel.inspector = nil end
        kit.destroy(root)
        native.ui_enable(view.send, true)
        native.ui_tip(view.send, t("tip_send"))
        window.layout(view)
    end
    -- An explicit click is the only way to inspect arguments and takes precedence over model review.
    --@param event table Activation of Details.
    --@return nil No return value.
    --@effect Opens the read-only inspector for this request and no other conversation.
    kit.on(panel.details, "click", function(event)
        if view.approval ~= panel or panel.inspector or not view.shown then return end
        takeover()
        if native.ui_available() < 6 then
            native.ui_text(panel.status, t("tab_limit"))
            return
        end
        inspect(panel)
    end)
    -- Ignore stale or background activations. The agent verifies the key and the effective permissions again.
    --@param event table One of the two explicit decision button activations.
    --@return nil No return value.
    --@effect Hands one decision to the active conversation only.
    local function decide(event)
        if view.approval ~= panel or panel.inspector or not view.shown then return end
        answer(event.id == panel.allow and "allow" or "deny")
    end
    kit.on(panel.allow, "click", decide)
    kit.on(panel.deny, "click", decide)
    view.approval = panel
    native.ui_tip(view.send, t("waiting_approval"))
    view.suggest(true)
    native.ui_flag(root, -1)
    window.layout(view)
    native.ui_show(root, true)
    return panel
end

return M
