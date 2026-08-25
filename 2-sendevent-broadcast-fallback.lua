-- UIManager:sendEvent only delivers to the topmost widget in the window
-- stack (plus its active_widgets, plus anything flagged is_always_active).
-- Dispatcher:execute uses sendEvent for every action it fires, so a
-- Profiles/Hotkeys/Gestures-bound action can be silently swallowed with no
-- error if any unrelated dialog happens to be topmost at the moment it
-- fires. This adds one fallback: only when the normal targeted delivery
-- finds no consumer at all, fall through to a full broadcast (the same
-- delivery UIManager:broadcastEvent already does) instead of dropping the
-- event. This never changes behavior for an event that already had a
-- consumer via the normal path.
--
-- Scoped to Dispatcher:execute's own sendEvent calls only (swapped in for
-- the duration of that one synchronous call, then restored), rather than
-- replacing UIManager:sendEvent globally: sendEvent is also the delivery
-- path for plenty of core, non-Dispatcher events (Resume, FlushSettings,
-- etc.) that are deliberately targeted at just the topmost widget, and a
-- global broadcast fallback there reaches handlers that were never meant
-- to run outside that widget being topmost - up to and including waking
-- background subprocess work at moments (e.g. app suspend/resume) where
-- that's unsafe. Dispatcher:execute is a single non-yielding, synchronous
-- loop of sendEvent calls, so save/restore around it is race-free.
--
-- Mirrors the current body of UIManager:sendEvent (frontend/ui/uimanager.lua)
-- verbatim up to its normal return points; keep in sync if upstream changes
-- that function.

local Dispatcher = require("dispatcher")
local UIManager = require("ui/uimanager")

local function sendEventWithBroadcastFallback(self, event)
    local top_widget
    local checked_widgets = {}
    for i = #self._window_stack, 1, -1 do
        local widget = self._window_stack[i].widget
        checked_widgets[widget] = true
        if widget.toast then
            widget:handleEvent(event)
        else
            top_widget = widget
            break
        end
    end

    if not top_widget then
        return
    end

    if top_widget:handleEvent(event) then
        return
    end
    if top_widget.active_widgets then
        for _, active_widget in ipairs(top_widget.active_widgets) do
            if active_widget:handleEvent(event) then
                return
            end
        end
    end

    local i = #self._window_stack
    while i > 0 do
        local widget = self._window_stack[i].widget
        if not checked_widgets[widget] then
            checked_widgets[widget] = true
            if widget.active_widgets then
                for _, active_widget in ipairs(widget.active_widgets) do
                    if active_widget:handleEvent(event) then
                        return
                    end
                end
            end
            if widget.is_always_active then
                if widget:handleEvent(event) then
                    return
                end
            end
            i = #self._window_stack
        else
            i = i - 1
        end
    end

    -- Nothing in the normal targeted-delivery path consumed the event -
    -- give every widget a chance rather than silently dropping it.
    self:broadcastEvent(event)
end

local orig_execute = Dispatcher.execute

Dispatcher.execute = function(self, settings, exec_props)
    local orig_sendEvent = UIManager.sendEvent
    UIManager.sendEvent = sendEventWithBroadcastFallback
    local ok, err = pcall(orig_execute, self, settings, exec_props)
    UIManager.sendEvent = orig_sendEvent
    if not ok then
        error(err)
    end
end
