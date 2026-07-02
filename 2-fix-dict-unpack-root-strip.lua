-- Fixes Device:unpackArchive() mis-extracting archives that don't wrap
-- their contents in a single top-level directory (e.g. some StarDict
-- dictionaries), where every top-level file's stripped path collapsed
-- to "", clobbering the destination directory itself.

local Device = require("device")
local Archiver = require("ffi/archiver")
local ffiUtil = require("ffi/util")
local T = ffiUtil.template
local _ = require("gettext")
local BD = require("ui/bidi")

function Device:unpackArchive(archive, extract_to, with_stripped_root)
    local arc = Archiver.Reader:new()
    local ok = arc:open(archive)
    if ok then
        for entry in arc:iterate() do
            local dest_path = entry.path
            if with_stripped_root then
                local slash = dest_path:find("/", 1, true)
                if slash then
                    dest_path = dest_path:sub(slash + 1)
                    if dest_path == "" and entry.mode == "directory" then
                        -- Root directory entry itself: ignore.
                        goto continue
                    end
                end
                -- else: no nesting in this entry's path, keep as-is.
            end
            if not arc:extractToPath(entry.path, extract_to.."/"..dest_path) then
                break
            end
            ::continue::
        end
        ok = not arc.err
    end
    if not ok then
        return false, T(_("Extracting archive failed:\n\n%1"), BD.filepath(archive))..string.format("\n\n(%s)", arc.err)
    end
    arc:close()
    os.remove(archive)
    return true
end
