<h1 align="center">ScreenMoor</h1>

<p align="center">
  <strong>Your Huawei phone on your Mac.</strong><br>
  <a href="#mirror">Mirror</a> · <a href="#photos">Import originals</a> · <a href="#files">Transfer files</a>
</p>

<p align="center">
  <a href="#start"><img src="docs/media/nav-setup-en.svg" alt="Setup guide"></a>
  <a href="README.md"><img src="docs/media/nav-lang-en.svg" alt="简体中文"></a>
</p>

![A 12-second tour of ScreenMoor. Mirror a Huawei phone in portrait and landscape, then import originals into Apple Photos.](docs/media/screenmoor-en.gif)

<p align="center"><sub>HarmonyOS · USB · Apple Silicon · macOS 27<br>Sample screens and data with English labels.<br>The app currently uses Chinese.</sub></p>

<a name="mirror"></a>

## Reply on your Mac

A friend texts about weekend plans while you’re writing a report. Click the mirrored phone window, **type your reply on your Mac keyboard** and switch straight back to your document.

![Type “See you Saturday!” in the mirror window, rotate to landscape and open the controls.](docs/media/demo-mirror-en.gif)

<details>
<summary>Automatic mirroring, screenshots and shortcuts</summary>

With ScreenMoor running, connect your authorised phone, unlock it and return to the home screen. Mirroring starts automatically. Click and scroll with your mouse. Use the bottom bar to take a screenshot, rotate the view or go back. Your phone keeps its usual sleep timer.

<kbd>⌘ 4</kbd> Screen mirror　 <kbd>⌘ P</kbd> Open mirror　 <kbd>⌘ .</kbd> Stop mirroring

</details>

<a name="photos"></a>

## See new shots in Photos

Back from a weekend away? Plug in your phone and find your new photos and videos in the **“华为手机” (Huawei phone) album** in Apple Photos.

Once you [set up automatic imports](AGENTS.md#photos) and grant full Photos access, ScreenMoor checks on connection and about every five minutes after that. It compares file contents to avoid duplicates and never copies deletions between devices.

**Just need a few shots?** Select them in Phone gallery and choose Save originals. You can save them straight to your Mac without setting up Apple Photos.

![Save one original from the phone gallery or find newly imported photos and videos in Apple Photos.](docs/media/demo-photos-en.gif)

<details>
<summary>Preview photos, select several and check progress</summary>

⌘-click to pick individual items or ⇧-click to select a range. Double-click or press Space for a larger preview. Browse with the arrow keys and press Esc to return.

Hover over Phone gallery in the sidebar and click Refresh to reload the gallery and check for new items. Rest the pointer on the button to see when ScreenMoor last checked and what it found.

<kbd>⌘ 2</kbd> Phone gallery　 <kbd>⌘ R</kbd> Check now or pause imports

</details>

<a name="files"></a>

## Take a PDF with you

Drag a PDF from Finder into Phone files. Drop it on a folder or in the empty space to copy it to the current folder. To copy a file back, drag it to Finder. **Originals stay put and no files are overwritten.**

![Send Trip.pdf to the phone, select it in Phone files and save a copy on your Mac.](docs/media/demo-files-en.gif)

<details>
<summary>Find files, preview them and browse folders</summary>

Double-click to open a folder or click the path at the bottom to go back up. Hover over Phone files in the sidebar and click Refresh to reload the current folder. Select a file and press Space for Quick Look. Save files over 64 MB to your Mac first.

<kbd>⌘ 3</kbd> Phone files　 <kbd>⌘ F</kbd> Search this folder<br>
<kbd>⌘ [</kbd> Back　 <kbd>⌘ ]</kbd> Forward　 <kbd>⌘ ↑</kbd> Parent folder

</details>

<a name="start"></a>

## Connect for the first time

**Available as source only.** You’ll need an Apple Silicon Mac running macOS 27, a Huawei phone running HarmonyOS and a USB data cable. We developed ScreenMoor on a Pura X. Other models still need testing.

1. **Install ScreenMoor.** Follow the [build guide](AGENTS.md#setup) and supply the [Huawei components](AGENTS.md#components) separately.
2. **Connect your phone.** Open ScreenMoor and enable USB debugging on your phone. Plug it in, unlock it and authorise this Mac.
3. **Try mirroring.** Return to the phone’s home screen. When it appears on your Mac, open an app and scroll with your mouse.

To import photos automatically, [set up your System Photo Library](AGENTS.md#photos). You can skip this step for mirroring and file transfers.

<details>
<summary>Watch the first connection</summary>

![Enable USB debugging, connect and authorise the Mac, then see your phone’s home screen.](docs/media/demo-start-en.gif)

</details>

<details>
<summary>Device overview and the workspace in light and dark modes</summary>

Choose Overview in the sidebar to check the battery, available storage and memory, active display, model and software version. The view updates about every 30 seconds while open. Hover over Overview and click Refresh for an immediate update. Fields the phone does not report stay hidden.

<p align="center">
  <img width="49%" src="docs/media/workspace-en.png" alt="Connection status in the light workspace">
  <img width="49%" src="docs/media/workspace-dark-en.png" alt="Phone gallery in the dark workspace">
</p>

Click OS version seven times in quick succession to enable ScreenMoor developer mode and see more system, hardware, display and battery details. Click Exit developer mode at the top right to return. Your Mac remembers the choice. Your phone settings stay unchanged.

</details>

## Common questions

<details>
<summary><strong>Why didn’t the mirror open when I plugged in?</strong></summary>

Check that ScreenMoor is running and your phone is unlocked and authorised. Mirroring waits if the phone is locked, WeChat is in the foreground or the active app is unknown. Return to the phone’s home screen and try again. If you closed the mirror manually, press <kbd>⌘ P</kbd> to reopen it.

To launch ScreenMoor on connection even after you quit, [enable the login watcher](AGENTS.md#watcher).

</details>

<details>
<summary><strong>Will I get duplicates? Will deleted photos come back?</strong></summary>

Existing photos stay in their original albums. Here the first import adds three photos and one video. Connecting the same phone again adds nothing.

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
