<h1 align="center">ScreenMoor</h1>

<p align="center">Control your Huawei phone from your Mac and bring original photos and videos into Apple Photos.</p>

<p align="center">
  <a href="#mirror"><img src="docs/media/nav-mirror-en.svg" alt="Mirror"></a>
  <a href="#photos"><img src="docs/media/nav-photos-en.svg" alt="Photos"></a>
  <a href="#files"><img src="docs/media/nav-files-en.svg" alt="Files"></a>
  <a href="README.md"><img src="docs/media/nav-lang-en.svg" alt="简体中文"></a>
</p>

![A HarmonyOS phone connects over USB, mirrors in portrait and landscape, and imports originals into Apple Photos.](docs/media/screenmoor-en.gif)

<p align="center"><sub>Built on uniscrcpy by taxiao213<br>12-second overview · Sample phone screen and data. The demos use English labels. The app currently uses Chinese.</sub></p>

## Getting started

`Huawei HarmonyOS`　`USB data cable`　`Apple Silicon`　`macOS 27`

**Available as source only.** You’ll need to supply the Huawei components separately. We developed ScreenMoor on a Pura X. Other models still need testing.

<a href="AGENTS.md#setup"><img src="docs/media/nav-setup-en.svg" alt="Setup guide"></a>

Once installed, open ScreenMoor, enable USB debugging on the phone and connect the cable. Unlock your phone, authorize this Mac and return to the home screen. When you see that screen on your Mac, you’re ready.

Choose Overview in the sidebar to check the battery, available storage and memory, active display, model and software version. The view updates about every 30 seconds while open. Hover over Overview and click Refresh for an immediate update. Fields the phone does not report stay hidden. Choose Screen mirror to control the mirror window.

In Overview, click OS version seven times in quick succession to enable ScreenMoor developer mode and see more system, hardware, display and battery details. Click Exit developer mode at the top right to return to the standard view. Your Mac remembers the choice. Your phone settings stay unchanged.

![Connect over USB, unlock your phone and allow debugging to see its screen on your Mac.](docs/media/demo-start-en.gif)

<details>
<summary>See the workspace in light and dark mode</summary>

<p align="center">
  <img width="49%" src="docs/media/workspace-en.png" alt="Connection status in the light workspace">
  <img width="49%" src="docs/media/workspace-dark-en.png" alt="Refresh the phone gallery in the dark workspace">
</p>

</details>

<a name="mirror"></a>

## Mirror · Type with your Mac keyboard

With ScreenMoor running, plug in your unlocked, authorized phone to start mirroring automatically. Click to open an app, scroll through a page or type on your Mac keyboard. The bottom bar has controls for screenshots, rotation and going back. Your phone keeps its usual sleep timer.

<kbd>⌘ 4</kbd> Screen mirror　　<kbd>⌘ P</kbd> Open mirror　　<kbd>⌘ .</kbd> Stop mirroring

![Click a text field, type “See you Saturday!” on the Mac and open the controls in landscape.](docs/media/demo-mirror-en.gif)

<a name="photos"></a>

## Photos · Pick a few or import in bulk

**Need a few originals?** In the phone gallery, click to select, ⌘-click to add individual items or ⇧-click for a range. Choose Save originals to copy them to your Mac without setting up Apple Photos. Double-click a photo or press Space to preview it. Use the arrow keys to browse and Esc to return.

**Want new photos to appear automatically?** Set up your library and grant full Photos access. ScreenMoor checks for new photos and videos when you connect and about every five minutes after that. Look for the originals in the “华为手机” (Huawei phone) album.

Hover over Phone gallery in the sidebar and click the refresh button on the right to reload the gallery and check for new photos and videos to import. Hold the pointer over the button to see the latest result and when ScreenMoor last checked.

<kbd>⌘ 2</kbd> Phone gallery　　<kbd>⌘ R</kbd> Import or pause

![Select an original to save on your Mac, or let ScreenMoor import new items into Apple Photos.](docs/media/demo-photos-en.gif)

<a name="files"></a>

## Files · Take a document with you

Drag a PDF from Finder into Phone files. Drop it on a folder or in the empty space to copy it to the current folder. To copy files back, select them and drag them to Finder. Both sides keep the originals and existing files stay intact.

Double-click a folder to open it. Click the path at the bottom to go back up. To reload the current folder, hover over Phone files in the sidebar and click the refresh button on the right. Select a file and press Space for Quick Look. Save files over 64 MB to your Mac first.

<kbd>⌘ 3</kbd> Phone files　　<kbd>⌘ [</kbd> Back　　<kbd>⌘ ]</kbd> Forward　　<kbd>⌘ ↑</kbd> Parent folder　　<kbd>⌘ F</kbd> Search this folder

![Send Trip.pdf to the phone, select it in Phone files, then save a copy on your Mac.](docs/media/demo-files-en.gif)

## Common questions

![The first import adds three photos and one video. After reconnecting, all four are recognized and none are added.](docs/media/demo-faq-en.gif)

<details>
<summary><strong>Do I need to open ScreenMoor every time?</strong></summary>

If ScreenMoor is running, just plug in your phone. To have it open even after you quit, enable the optional login watcher in the setup guide. Automatic mirroring waits if the phone is locked, WeChat is open in the foreground or the active app is unknown. Unlock the phone and return to the home screen.

</details>

<details>
<summary><strong>Will I get duplicates? What if I delete a photo?</strong></summary>

ScreenMoor compares file contents and leaves existing photos in their original albums. Imports run from phone to Mac. ScreenMoor never copies a deletion to the other device. It remembers previous imports, so a photo you remove from your Mac might not come back automatically.

</details>

<details>
<summary><strong>Which photos can I import? What about iCloud?</strong></summary>

ScreenMoor imports accessible originals stored on the phone. Cloud-only items, hidden media and private app files may be unavailable. Once originals enter your Mac’s System Photo Library, your existing iCloud Photos settings apply.

</details>

## Thanks to taxiao213

Thanks to **taxiao213 (他晓)** for open-sourcing **uniscrcpy**, which made HarmonyOS mirroring and control possible. ScreenMoor adds automatic mirroring over USB, a gallery browser, Apple Photos imports and two-way file transfers.

ScreenMoor is independently maintained and has no official affiliation with Huawei, Apple or the upstream author.

![Open More in the mirror window and choose About ScreenMoor to see the credit to uniscrcpy.](docs/media/demo-credits-en.gif)

<a href="https://github.com/taxiao213/uniscrcpy/tree/850da232bde10332403071f3490d6f0f25acb160"><img src="docs/media/nav-source.svg" alt="Upstream project taxiao213/uniscrcpy"></a>
<a href="LICENSE"><img src="docs/media/nav-license.svg" alt="Apache 2.0 license"></a>
<a href="THIRD-PARTY-NOTICES.md"><img src="docs/media/nav-notices-en.svg" alt="Third-party notices"></a>
