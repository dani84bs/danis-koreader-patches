-- Before the device suspends: turn Wi-Fi on, broadcast PreSuspendSync once
-- connected (registered as a Profiles auto-exec trigger, "before sleep,
-- with Wi-Fi") so a bound profile can run sync actions, then let suspend
-- proceed. We never disable Wi-Fi ourselves: on devices whose Suspend
-- handler routes through Device:onPowerEvent (Kobo, Cervantes,
-- PocketBook, reMarkable, Kindle, Sony-PRSTUX, SDL), core already
-- unconditionally disables Wi-Fi there if it's on, so doing it ourselves
-- first only duplicates that. On Android, which has no such routing (its
-- Suspend handler is just powerd:beforeSuspend(), which never touches
-- Wi-Fi), NetworkMgr:disableWifi() doesn't even disable anything - Android
-- has no programmatic Wi-Fi toggle, so it opens the system Wi-Fi Settings
-- screen instead (see device/android/device.lua's turnOnWifi/turnOffWifi,
-- both just android.openWifiSettings()). Calling it ourselves there just
-- means "our own sync finished" involuntarily bounces the reader to
-- Settings, once per sleep cycle, for no actual effect.
--
-- Hooks into UIManager.event_handlers.Suspend, not the broadcast
-- Event:new("Suspend"): by the time that broadcast fires, the core suspend
-- path has already force-disabled Wi-Fi (and on Kobo, will force-disable it
-- again right before the kernel-level sleep). The handler slot runs before
-- any of that.
--
-- Patched into profiles.koplugin because Profiles is a hard dependency
-- (nothing can consume PreSuspendSync without it) and because it's
-- instantiated once per UI context (FileManager, ReaderUI, ...), giving us
-- the same per-context `self`/`self.ui` access a real plugin would get.
-- UIManager.event_handlers.Suspend is a single global slot though, so the
-- wrap itself must happen exactly once, guarded separately from the
-- per-context trigger registration.

local userpatch = require("userpatch")
local Device = require("device")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local _ = require("gettext")

-- Comfortably past NetworkMgr's own ~45s connect timeout.
local FALLBACK_TIMEOUT_SECONDS = 300
local EVENT_PRE_SUSPEND_SYNC = "PreSuspendSync"

-- Dispatcher:execute is fire-and-forget: broadcasting PreSuspendSync only
-- guarantees bound actions have *started*, not finished. An action that
-- kicks off its own async work (a subprocess, a scheduled HTTP call) needs
-- real wall-clock time on the UI loop to actually complete - confirmed live
-- (AnnotationSync + reading-stats sync both bound to the same profile):
-- proceeding to suspend ~100ms after the broadcast cut both off mid-sync,
-- with nothing landing on the remote server. This grace window keeps Wi-Fi
-- and the UI loop alive long enough for that work to actually land, at the
-- cost of not suspending as fast as a plain power-button press otherwise
-- would.
--
-- Smaller than FALLBACK_TIMEOUT_SECONDS, on purpose: that one guards a rare
-- case (Wi-Fi never connects at all) where failing fast toward suspend is
-- fine. A slow or hung sync action is the common case here (AnnotationSync's
-- own *failure* path alone took ~26s live) - trading battery/wake time for
-- sync reliability, but still leaving a 120s margin under the fallback so a
-- properly hung sync doesn't eat the full 300s budget too.
local SYNC_GRACE_SECONDS = 180

local suspend_handler_wrapped = false

local function wrapSuspendHandler()
    if suspend_handler_wrapped then
        return
    end
    suspend_handler_wrapped = true

    local orig_suspend_handler = UIManager.event_handlers.Suspend
    local in_progress = false

    UIManager.event_handlers.Suspend = function()
        if in_progress then
            logger.info("BeforeSleep: Suspend fired while a cycle is already in flight, ignoring")
            return
        end
        in_progress = true
        logger.info("BeforeSleep: Suspend fired, starting the Wi-Fi/sync cycle")

        local proceeded = false
        local fallback_task
        local function proceedToSuspend()
            if proceeded then
                return
            end
            proceeded = true
            in_progress = false
            UIManager:unschedule(fallback_task)
            logger.info("BeforeSleep: proceeding to suspend")
            orig_suspend_handler()
        end
        fallback_task = function()
            logger.info("BeforeSleep: fallback timeout reached, forcing suspend")
            proceedToSuspend()
        end
        UIManager:scheduleIn(FALLBACK_TIMEOUT_SECONDS, fallback_task)

        NetworkMgr:turnOnWifiAndWaitForConnection(function()
            logger.info("BeforeSleep: Wi-Fi connected, broadcasting PreSuspendSync")
            -- Broadcast before showing our own message: Dispatcher routes
            -- category="none" actions via UIManager:sendEvent, which only
            -- reaches the topmost widget. Showing InfoMessage first would
            -- steal that slot and could swallow every bound action (see
            -- 2-sendevent-broadcast-fallback.lua for the general fix; this
            -- ordering avoids relying on it for our own message).
            UIManager:broadcastEvent(Event:new(EVENT_PRE_SUSPEND_SYNC))
            UIManager:show(InfoMessage:new{
                text = _("Syncing before sleep…"),
                timeout = SYNC_GRACE_SECONDS,
            })
            UIManager:scheduleIn(SYNC_GRACE_SECONDS, proceedToSuspend)
        end)
    end

    logger.info("BeforeSleep: wrapped the Suspend handler")
end

local function setupOnInstance(self)
    if not Device:hasWifiToggle() then
        logger.info("BeforeSleep: no Wi-Fi toggle on this device, staying inactive")
        return
    end

    self:registerAutoExecTrigger({
        text = _("before sleep, with Wi-Fi"),
        event = EVENT_PRE_SUSPEND_SYNC,
    })

    wrapSuspendHandler()
end

userpatch.registerPatchPluginFunc("profiles", function(plugin)
    if plugin._beforesleep_patched then
        return
    end
    plugin._beforesleep_patched = true

    -- registerPatchPluginFunc's patch_func runs AFTER PluginLoader has
    -- already called .new()/.init() on the instance that triggered this
    -- very call (PluginLoader:createPluginInstance calls plugin.new before
    -- invoking any registered patch_func). Wrapping plugin.init alone would
    -- therefore miss that first instance entirely - reach it directly via
    -- PluginLoader's own bookkeeping instead, then wrap init for every
    -- instance created afterwards.
    local PluginLoader = require("pluginloader")
    local first_instance = PluginLoader.loaded_plugins and PluginLoader.loaded_plugins[plugin.name]
    if first_instance then
        setupOnInstance(first_instance)
    end

    local orig_init = plugin.init
    plugin.init = function(self)
        orig_init(self)
        setupOnInstance(self)
    end
end)
