# GPU Monitor

One web page (`index.html`) shown three ways:

| Target | Where | Real system stats |
|---|---|---|
| Website | GitHub Pages, repo root | Only what the browser exposes |
| Mac, iPhone, iPad app | `apple/` (Xcode) | CPU, memory, battery, thermal, disk, network |
| Mac app (optional) | `main.js`, `preload.js` (Electron) | Same as above, Mac only |

## Xcode (recommended)
    brew install xcodegen
    cd apple && xcodegen generate
    open GPUMonitor.xcodeproj

In Xcode choose the GPUMonitor target, Signing & Capabilities, pick your Team, then Run on My Mac, an iPhone or an iPad.
The `.xcodeproj` is generated, so it is not committed. Edit `apple/project.yml` instead.

## Website
Settings, Pages, deploy from branch `main`, folder `/ (root)`.

## Continuous build
`.github/workflows/build.yml` builds the Mac and iOS targets on every push.
