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

<img src="docs/pictures/features.png" width="100%" alt="The features of Cove: twelve shown in small windows, twelve more with an icon. The list below has the same as text.">

<details>
<summary>The same as text</summary>

- **Two panes:** Two folders side by side, each with its own path and view. Press ⌃⌘P.
- **Compare two folders:** With two panes open, press ⌃⌘K. Cove marks what is new, missing or different, and copies single files across. It always asks before it replaces something.
- **Compare two files:** Choose two and right-click. The differences stand beside each other, line by line.
- **Search inside files:** Finds the words in your files and shows the line. Opening a file goes right there. Switch it on in the bar above the files.
- **Kept searches:** Narrow a search down by kind, date and size, such as "larger than 1 GB", and keep it in the sidebar.
- **A path you can type:** Click beside the path, or press ⌘L. Tab completes names.
- **Cut and paste:** ⌘X and ⌘V move files, as in Windows.
- **Folder tree:** Unfold folders right in the sidebar.
- **Views that stay:** Photos as icons, documents as a list. Each folder remembers.
- **Folder sizes:** In the list, and as an overview of what takes up space.
- **Rename many files:** With a preview before anything changes.
- **Trash with Put Back:** See where each file was and send it back there.
- **History:** Everything you moved, renamed or deleted, each with its own undo.
- **Text and Markdown:** Read and edit them in Cove, with colors for code.
- **CSV tables:** Sort, search and edit them in Cove. Saving changes only the cells you edited.
- **Settings files:** JSON, JSON5, SNBT, TOML, INI, plist and `.config` files open as text, or as a tree you can fold and search. Switch values on and off, add, rename and delete entries, and read the comments beside them. Everything else in the file stays as it is.
- **Line numbers:** Code shows them beside the text, and the title bar tells the line you are in and how many there are.
- **SQLite databases:** Look at the tables, sort them and search them. Cove never changes the file.
- **Fonts:** See every style, try your own text, and install the font with one click.
- **Quick jump:** Press ⌘K and type part of a folder name or command.
- **Cloud drives (beta):** Connect them with rclone, encrypted ones too.
- **Photo library:** Apple Photos in the sidebar
- **Drive icons:** NVMe, SSD, USB and more
- **Free space:** All disks on one page
- **Shelf:** Collect files, move them once
- **Tags:** The same colors as Finder
- **Zip:** Pack, unpack or look inside
- **New files:** Text and Markdown, Word, Excel and PowerPoint if you like, and any file type you add
- **Copy queue:** Pause it, see the time left
- **AirDrop and network:** Computers near you
- **Tabs:** Many folders, one window
- **Terminal:** Opens in the same folder
- **Your look:** Light, dark, eight app icons

</details>

Cloud drives use the free tool [rclone](https://rclone.org), which Cove can download for you. They are in **beta**: they have not been tested much yet, so keep a copy of important files elsewhere.

## Ten languages

<img src="docs/pictures/languages.png" width="100%" alt="Ten folders with flags, named in each language: English, German, Spanish, French, Italian, Brazilian Portuguese, Russian, Japanese, Korean and Simplified Chinese">

Cove follows the language of your Mac. You can also choose one just for Cove in **System Settings › General › Language & Region › Applications**. If a translation sounds wrong, [tell me](https://github.com/MarkapToGo/Cove/issues/new?template=3-translation.yml).

## Install

<a href="https://github.com/MarkapToGo/Cove/releases/latest/download/Cove.dmg"><img src="docs/pictures/install.png" width="100%" alt="Three steps: download Cove.dmg, drag Cove into Applications, allow it once"></a>

<div align="center">

[**Download Cove.dmg**](https://github.com/MarkapToGo/Cove/releases/latest/download/Cove.dmg)<br>
<sub>macOS 26 or later, Apple silicon and Intel. So far only tested on macOS 27 with Apple silicon.</sub>

</div>

<details>
<summary>Step by step</summary>

1. Download [Cove.dmg](https://github.com/MarkapToGo/Cove/releases/latest/download/Cove.dmg) and open it.
2. Drag Cove into Applications and open it there.
3. macOS says it can't check Cove. Click **Done**.
4. Open **System Settings › Privacy & Security**, scroll down and click **Open Anyway**.

</details>

> [!NOTE]
> The third step is needed once, because Cove isn't registered with Apple's paid developer program. If you'd rather not trust a finished download, [build it yourself](#build-it-yourself).

**Updates come by themselves.** Cove looks once a day, loads a new version in the background and uses it the next time you open it. Every update has to carry the project's own signature, otherwise Cove refuses it. You can switch updates off in the settings.

## How Cove treats your files

<img src="docs/pictures/files.png" width="100%" alt="Four rules for how Cove treats your files. The list below has the same as text.">

<details>
<summary>The same as text</summary>

- **Deleting means the Trash:** Only cloud drives have none. There Cove warns you every time.
- **Cove asks before replacing:** And what you replace goes to the Trash first.
- **No half copies:** A copy gets its final name only once it is complete.
- **Undo never overwrites:** Whatever is in that place now stays there.

</details>

## Build it yourself

You only need Apple's command line tools with Swift 6.2 or later. If they are missing, `xcode-select --install` gets them.

```bash
git clone https://github.com/MarkapToGo/Cove.git
cd Cove
./scripts/build-app.sh
open build/Cove.app
```

<details>
<summary>More for developers</summary>

| Command | What it does |
|:--|:--|
| `./scripts/test.sh` | Runs the tests |
| `./scripts/make-dmg.sh` | Packs the installer |
| `./scripts/strings.py` | Checks that every text is translated |
| `./scripts/pictures.sh` | Draws the pictures on this page |

A tag such as `v0.2.0` makes GitHub build, test, sign and publish a release. All installed copies then update themselves.

</details>

---

<sub>Cove isn't connected to Apple or to any of the cloud services. Their names and logos belong to their owners.</sub>
