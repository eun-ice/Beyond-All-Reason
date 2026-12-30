# 3D Rewind

Revisit a fight with a free camera while spectating a match or watching a demo replay. The widget draws historical unit positions from the Picture-in-Picture minimap. It never changes the game clock.

## Using the viewer

Enable the Picture-in-Picture minimap and its history, switch to full spectator vision and wait for a few seconds of history. Click **3D Rewind** at the bottom of the screen or press **Ctrl+Shift+F9**. The shortcut is listed in the keybind editor as `rewind3d`. The button is hidden and the action is inactive while you are playing.

The viewer opens paused about ten seconds before the latest recorded position. Drag the timeline to seek or use the buttons to play backwards, pause and play forwards. Move the camera as usual. **Esc**, **Exit** or the shortcut returns you to the current view.

## Manual test installation

Copy the entire `gui_rewind_3d` folder into your BAR data directory under `LuaUI/Widgets/`. Keep the manifest and translations next to the Lua file. Reload LuaUI or restart the match. **3D Rewind** replaces the older **Replay Rewind 3D** prototype automatically on BAR versions that support widget replacement. If both controls appear, disable **Replay Rewind 3D** manually.

## Limitations

Only recorded history is available. Model orientation and flight height are approximate. Terrain, HUD and sound reflect the current game. The simulation or replay continues unless paused separately.

The viewer hides ground shadows during rewind because they belong to the current frame. It uses PIP history for changes to trees and wrecks when available. At high zoom levels, distant units use stronger team colors.
