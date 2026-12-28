# Dazzle screenshots

Each composed set has eight scenes in English and Japanese. Watch keeps three native captures per language. The mobile images fill the canvas edge to edge. The composer adds no text or device frame.

iPhone uses 1242 × 2688 pixels. To export at the original 1206 × 2622 resolution, run `./compose.swift "iPhone 6.3"`. iPad uses 2064 × 2752 pixels. Mac uses a native window and any attached sheet, centered on a 2880 × 1800 gradient in the app’s accent color.

Run these commands from this directory. The list shows the device, shot ID and both scene names in display order. The names are for review only.

```sh
./compose.swift --list
./compose.swift --check
```

Choose a free iPhone Pro simulator with T3 device_list and device_open. Set UDID to its identifier and AGENT_DEVICE to the exact command returned by device_open. The host XCTest suite uses that session to stage the native app, wait for localized controls and capture each display at full resolution. The Debug copy has its own bundle identifier and local fixtures.

```sh
export UDID="<simulator identifier>"
export AGENT_DEVICE="<absolute path from device_open>"
DEVICE=iPhone ./capture.sh en ja
./compose.swift iPhone
./compose.swift --verify iPhone
```

For iPad, use a portrait 13-inch iPad Pro. Export the matching UDID and AGENT_DEVICE again.

```sh
DEVICE=iPad SKIP_BUILD=1 ./capture.sh en ja
./compose.swift iPad
./compose.swift --verify iPad
```

Use SCREENSHOT_ROOT to direct raw captures and exports to a separate directory. Without it, Raw and the device folders here are used. Keep the same root for capture, composition and verification. Set ONLY to a comma-separated list of IDs for retakes. Use SKIP_BUILD=1 only with a current build. DERIVED_DATA must be outside the project.

The Swift verifier checks scene counts, matching IDs in both languages, distinct captures, canvas size and RGB opacity. It recomposes each export and compares the pixels. Inspect the native UI in both languages for legibility, missing content, open alerts and cropping. The older images in `Archive` are excluded.

## Mac windows

Build on the host. Use the shared Parallels VM named macOS for the running app, with the desktop signed in and available. The capture script waits for the VM lock, verifies the transferred app and helper, then launches a uniquely named Debug copy. It saves only the app's own windows and any required sheets. Set MAC_DERIVED_DATA to an absolute folder outside the checkout to customize the build location.

```sh
./capture-mac.sh en ja
./compose.swift Mac
./compose.swift --verify Mac
```

The document fixtures use uv in offline mode. Have python-pptx cached locally before capture.

## Existing commands

Use the commands above for capture and composition. The UI test target can also check an already staged screen. Set SCREENSHOT_EXPECTED in its test environment to a visible localized label or accessibility identifier. This check targets only the isolated bundle and skips when the variable is unset.

## Watch

Capture the native display on an idle 46 mm Apple Watch simulator. The Debug build has a separate Watch-only bundle ID. It uses local samples and needs no phone connection. The capture command leaves pairing and system settings alone.

Use a bound session when T3 offers a Watch. Set `UDID` and `AGENT_DEVICE` from `device_open` and run the following commands.

```sh
./capture-watch.sh en ja
./compose.swift --verify Watch
```

With explicit authorization for Watch capture through Xcode, set `UDID` to the identifier of a booted Watch and run these commands instead.

```sh
./capture-watch.sh --simctl en ja
./compose.swift --verify Watch
```

In this mode, host XCTest checks that the installed app is an isolated Watch build. It waits for two matching frames, then verifies the localized control or event name with local Vision text recognition before writing the image. The Watch clock is live. Review it along with the UI, especially across a minute change. Shut down only a simulator you booted after confirming it is idle.

Run `./prepare-watch.sh` to build without installing or launching. Set `SKIP_BUILD=1` to reuse that build. Each language has three unframed RGB PNGs in `Watch/en` or `Watch/ja`. The Watch labels in `--list` describe the scenes. The composer leaves the display as captured and verifies both languages when Watch files are present.

## Shot list

### iPhone

| ID | English | 日本語 |
| --- | --- | --- |
| `01-deck` | Create a presentation | スライドを作成 |
| `02-format` | Style every shape | 図形を思いどおりに |
| `03-chart` | Charts you can edit | グラフもそのまま編集 |
| `04-animations` | Bring slides to life | スライドに動きを |
| `05-notes` | Speaker notes | 発表者ノート |
| `06-theme` | Slide themes | スライドのテーマ |
| `07-comments` | Comments | コメント |
| `08-export` | Export slides | スライドを書き出す |

### iPad

| ID | English | 日本語 |
| --- | --- | --- |
| `01-deck` | Create a presentation | スライドを作成 |
| `02-chart` | Charts you can edit | グラフもそのまま編集 |
| `03-format` | Style every shape | 図形を思いどおりに |
| `04-animations` | Bring slides to life | スライドに動きを |
| `05-notes` | Notes for every slide | スライドごとにメモ |
| `06-theme` | Slide themes | スライドのテーマ |
| `07-comments` | Comments | コメント |
| `08-export` | Export slides | スライドを書き出す |

### Mac

| ID | English | 日本語 |
| --- | --- | --- |
| `01-deck` | Create a presentation | スライドを作成 |
| `02-format` | Style every shape | 図形を思いどおりに |
| `03-chart` | Charts you can edit | グラフもそのまま編集 |
| `04-animations` | Slide animations | スライドのアニメーション |
| `05-notes` | Speaker notes | 発表者ノート |
| `06-theme` | Slide design | スライドのデザイン |
| `07-comments` | Comments | コメント |
| `08-text` | Text formatting | テキストの書式 |

### Watch

| ID | English | 日本語 |
| --- | --- | --- |
| `01-remote` | Control the presentation | 手元でスライドを操作 |
| `02-chart` | Preview a chart | グラフを手元で確認 |
| `03-start` | Start from your wrist | 手元で発表を開始 |
