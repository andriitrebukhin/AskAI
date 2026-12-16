# Ask AI

An "Ask AI" chat tab for WoW Forever. Ask Claude or ChatGPT about your character, with
Shift+Clicked items and quests as context:

- "is [item] better for me than what I wear?"
- "how do I do [quest]?"
- "which talent should I take next?"

Website: https://andrii.is-a.dev/AskAI/

Every question automatically carries your level, race, class, talents, gear,
stats, combat numbers, professions, weapon skills, XP, hearthstone location, zone
and quest log. Linked items include their full tooltip, plus the
tooltip of the item you currently wear in that slot.

## How it works

WoW addons cannot use the internet, so a small companion app on your Mac does it:

1. You ask in game. The addon flashes your question as a black-and-white grid in
   the top-left corner for a couple of frames and takes a screenshot.
2. The companion sees the screenshot, reads the question, deletes the screenshot
   and asks the AI.
3. When the answer is ready (and WoW is the front window) the companion presses
   Ctrl+Option+Shift+F9. The addon briefly focuses a hidden text box, and the
   companion pastes the answer in with Cmd+V and puts your clipboard back.

Your own screenshots are never touched. Answers wait until you are out of combat
and not typing in chat.

## Requirements

- World of Warcraft, Forever client.
- A Mac running macOS 13 or later (the companion app is Mac-only for now).
- One of: an Anthropic API key, a Claude subscription with Claude Code, or an
  OpenAI API key for ChatGPT.

## Install

Download both files from the latest
[release](https://github.com/andriitrebukhin/AskAI/releases):
`AskAI-<version>.zip` (the addon) and `AskAI-Companion-macOS-<version>.zip` (the app).

### 1. The addon

1. Quit World of Warcraft.
2. Unzip `AskAI-<version>.zip`. You get a folder named `AskAI`.
3. Move that folder into the game's AddOns folder:
   `/Applications/World of Warcraft/_forever_/Interface/AddOns/`
   (in Finder: Go > Go to Folder... and paste the path). Create `AddOns` if it
   does not exist.
4. Check the result: `AddOns/AskAI/AskAI.toc` must exist. The folder has to be
   called exactly `AskAI`, with no extra folder around it.
5. Start the game. On the character screen click **AddOns** and make sure
   "Ask AI" is ticked.

### 2. The companion app

1. Unzip `AskAI-Companion-macOS-<version>.zip` and move **Ask AI** to your
   Applications folder.
2. Open it. The app is not signed by a registered developer yet, so macOS blocks
   the first launch: go to System Settings > Privacy & Security, scroll down and
   click **Open Anyway** next to the "Ask AI" message.
3. It now lives in the menu bar (speech-bubble icon); it has no window or Dock icon.
4. **Allow key presses:** turn on "Ask AI" under System Settings > Privacy &
   Security > Accessibility. The app asks on first launch, and its menu has a
   shortcut to that page while the permission is missing.
5. **Connect an AI** (menu-bar icon > Settings...). Choose **Claude** or
   **ChatGPT** under **AI**, then:
   - Claude: paste an Anthropic API key (billed per use), or use your Claude
     subscription through Claude Code: open Terminal, run `claude` and sign in
     with `/login` if it asks. No key needed then.
   - ChatGPT: paste an OpenAI API key from platform.openai.com, billed per use.
     A ChatGPT Plus subscription does not include API access.

   Keys are stored in your Keychain.
6. If your game is not in `/Applications/World of Warcraft`, set the
   **Screenshots folder** in Settings to `<game>/_forever_/Screenshots`.
7. Tick **Start at Login** in the menu so you never have to open the app again.
   It idles until World of Warcraft is running.

### 3. Check it works

In game, type `/ai test`. "The bridge works" should appear in the Ask AI tab
within a few seconds. If nothing comes back, check that the app is running, has
the Accessibility permission, and points at the right Screenshots folder.

The app keeps no record of your questions or answers; it saves only its settings.

### Updating

From version 1.3.0 the app updates itself. It checks GitHub for a new release every
few hours, shows **Install Update** in its menu and mentions the new version once in
game. Nothing is installed until you click Install. The update replaces the app and
the `AskAI` addon folder (type `/reload` in game afterwards), and is only accepted if
it is signed with the same certificate as the app you have. **Check for Updates...**
in the menu looks right away.

To update from 1.2.0 or older, replace the `AskAI` folder and the app by hand once,
then turn the app's Accessibility permission off and on again. If macOS asks whether
Ask AI may use its saved key, click **Always Allow**.

## Using it

- Click the **Ask AI** tab, press Enter (the box starts with `/ai `), type,
  Shift+Click items or quests to link them, press Enter.
- `/ai <question>` works from any tab.
- `/ai reset` starts a new conversation, `/ai tab` recreates the tab,
  `/ai help` lists the commands.

## Settings

Menu-bar icon > Settings...: which AI to use and how to connect to it, the model
(defaults `claude-opus-5-5` for Claude and `gpt-6.2-astra` for ChatGPT;
`gpt-6.2-sol` is a cheaper ChatGPT model), effort (`Low` is faster, `High` thinks more) and the
Screenshots folder if yours is somewhere else.

To change how the AI answers, set **Answer length** (Short: 1 to 3 lines,
Normal: 2 to 6, Detailed: with reasoning and tips) and write anything else under
**Your instructions**, in plain words: "No greetings", "Always answer in
English", "Give coordinates for every quest step". Changes apply to the next
question. Switching between Claude and ChatGPT starts a new conversation.

If the grid is not read reliably, raise the cell size in game with
`/run AskAIDB.cell = 5` and `/reload`.

## Development

- Clone the repository straight into `Interface/AddOns` (the folder must be `AskAI`).
- `companion/macos/` holds the app's source. `./build.sh` builds
  `companion/Ask AI.app` for your Mac (needs the Xcode command line tools). It is
  signed with the "Ask AI Code Signing" certificate if your login keychain has it,
  otherwise ad hoc, in which case the Accessibility permission must be granted again
  after each rebuild.
- `./package.sh` builds the two release zips into `dist/`, using the version in
  `AskAI.toc`. It needs the certificate, because installed apps only accept updates
  signed with it.
- `swift make_icon.swift` (in `companion/macos/`) redraws the icon: `AppIcon.icns`
  for the Mac app and `icon.tga` for the in-game addon list.
- `companion/askai_companion.py` is the same bridge as a Terminal script
  (`python3 askai_companion.py`, settings in `config.json`). Do not run it together
  with the app: both would answer the same question.
