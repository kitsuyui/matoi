# Matoi

A small, sandboxed macOS app for finding app updates. Matoi is an independent
fork of [Patched 0.6.7](https://github.com/birdseeed/patched/tree/v0.6.7).
It compares versions and lets you open the installed app or the Mac App Store
to finish the update yourself.

## Build from source

Use a Mac with Xcode, the macOS SDK and Swift 6. The deployment target is
macOS 13. The script builds for the CPU of the current Mac. Review the source
and check out the revision you trust before building.

```sh
git clone https://github.com/kitsuyui/matoi.git
cd matoi
git rev-parse HEAD
./Matoi/build.sh
open dist/Matoi.app
```

The [build script](Matoi/build.sh) uses an explicit list of Swift files and
Apple tools. It runs offline fixture checks, builds the native GUI, generates
the icon, checks the linked symbols and applies a local ad hoc signature with
the hardened runtime. There are no third-party package downloads. Move any
previous `dist/Matoi.app` aside before a rebuild. You can drag the new app
into your Applications folder.

The original Swift package, CLI, privileged helper, installer and packaging
scripts remain in the source tree for comparison with upstream. **Use
`./Matoi/build.sh` for this GUI.** The upstream targets build different
software. [Upstream documentation](UPSTREAM.md) describes those targets.

## Use

- The default is **Manual**. Launch to see a local inventory. Use **Check
  for updates** (⌘R) to scan again and fetch version information.
- In the window or menu bar, choose **On launch only** or a launch check
  followed by checks every 1, 6, 12 or 24 hours. Enabling a repeating
  schedule before the first check starts one immediately. Existing launch-only
  preferences are preserved. Choose **Manual** to disable automatic checks.
- A new interval starts when a check finishes or you press **Stop**.
  Matoi skips overlapping checks and never wakes the Mac. If a check
  was due during sleep, it runs once on resume. The menu shows the
  next expected check time. Quitting Matoi stops the schedule.
- **Menu bar count** is on by default. The number is the total in **Updates**
  after the last completed check, even while searching. An ellipsis means
  a check is in progress. A dash means no check has finished or no versions
  could be verified. Zero means no updates among the apps verified. Open
  the menu for the check time, unverified count and a manual refresh.
- Closing the window keeps the menu available. Reopening it does not trigger
  another check. Quit with ⌘Q or **Quit Matoi**. Turn off **Menu bar count**
  to quit on window close. Results are in memory only.
- Search with ⌘F. Updates appear first after a check. **Unverified** includes
  missing sources, failed lookups, uncertain matches and signature metadata
  problems. A version marked current only reflects the selected source.
- Click **Open** to start the installed app, then use its own updater. Store
  apps have an **App Store** button. Right-click a row to reveal it in Finder.
  No action opens a download URL supplied by a feed.

## Access and limits

The [entitlements](Matoi/Matoi.entitlements) enable App Sandbox, outbound
network connections and a read-only home-relative exception for
`~/Applications`. The last one is a macOS temporary exception entitlement,
not a time-limited user prompt. The scanner reads `/Applications` and
`~/Applications`, skips symlinks, limits directory depth and reads bounded
metadata for up to 512 apps. Hidden directories and background-only helpers
can be omitted. There is no requirement for administrator credentials, Full
Disk Access, Accessibility, Automation or a login item.

Matoi reads a local signed baseline and checks the
[public catalog](https://github.com/kitsuyui/matoi-catalog) on the first
network check, then when the last successful refresh is at least 24 hours
old. Manual mode makes no startup requests. Stopping checks or quitting
also stops catalog refreshes. Open **Scan & privacy** for the active serial,
rule count and expiration. A warning indicates fallback or missing rules.

The fixed raw GitHub endpoint serves a single file, capped at 128 KiB.
The [verifier](Sources/UpdateSources/MatoiCatalog.swift) checks the exact
bytes using a pinned Ed25519 key and a protocol-specific prefix, then
validates the schema, allowed sources, issue time and expiry. It rejects
a lower serial or different content with the same serial. Only authenticated
current rules can replace the last valid copy. The sandbox stores that copy
in Application Support and remembers its serial and digest in preferences.
Deleting both resets this history to the bundled floor. A signing-key change
requires a reviewed new build. The catalog cannot install software or
change the key. A compromised signer could still misdirect version checks
within the permitted sources or suppress checks.

If refreshing fails, Matoi retries during the next check. Valid rules can
still be used. Expired rules do not supply update information. Ordinary
App Store, app-declared Sparkle and Electron, and Homebrew checks remain
available independently. An App Store receipt always takes precedence.
Where a signed successor rule applies to an unlisted app, the App Store
button opens the separate listing. This is never counted as an update.

Apple can receive batches of App Store bundle IDs and a storefront code.
GitHub receives a common catalog request and may see queries for named
release repositories. Publisher feeds and redirects may expose which apps
are installed and all requests reveal a network address. Homebrew receives
a request for the full public Cask index, without app-specific queries.
The GUI checks locally against that index for up to six hours, then uses
conditional requests when an ETag is available. A stale index cannot certify
an app as current. Matoi has no analytics. Scheduled and manual checks use
the same sources.

The client limits response sizes and checks initial and redirected URL syntax
for HTTPS on the normal TLS port. It rejects literal IPs, credentials and
common local names. DNS resolution can still lead to private addresses. The
sandbox network entitlement itself does not restrict destinations. Use the
results as hints. Matoi does not verify third-party downloads or the integrity
of an installed app. Opening an installed app runs it with its own permissions.

Matoi has no install, self-update, shell execution, helper or background
service. A local build ties the output to the inputs you selected. It still
depends on those sources and your toolchain. An ad hoc signature is local
and does not authenticate a publisher or provide notarization.

## Tests

The [read-only CI workflow](.github/workflows/verify.yml) runs the same
`./Matoi/build.sh` used for a local build. Tests use temporary keys, synthetic
inventories and stub HTTP responses. They check signature failure, replay,
expiry, caching, source selection, scheduling, menu counts, network policy,
and the final app's entitlements. No publisher key or network access is
needed to run the tests.

## License

GPL-3.0-only. See [LICENSE](LICENSE), [NOTICE](NOTICE),
[third-party notices](ThirdParty/Installomator/LICENSE) and the original
[trademark terms](TRADEMARKS.md). Matoi uses its own name, identifier and icon.
