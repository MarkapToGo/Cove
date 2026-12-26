<div align="center">

<img src="docs/icon.png" width="128" alt="Cove's icon: a white folder with a smile on blue">

# Cove

**A calm file browser for the Mac.**<br>
It looks like Finder, and has the things you miss there.

[**Download for Mac**](https://github.com/MarkapToGo/Cove/releases/latest/download/Cove.dmg) &nbsp;·&nbsp; [All versions](https://github.com/MarkapToGo/Cove/releases) &nbsp;·&nbsp; [Report a problem](https://github.com/MarkapToGo/Cove/issues)

[![Build](https://github.com/MarkapToGo/Cove/actions/workflows/build.yml/badge.svg)](https://github.com/MarkapToGo/Cove/actions/workflows/build.yml)

<img src="docs/list.png" width="900" alt="Cove's window with a folder tree in the sidebar and a list of files">

</div>

A new window is as plain as Finder's. Everything else is one shortcut away and stays out of sight until you use it. Cove is a native app, speaks ten languages, and doesn't collect anything about you.

## What it can do

<img src="docs/features.png" width="100%" alt="Twelve features of Cove, each shown in a small window. The list below has the same as text.">

<details>
<summary>The same as text</summary>

- **Two panes:** Two folders side by side, each with its own path and view. Press ⌃⌘P.
- **A path you can type:** Click beside the path, or press ⌘L. Tab completes names.
- **Cut and paste:** ⌘X and ⌘V move files, as in Windows.
- **Folder tree:** Unfold folders right in the sidebar.
- **Views that stay:** Photos as icons, documents as a list. Each folder remembers.
- **Folder sizes:** In the list, and as an overview of what takes up space.
- **Rename many files:** With a preview before anything changes.
- **Trash with Put Back:** See where each file was and send it back there.
- **History:** Everything you moved, renamed or deleted, each with its own undo.
- **Text and Markdown:** Read and edit them in Cove, with colors for code.
- **Quick jump:** Press ⌘K and type part of a folder name or command.
- **Cloud drives (beta):** Connect them with rclone, encrypted ones too.

</details>

There are also tabs, columns, tags, Zip, a shelf for collecting files, and new files by right-click. Cloud drives use the free tool [rclone](https://rclone.org), which Cove can download for you. They are in **beta**: they have not been tested much yet, so keep a copy of important files elsewhere.

## Languages

English, Deutsch, Español, Français, Italiano, Português (Brasil), Русский, 日本語, 한국어 and 简体中文.

Cove follows the language of your Mac. To choose another one just for Cove, open **System Settings › General › Language & Region › Applications**. Found a clumsy translation? [Report it](https://github.com/MarkapToGo/Cove/issues).

## Install

1. [Download Cove.dmg](https://github.com/MarkapToGo/Cove/releases/latest/download/Cove.dmg) and open it.
2. Drag Cove into Applications and open it there.
3. The first time, macOS says it can't check Cove. Click **Done**, then open **System Settings › Privacy & Security**, scroll down and click **Open Anyway**.

Step 3 is needed once, because Cove isn't registered with Apple's paid developer program. If you'd rather not trust a finished download, you can [build it yourself](#build-it-yourself).

Cove needs macOS 26 or later and runs on Apple silicon and Intel. So far it has only been tested on macOS 27 with Apple silicon.

### Updates

Cove looks for a new version once a day, loads it in the background and uses it the next time you open it. You can switch this off in the settings. Every update is signed with the project's own key, and Cove refuses anything that doesn't match it.

## How Cove treats your files

- Deleting means moving to the Trash. The only exception is cloud drives, which have none: there Cove warns you every time.
- If a name is taken, Cove asks. A file you replace goes to the Trash first.
- Copies get their final name only once they are complete.
- Undo never overwrites anything.

## Build it yourself

You need Apple's command line tools (`xcode-select --install`) with Swift 6.2 or later. There is nothing else to install.

```bash
git clone https://github.com/MarkapToGo/Cove.git
cd Cove
./scripts/build-app.sh
open build/Cove.app
```

`./scripts/test.sh` runs the tests. `./scripts/make-dmg.sh` packs the installer.

A tag such as `v0.2.0` makes GitHub build, test, sign and publish a release. All installed copies then update themselves.

---

<sub>Cove isn't connected to Apple or to any of the cloud services. Their names and logos belong to their owners.</sub>
