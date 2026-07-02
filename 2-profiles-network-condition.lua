-- Adds an "if network is connected" condition to the Profiles plugin's
-- auto-execute-on-document-event conditions (alongside orientation, book
-- metadata, file path, collections), so a profile's actions can be gated
-- on network connectivity.
--
-- Uses NetworkMgr:hasDefaultRoute() rather than:
--  - NetworkMgr:isConnected(), which short-circuits to `true` on any Device
--    with hasWifiToggle() == false (Desktop/AppImage/Flatpak, i.e. platforms
--    where KOReader doesn't manage Wi-Fi itself), never reflecting actual
--    connectivity there; and its ping-based fallback for the hasWifiToggle
--    case reads /proc/net/route, which doesn't exist on macOS/BSD.
--  - NetworkMgr:isOnline(), a DNS lookup that can return a stale positive
--    from the OS resolver cache right after Wi-Fi is turned off.
-- hasDefaultRoute() instead asks the kernel for a route via a local UDP
-- "connect" trick (no packets sent, no DNS, no caching), so it reflects
-- the live routing state immediately and works the same across platforms.

local userpatch = require("userpatch")
local Device = require("device")
local NetworkMgr = require("ui/network/manager")
local util = require("util")
local _ = require("gettext")

local CONDITION = "network_connected"
local STATES = {
    { _("Connected"), "connected" },
    { _("Not connected"), "disconnected" },
}

userpatch.registerPatchPluginFunc("profiles", function(plugin)
    -- registerPatchPluginFunc's patch_func receives the plugin *class*
    -- (loaded once and shared across every document/instance), and runs
    -- again each time a new instance is created (i.e. every book you open).
    -- Guard against re-wrapping an already-patched class, or each new
    -- instantiation stacks another wrapper layer, duplicating the menu
    -- entry once more per book opened.
    if plugin._network_condition_patched then return end
    plugin._network_condition_patched = true

    -- 1. Menu: append the new condition to the doc-conditional auto-execute
    -- sub-menu built by Profiles:genAutoExecDocConditionalMenuItem. Wraps
    -- (rather than duplicates) the original menu builder.
    local orig_genAutoExecDocConditionalMenuItem = plugin.genAutoExecDocConditionalMenuItem
    plugin.genAutoExecDocConditionalMenuItem = function(self, text, event, profile_name, separator)
        local menu_item = orig_genAutoExecDocConditionalMenuItem(self, text, event, profile_name, separator)
        local orig_sub_item_table_func = menu_item.sub_item_table_func
        local event_always = event:gsub("All", "")
        menu_item.sub_item_table_func = function()
            local sub_item_table = orig_sub_item_table_func()
            table.insert(sub_item_table, {
                text = _("if network is connected"),
                enabled_func = function()
                    return not util.tableGetValue(self.autoexec, event_always, profile_name)
                end,
                checked_func = function()
                    return util.tableGetValue(self.autoexec, event, profile_name, CONDITION) and true
                end,
                sub_item_table_func = function()
                    local state_item_table = {}
                    for i, state in ipairs(STATES) do
                        state_item_table[i] = {
                            text = state[1],
                            checked_func = function()
                                return util.tableGetValue(self.autoexec, event, profile_name, CONDITION, state[2])
                            end,
                            callback = function()
                                if util.tableGetValue(self.autoexec, event, profile_name, CONDITION, state[2]) then
                                    util.tableRemoveValue(self.autoexec, event, profile_name, CONDITION, state[2])
                                else
                                    util.tableSetValue(self.autoexec, true, event, profile_name, CONDITION, state[2])
                                end
                            end,
                        }
                    end
                    return state_item_table
                end,
                hold_callback = function(touchmenu_instance)
                    util.tableRemoveValue(self.autoexec, event, profile_name, CONDITION)
                    touchmenu_instance:updateItems()
                end,
            })
            return sub_item_table
        end
        return menu_item
    end

    -- 2. Execution: the dispatch loop in Profiles:executeAutoExecDocConditional
    -- is a single closed if/elseif chain with break-on-first-match/OR
    -- semantics across whatever conditions are set on a profile, so it can't
    -- be composed additively from outside without risking double-execution.
    -- This is a full override mirroring that function
    -- (plugins/profiles.koplugin/main.lua) with one added "network_connected"
    -- branch. Keep in sync if upstream changes that function.
    local Screen = Device.screen
    plugin.executeAutoExecDocConditional = function(self, event)
        if self.autoexec[event] == nil then return end
        local function is_match(txt, pattern)
            for str in util.gsplit(pattern, ",") do
                if util.stringSearch(txt, util.trim(str)) ~= 0 then
                    return true
                end
            end
        end
        for profile_name, conditions in pairs(self.autoexec[event]) do
            if self.data[profile_name] then
                local do_execute
                if not conditions.is_new or self.document.is_new then
                    for condition, trigger in pairs(conditions) do
                        if condition == "orientation" then
                            local mode = Screen:getRotationMode()
                            do_execute = trigger[mode]
                        elseif condition == "doc_props" then
                            if self.document then
                                for prop_name, pattern in pairs(trigger) do
                                    local prop = self.ui.doc_props[prop_name == "title" and "display_title" or prop_name]
                                    do_execute = is_match(prop, pattern)
                                    if do_execute then
                                        break -- any prop match is enough
                                    end
                                end
                            end
                        elseif condition == "filepath" then
                            if self.document then
                                do_execute = is_match(self.document.file, self.ui.folder_shortcuts:expandPath(trigger))
                            end
                        elseif condition == "collections" then
                            if self.document then
                                local ReadCollection = require("readcollection")
                                for collection_name in pairs(trigger) do
                                    if ReadCollection:isFileInCollection(self.document.file, collection_name) then
                                        do_execute = true
                                        break -- any collection is enough
                                    end
                                end
                            end
                        elseif condition == CONDITION then
                            local state = NetworkMgr:hasDefaultRoute() and "connected" or "disconnected"
                            do_execute = trigger[state]
                        end
                        if do_execute then
                            break -- execute profile only once
                        end
                    end
                end
                if do_execute then
                    self:executeAutoExec(profile_name, event)
                end
            end
        end
    end
end)
