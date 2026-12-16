local package = ...

package.includes = {
    "router.lua",
    "lines.lua",
    "frames.lua",
    "ui.lua",
}

-- must be defined in this entry file: the game does not call it when it is defined in an included file
function package:init_ui()
    package.setup_editor()
end
