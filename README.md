# Ask AI

An "Ask AI" chat tab for WoW Forever. Ask Claude about your character, with
Shift+Clicked items and quests as context:

- "is [item] better for me than what I wear?"
- "how do I do [quest]?"
- "which talent should I take next?"

Every question automatically carries your level, race, class, talents, gear,
stats, zone and quest log. Linked items include their full tooltip, plus the
tooltip of the item you currently wear in that slot.

## How it works

WoW addons cannot use the internet, so a small companion app on your Mac does it:

1. You ask in game. The addon flashes your question as a black-and-white grid in
   the top-left corner for a couple of frames and takes a screenshot.
2. The companion sees the screenshot, reads the question, deletes the screenshot
   and asks Claude.
3. When the answer is ready (and WoW is the front window) the companion presses
   Ctrl+Option+Shift+F9. The addon briefly focuses a hidden text box, and the
   companion pastes the answer in with Cmd+V and puts your clipboard back.

Your own screenshots are never touched. Answers wait until you are out of combat
and not typing in chat.

## Setup (once)

1. **Open the companion:** double-click `companion/Ask AI.app`. It lives in the menu
   bar (speech-bubble icon) and has no window or Dock icon.
2. **Allow key presses:** macOS asks on first launch; turn on "Ask AI" under
   System Settings > Privacy & Security > Accessibility. The menu also has a
   shortcut to that page while the permission is missing.
3. **Connect Claude** (menu-bar icon > Settings...), one of:
   - Paste an Anthropic API key. It is stored in your Keychain and billed per use.
   - Or use your Claude subscription through Claude Code: open Terminal, run `claude`
     and sign in with `/login` if it asks. No key needed.
4. **Start at Login:** tick it in the menu so you never have to open the app again.
   It idles until World of Warcraft is running.
5. **In game:** enable "Ask AI" in the AddOns list, log in, and type `/ai test`.
   You should get "The bridge works" back in the Ask AI tab.

The app keeps no logs and writes nothing to disk except its settings.

## Using it

- Click the **Ask AI** tab, press Enter (the box starts with `/ai `), type,
  Shift+Click items or quests to link them, press Enter.
- `/ai <question>` works from any tab.
- `/ai reset` starts a new conversation, `/ai tab` recreates the tab,
  `/ai help` lists the commands.

## Settings

Menu-bar icon > Settings...: how to connect to Claude, the model (default
`claude-opus-5-5`), effort (`Low` is faster, `High` thinks more) and the
Screenshots folder if yours is somewhere else.

If the grid is not read reliably, raise the cell size in game with
`/run AskAIDB.cell = 5` and `/reload`.

## Development

- `companion/macos/` holds the app's source. `./build.sh` rebuilds `Ask AI.app`
  (needs the Xcode command line tools). The build is ad-hoc signed, so the
  Accessibility permission must be granted again after each rebuild.
- `swift make_icon.swift` (in `companion/macos/`) redraws the icon: `AppIcon.icns`
  for the Mac app and `icon.tga` for the in-game addon list.
- `companion/askai_companion.py` is the same bridge as a Terminal script
  (`python3 askai_companion.py`, settings in `config.json`). Do not run it together
  with the app: both would answer the same question.
