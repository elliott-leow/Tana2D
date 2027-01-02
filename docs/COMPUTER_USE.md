# Using Tana2D with computer use

The visible screen is one part of a larger desktop. A running app can have
several windows, all outside the current view. Use **Find a window** to reach
a particular document. This keeps its position on the plane.

## With a keyboard or a visual agent

1. Press **Control + Option + Command + W**. The command palette also lists **Find window**.
2. Type part of the app or document name. Check the location beside each result.
   Use the arrow keys to choose the matching window and press **Return**.
3. Wait for the view to settle at 100%. Look at a fresh screenshot before
   interacting. Click the intended field before typing.
4. **Control + Option + Command + B** goes back to the previous view.

**Control + Option + Command + Return** shows the whole workspace. Click a
window if two candidates have the same name or the app cannot supply titles.
Custom key bindings can override these defaults.

## With a shell

The installed helper uses Python 3 and the local Tana2D socket. It requires
a running, unlocked desktop with the manager active. The example ID is
illustrative. Use an ID returned by the first command on this Mac.

```sh
agent=/Applications/Tana2D.app/Contents/Resources/tana2d-agent.py
python3 "$agent" list "Firefox"
python3 "$agent" reveal 123
```

The search checks every word against the app name and cached window title.
Omit the query to list all candidates. Titles may appear a moment later.
Keep the output local because document titles can contain private information.

The helper checks the window ID and owning process, waits for the camera to
stop at 100% and verifies Tana2D's focused, on-screen and native-frame flags.
A nonzero exit means it could not confirm the target. List again and inspect
the desktop before acting. With `visual_only`, Firefox's Accessibility endpoint
is unavailable. The manager checks the foreground application and the window
under the center of the tile. Keyboard focus inside the app is unconfirmed.

For clients that already speak JSON, the corresponding low-level requests are

```sh
wm=/Applications/Tana2D.app/Contents/MacOS/tana2d
"$wm" -m strip windows
"$wm" -m strip reveal 123
```

The second command accepts an optional PID after the ID and only acknowledges
the request. Poll `strip windows` to check the outcome. Location describes
intersection with the current view. Another window, a prompt or a menu can
still cover a control. Always get new coordinates after navigation.

## Instructions for a computer-use session

> On this Mac, Tana2D manages an extended desktop. If a window is missing,
> use Control + Option + Command + W, search by app or document, choose the
> matching result and press Return. Wait for the camera to stop. Inspect a
> fresh screenshot and click the intended field before typing. If a shell is
> available, use the installed tana2d-agent.py list and reveal commands.

These instructions can be included in an agent's task. Tana2D does not
configure external agents or give them extra permissions.
