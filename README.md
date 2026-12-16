# Advanced Behavior Formatter

A mod for [Desynced](https://store.steampowered.com/app/1450900/) that makes the Behavior Editor easier to read: tidy up nodes, route and shape connection lines, and put frames around groups.

**[Get it on the Steam Workshop](https://steamcommunity.com/sharedfiles/filedetails/?id=3693341165)**

![Before and after](workshop/01_before_after.png)

## Features

- **Tidy up:** align the selected nodes, or the whole behavior if nothing is selected.
- **Vertical alignment:** stack nodes in a column.
- **Right-angled lines:** they go around nodes and keep a distance from each other.
- **Editable lines:** drag a line to add a point, bend it with the handles, double-click to reset it.
- **Groups:** frames with a name and a color. Drag the title to move the whole group.

Only the look of your behaviors changes, never their logic.

## Shortcuts

| Key | Action |
| --- | --- |
| Ctrl+L | Tidy up the selection or everything |
| Ctrl+Shift+L | Align the selection vertically |
| Ctrl+K | Switch between curved and right-angled lines |
| Ctrl+G | Group or ungroup |
| Ctrl+Z | Undo |

## Development

Clone the repository into `Desynced/Content/mods/AdvancedCodingTools` inside the game folder. Press F7 in the game to reload the Lua files.

| File | Content |
| --- | --- |
| `data.lua` | Entry point |
| `ui.lua` | Buttons, shortcuts, options and node alignment |
| `lines.lua` | Connection lines and their handles |
| `router.lua` | Path finding for right-angled lines |
| `frames.lua` | Groups |
| `workshop/` | Images and texts of the Workshop page |

Set `DEBUG = true` in `ui.lua` to run the geometry self test on every reload. The result is printed to the game console.

## License

[MIT](LICENSE)
