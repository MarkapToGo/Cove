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

<table>
<tr>
<td width="50%" valign="top"><img src="docs/features/panes.png" alt="Two folders next to each other, with a file being dragged across"><br><b>Two panes</b><br>Two folders side by side, each with its own path and view (⌃⌘P)</td>
<td width="50%" valign="top"><img src="docs/features/path.png" alt="A path being typed at the bottom of the window"><br><b>A path you can type</b><br>Click beside the path, or press ⌘L. Tab completes names</td>
</tr>
<tr>
<td width="50%" valign="top"><img src="docs/features/cut.png" alt="Two cut files turn pale and appear in another folder"><br><b>Cut and paste</b><br>⌘X and ⌘V move files, as in Windows</td>
<td width="50%" valign="top"><img src="docs/features/tree.png" alt="Unfolded folders in the sidebar"><br><b>Folder tree</b><br>Unfold folders right in the sidebar</td>
</tr>
<tr>
<td width="50%" valign="top"><img src="docs/features/views.png" alt="A photo folder with icons and a document folder with a list"><br><b>Views that stay</b><br>Photos as icons, documents as a list: each folder remembers</td>
<td width="50%" valign="top"><img src="docs/features/sizes.png" alt="Folders with bars that show their size"><br><b>Folder sizes</b><br>In the list, and as an overview of what takes up space</td>
</tr>
<tr>
<td width="50%" valign="top"><img src="docs/features/rename.png" alt="Old and new names side by side"><br><b>Rename many files</b><br>With a preview before anything changes</td>
<td width="50%" valign="top"><img src="docs/features/trash.png" alt="Deleted files with the folder they were in and a Put Back button"><br><b>Trash with Put Back</b><br>See where each file was and send it back there</td>
</tr>
<tr>
<td width="50%" valign="top"><img src="docs/features/history.png" alt="A list of changes, each with an Undo button"><br><b>History</b><br>Everything you moved, renamed or deleted, each with its own undo</td>
<td width="50%" valign="top"><img src="docs/features/text.png" alt="A code file with colors and a formatted Markdown note"><br><b>Text and Markdown</b><br>Read and edit them in Cove, with colors for code</td>
</tr>
<tr>
<td width="50%" valign="top"><img src="docs/features/cloud.png" alt="Logos of eight cloud services and a switch for encryption"><br><b>Cloud drives</b><br>Connect them with <a href="https://rclone.org">rclone</a>, encrypted ones too</td>
<td width="50%" valign="top"><img src="docs/features/jump.png" alt="A search field that suggests folders"><br><b>Quick jump</b><br>Press ⌘K and type part of a folder name or command</td>
</tr>
</table>

There are also tabs, columns, tags, Zip, a shelf for collecting files, and new files by right-click.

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
