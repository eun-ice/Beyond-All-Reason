# 3D Rewind

Revisit a fight with a free camera while spectating a match or watching a demo replay. The widget draws historical unit positions from the Picture-in-Picture minimap. It never changes the game clock.

## Using the viewer

Enable the Picture-in-Picture minimap and its history, switch to full spectator vision and wait for a few seconds of history. Click **3D Rewind** at the bottom of the screen or press **Ctrl+Shift+F9**. The shortcut is listed in the keybind editor as `rewind3d`. The button is hidden and the action is inactive while you are playing.

The viewer opens paused about ten seconds before the latest recorded position. Drag the timeline to seek or use the buttons to play backwards, pause and play forwards. Move the camera as usual. **Esc**, **Exit** or the shortcut returns you to the current view.

## Manual test installation

Copy the entire `gui_rewind_3d` folder into your BAR data directory under `LuaUI/Widgets/`. Keep the manifest and translations next to the Lua file. Disable the older **Replay Rewind 3D** prototype if installed, then reload LuaUI or restart the match. The new widget is called **3D Rewind**.

## Graphics

Version 0.2 draws the recorded positions with map lighting, material and normal maps, reflections and soft projected shadows. Ground vehicles follow the current slope. Distant models skip the extra shadow pass.

## Limitations

Only recorded history is available. Model orientation and flight height are approximate. The history does not record turret poses, animations or weapon effects. Terrain, HUD and sound reflect the current game. The simulation or replay continues unless paused separately.

On native macOS, version 0.1 could show shadows without unit models. The updated renderer has been tested on Linux only.
