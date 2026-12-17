<p align="center">
  <img src="Corral/Assets.xcassets/AppIcon.appiconset/icon_256x256.png" width="96" alt="">
</p>

<h1 align="center">FinderOne</h1>

<p align="center">
  <strong>Keep your Finder folders together in one tabbed window.</strong><br>
  Open folders in separate windows as usual. FinderOne gathers them into tabs<br>
  and keeps the folder you were using selected.
</p>

<p align="center">
  <a href="https://github.com/mohnya-org/FinderOne/releases/latest"><strong>Download for macOS</strong></a>
  &nbsp;·&nbsp; macOS 14 or later &nbsp;·&nbsp; MIT
</p>

## From windows to tabs

Say you have **Downloads** and **Projects** open in separate Finder windows. With **Auto Merge** on, FinderOne brings them together as two tabs. If you were looking at Projects, you stay on the Projects tab. If you’re working in another app, the merge waits until you return to Finder.

<table>
  <tr>
    <td valign="top">
      <img src="docs/screenshots/menu-bar.png" width="300" alt="FinderOne menu bar panel in dark mode with Auto Merge enabled, a Merge Now button and recent activity">
    </td>
    <td valign="top">
      <h3>In the menu bar</h3>
      <p><strong>Auto Merge</strong><br>Leave it on to collect new windows as you work. Pause it when you want two folders side by side.</p>
      <p><strong>Merge Now</strong><br>Gather open Finder windows on demand, even with Auto Merge paused.</p>
      <p><strong>Launch at Login</strong><br>Have FinderOne ready the next time you sign in.</p>
      <p><strong>Activity</strong><br>See what FinderOne detected. The copy button includes the full retained log, even entries shortened in the panel.</p>
    </td>
  </tr>
</table>

## Get started

1. Install FinderOne from the [latest release](https://github.com/mohnya-org/FinderOne/releases/latest) and click its menu bar icon.
2. Choose **Open System Settings** and enable FinderOne under **Privacy & Security → Accessibility** so it can monitor Finder windows.
3. Open two Finder windows. On the first merge, approve the macOS **Automation** prompt so FinderOne can ask Finder to merge them.

Official builds include **Automatically check for updates** and **Check for Updates…** in the panel. If your version predates the updater, install the latest release once to enable it.

## How merging works

FinderOne listens for Finder window creation through the Accessibility API and also checks periodically for missed changes. When Finder is frontmost, it requests **Merge All Windows** as soon as a new window is detected. After the merge, it selects the folder from the new window. If Finder temporarily disables the command or multiple windows remain, FinderOne retries after a short cooldown. This behavior depends on the commands and window information exposed by Finder.

New folders join the existing Finder window with the most tabs. For equal tab counts, FinderOne prefers a window with a toolbar so a DMG installer won’t hide the usual Finder controls. FinderOne keeps that window in its current display mode, including regular and full-screen windows. When it transfers a folder by opening a new tab, the tab starts with its own navigation history.

## Development

Build the Xcode project locally with Xcode 15 or later.

```sh
git clone https://github.com/mohnya-org/FinderOne.git
cd FinderOne
make build
make run
```

The release-style build writes to `dist/FinderOne.app`. Use `make debug-build` for a debug build or `make clean-build` for a clean release build. Local builds skip Developer ID signing and notarization. Automatic updates require an update feed. For distribution instructions, see [Releasing FinderOne](docs/releasing.md).

<details>
<summary>Refresh the menu bar screenshot</summary>

With FinderOne running, execute the following from the repository root.

```sh
swift scripts/capture-screenshot.swift
```

The script opens the menu panel and captures its window to `docs/screenshots/menu-bar.png`. The terminal needs Accessibility and Screen Recording permissions for this capture. The Activity section shows the running app’s recent logs.

</details>

Issues and pull requests are welcome.
