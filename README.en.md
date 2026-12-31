<h1><a href="README.md"><img align="right" src="docs/media/nav-lang-en.svg" alt="中文"></a><img align="absmiddle" width="36" src="docs/media/screenmoor-icon.png" alt=""> ScreenMoor</h1>

**Connect your Huawei phone to your Mac with one USB cable**

<p>
  <a href="#mirror"><img align="absmiddle" src="docs/media/nav-mirror-en.svg" alt="Mirror"></a> Control your phone with your Mac keyboard and mouse<br>
  <a href="#photos"><img align="absmiddle" src="docs/media/nav-photos-en.svg" alt="Import"></a> Import original photos and videos into Apple Photos<br>
  <a href="#files"><img align="absmiddle" src="docs/media/nav-files-en.svg" alt="Transfer"></a> Drag files between Finder and your phone
</p>

![A 12-second tour of ScreenMoor. Mirror a Huawei phone in portrait and landscape, then import originals into Apple Photos.](docs/media/screenmoor-en.gif)

<p>
  <a href="#start"><img align="right" src="docs/media/nav-setup-en.svg" alt="Setup guide"></a>
  <sub>12-second demo · Sample screens and data</sub>
</p>

ScreenMoor is [available as source only](#start). You’ll need an Apple Silicon Mac running macOS 27 and a HarmonyOS phone with HDC support. Switch between English and Simplified Chinese at the bottom of the sidebar. [See Help in action](#help)

<a name="mirror"></a>

## Control your phone

**Plug in over USB and your phone’s screen appears on your Mac.** Open apps and scroll with your mouse. Click a text field and type on your Mac keyboard.

Continuous mirroring supports live dragging and keyboard input. If the phone rejects the ScreenMoor extension, you can include the [Huawei mirror SDK](AGENTS.md#components) in a local build. No phone app is required.

**Compatibility mode** applies when continuous mirroring is unavailable. The picture may update only once a second. Drags take effect on release and rotation changes only the Mac view. Each frame briefly occupies a temporary file on the phone. ScreenMoor removes it before transfer and keeps it out of the gallery. Stop mirroring before opening sensitive content.

![Type “See you Saturday!” in the mirror window, rotate to landscape and open the controls.](docs/media/demo-mirror-en.gif)

<details>
<summary>Automatic mirroring and keyboard shortcuts</summary>

Automatic mirroring starts when ScreenMoor is running and your authorised phone is unlocked on the home screen. The window normally shows just the phone picture. Hover over the top edge to reveal the title and window buttons above the window. Hover over the bottom edge to see the connection status and frame rate below it. Your phone keeps its usual sleep timer.

The toolbar starts on the right. Hover over its edge to reveal it outside the window. Drag the three dots to dock it at another edge. The tools stack vertically on the sides and horizontally above or below the picture. They hide about 0.4 seconds after the pointer leaves. Choose More to take a screenshot or rotate the view.

Drag the title bar or hold ⌥ and drag the picture to move the window. Red stops mirroring, yellow minimises the window and green toggles full screen. Drag an edge to resize the window. Press ⌘M to minimise or ⌘W to stop mirroring.

Swipe horizontally with two fingers to turn pages or vertically to scroll. Each gesture follows its dominant direction. Keep both fingers on the trackpad to pause, then continue or slide back to fine-tune the position. Lift either finger to end the drag.

A ring marks a long press. Pinch to zoom the Mac view, Shift-drag to pan and press ⌘0 to reset. Zoom in the phone app stays unchanged.

Portrait and landscape remember their own window position, size and toolbar edge. Choose mini mode in More and drag it near a screen edge to snap it into place. Hover and click Restore or double-click the mini window. Unlock the phone to resume in the same window. Copy, save or drag a screenshot from the corner thumbnail. Wait for the copy confirmation before pasting.

Closing the workspace leaves mirroring and transfers running. Press ⌘Q to quit. While mirroring, choose the dark **ScreenMoor Mirror** icon in the Dock or with ⌘Tab to bring the mirror forward, even when minimised. Choose the light **ScreenMoor** icon to return to the workspace.

Drag files or folders onto the mirror to send them to Download. For an image-only selection, release over the downloads area or the ScreenMoor album. Resolve a name conflict once in either the mirror or the workspace.

<kbd>⌘ 4</kbd> Screen mirror　 <kbd>⌘ P</kbd> Open mirror　 <kbd>⌘ .</kbd> Stop mirroring

</details>

<a name="photos"></a>

## Import originals

[Set up automatic imports](AGENTS.md#photos) once. Each time you connect, new photos and videos go into the **“华为手机” (Huawei phone) album** in Apple Photos. ScreenMoor compares file contents to avoid duplicates. Deleting a photo on one device leaves the other copy intact.

Click the gear beside Apple Photos in Overview or Phone gallery. Choose the System Photo Library and grant full access. Confirm its location in Photos settings. The path checks drive availability only. PhotoKit always writes to the System Photo Library.

**Only need a few?** Select them in Phone gallery and click Save to Mac to put them in Downloads/ScreenMoor. Click the adjacent arrow to choose another folder. Both options work without Apple Photos access.

![Save one original from the phone gallery or find newly imported photos and videos in Apple Photos.](docs/media/demo-photos-en.gif)

<details>
<summary>Preview photos, select several and check progress</summary>

Drag from empty space to draw a selection, ⌘-click individual items or ⇧-click a range. Selections survive album and filter changes so you can export them together. Double-click or press Space to preview. Browse with the arrow keys, double-click or pinch to zoom, and drag to pan. Esc returns to the last image you viewed with your selection intact.

Click the calendar to jump to a month. The date appears as you scroll. Hold Space for a quick look and release to return. In preview, press S to select or deselect each item as you browse, then save the selection together.

Use Send to Phone to add images from your Mac to a phone album. Sync to Photos checks every phone album for new originals regardless of your selection. View the result, pause or resume in Overview or Phone gallery. Automatic imports require full Photos access. ScreenMoor checks about every five minutes while connected.

<kbd>⌘ 2</kbd> Phone gallery　 <kbd>⌘ R</kbd> Refresh the current workspace page　 <kbd>⇧ ⌘ R</kbd> Sync or pause

</details>

<a name="files"></a>

## Transfer files

With nothing selected, click Send to phone to choose files on your Mac. Select phone files and the button changes to Save to Mac. Keep browsing and add more uploads, downloads or gallery exports while a batch runs. Open the queue above the sidebar to reorder or remove waiting batches and retry failed items from recent transfers. Click a completed filename to reveal it in Finder or open the destination folder or album on your phone.

Stop current interrupts one item and continues with the next. Cancel remaining lets the current item finish and skips the rest of that batch. Check the phone for partial files before retrying. On a name conflict, choose Skip, Keep Both or Save As. The first two choices can apply to the remaining conflicts in the batch.

With the app still running, reconnect the same phone within an hour to restore your place and selections that still exist. The queue waits for you to click Resume.

Resuming skips completed items and restarts unfinished ones. Check the contents of any partially copied folder before resolving a name conflict.

Drag a file or folder from Finder into Phone files. Drop it on a folder or in the empty space. Folder copies skip entries whose names start with a dot. To copy items back, select a file or folder and drag it to Finder. Both sides keep the originals and existing files stay intact. Drag images into Phone gallery to add them to the selected album. If you select All albums, they go into the ScreenMoor album.

Hover over a folder during a drag to open it. Cancel the drag to return to your starting point. Drag phone folders to the sidebar to pin them, drag favorites to reorder them, or right-click to change their display names. Removing or renaming a favorite leaves the phone folder unchanged.

![Send Trip.pdf to the phone, select it in Phone files and save a copy on your Mac.](docs/media/demo-files-en.gif)

<details>
<summary>Find files, preview them and browse folders</summary>

Right-click a file or folder for available actions. Double-click a folder to enter it or click the path at the bottom to go back up. Double-click a file for Quick Look without saving it to Downloads. To edit a PDF or other common document, right-click and choose Save to Downloads and Open. The copy stays in Downloads/ScreenMoor. Hover over Phone files in the sidebar and click Refresh to reload the current folder. You can also press Space to preview the selected file. Swipe horizontally with two fingers to go back or forward. In Quick Look use ↑ and ↓ to browse supported files.

In Phone files, stream compatible MP4, MOV and M4V videos over USB. Drag the playhead to jump ahead without downloading the entire video. Keep the phone connected during playback. For formats that require a complete local copy, save files over 64 MB to your Mac first.

To copy to your Mac, press ⌘C and wait for the confirmation at the bottom of the window. Open the destination folder in Finder and press ⌘V.

In Phone files, press Return to rename an item or ⇧⌘N to create a folder. Drag one or more items onto a folder to move them. Press ⌘C, open another folder on the phone, then press ⌘V to copy or ⌥⌘V to move. You can also move items with ⌘X and ⌘V. A name conflict stops the operation. Correct a rename error in place. If Undo appears after a move or rename, click it or press ⌘Z within 20 seconds. This works for verifiable files and empty folders. Undo stops if the item changes or its original path is occupied.

Press ⌘⌫ to delete selected files. **Confirming deletes them permanently from the phone and bypasses the Bin.** Folders cannot be deleted.

<kbd>⌘ 3</kbd> Phone files　 <kbd>⌘ F</kbd> Search this folder<br>
<kbd>⌘ [</kbd> Back　 <kbd>⌘ ]</kbd> Forward　 <kbd>⌘ ↑</kbd> Parent folder

</details>

<a name="start"></a>

## Build from source

[Contributing and offline checks](CONTRIBUTING.md)

Connect one HDC-compatible Huawei HarmonyOS phone with a USB data cable. ScreenMoor uses the active display on conventional phones, book-style and flip phones, wide foldables and tri-folds. No model selection is needed. Let the picture settle after folding, unfolding or rotating. Cover screen mirroring depends on the phone’s software.

We have tested a Huawei Pura X on hardware. Tests for other form factors use simulated display sizes and transitions. Individual models still need hardware testing.

1. **Install ScreenMoor.** Follow the [build guide](AGENTS.md#setup) and supply the [Huawei components](AGENTS.md#components) separately.
2. **Connect your phone.** Open ScreenMoor and enable USB debugging on your phone. Plug it in, unlock it, authorise this Mac and choose **File transfer** in the phone’s USB options. If you chose another mode, unplug and reconnect the cable, then select File transfer. You can now mirror the screen and browse files at the same time without reconnecting.
3. **Try mirroring.** Return to the phone’s home screen. When it appears on your Mac, open an app and scroll with your mouse.

To import photos automatically, [set up your System Photo Library](AGENTS.md#photos). You can skip this step for mirroring and file transfers.

<details>
<summary>Watch the first connection</summary>

![Enable USB debugging, connect and authorise the Mac, then see your phone’s home screen.](docs/media/demo-start-en.gif)

</details>

<details>
<summary>Device overview and the workspace in light and dark modes</summary>

Open Overview to start or return to mirroring, check photo imports and see the battery level, storage used and available memory. Expand **Device and system details** for the model, OS version and display. Overview updates about every 30 seconds while open. Hover over its sidebar entry and click Refresh to update it immediately.

<p align="center">
  <img width="49%" src="docs/media/workspace-en.png" alt="Connection status in the light workspace">
  <img width="49%" src="docs/media/workspace-dark-en.png" alt="Phone gallery in the dark workspace">
</p>

Click OS version seven times in quick succession to enable ScreenMoor developer mode and see more system, hardware, display and battery details. Click Exit developer mode in the sidebar to return. Your Mac remembers the choice. Your phone settings stay unchanged.

</details>

<a name="help"></a>

## Animated help

Choose **Help** in the sidebar or press <kbd>⇧ ⌘ /</kbd> for a walkthrough of the current feature. Select a question or a dot to pause on a step. Click ▶ to resume.

![Sample walkthrough in Phone gallery. Pause on a kitten photo, then resume to see how to save originals.](docs/media/demo-help-en.gif)

<details>
<summary><strong>Why didn’t the mirror open when I plugged in?</strong></summary>

Check that ScreenMoor is running and your phone is unlocked and authorised. Mirroring waits if your phone is locked, ScreenMoor detects a protected screen or it cannot verify the active window. If you see “Protected screen” while mirroring, switch screens on your phone to resume. If you closed the mirror manually, press <kbd>⌘ P</kbd> to reopen it.

To launch ScreenMoor on connection even after you quit, [enable the login watcher](AGENTS.md#watcher) once. It updates with the app.

</details>

<details>
<summary><strong>Will I get duplicates? Will deleted photos come back?</strong></summary>

ScreenMoor skips matching originals and leaves existing photos in their albums. In this example, three photos and a video are imported the first time. Connecting the same phone again adds nothing.

![On reconnection, ScreenMoor recognises all four items and adds none.](docs/media/demo-faq-en.gif)

ScreenMoor keeps import records, so a photo you delete from your Mac may not return automatically. You can still save the original manually if it’s on your phone.

</details>

<details>
<summary><strong>Which photos can I import? What about iCloud?</strong></summary>

ScreenMoor reads accessible originals stored on the phone. Cloud-only items, hidden media and private app files may be unavailable. Once originals enter your Mac’s System Photo Library, your existing iCloud Photos settings apply.

</details>

## Credits and licence

Thanks to **taxiao213 (他晓)** for open-sourcing [uniscrcpy](https://github.com/taxiao213/uniscrcpy/tree/850da232bde10332403071f3490d6f0f25acb160), which made HarmonyOS mirroring and control possible. ScreenMoor adds automatic mirroring over USB, a gallery browser, Apple Photos imports and two-way file transfers.

ScreenMoor is independently maintained and has no official affiliation with Huawei, Apple or the upstream author.

<details>
<summary>See the upstream project in the app</summary>

![Open More in the mirror window and choose About ScreenMoor to see the credit to uniscrcpy.](docs/media/demo-credits-en.gif)

</details>

[Apache 2.0 licence](LICENSE) · [Third-party notices](THIRD-PARTY-NOTICES.md) · [Local MCP tools](AGENTS.md#mcp)
