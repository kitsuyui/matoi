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

### Update sources

Matoi looks up store apps by bundle ID with Apple and honors an app's own Sparkle
or Electron configuration. A confident local Homebrew match takes precedence
over the [public catalog](https://github.com/kitsuyui/matoi-catalog).
Catalog entries fill gaps when a Cask match is weak or unavailable. A separate
successor link only appears for an unlisted App Store product and never
counts as an update.

Open **Scan & privacy → Sources and evidence** after a check to inspect the
exception rules and their publisher references. The references are selectable
text. Matoi never opens them or uses them as endpoints. The catalog's own CI
checks references against publisher pages and feeds, GitHub releases and
Apple product metadata. CI can detect inconsistencies but cannot authenticate
the file received by your Mac or establish binary safety.

### Catalog changes

The build contains [a reviewed baseline](Matoi/catalog.json). Matoi fetches
plain JSON from a fixed HTTPS URL on GitHub with no redirects and a 128 KiB
limit. It checks on the first network scan and after 24 hours, while running.
Manual mode makes no startup requests. A failed refresh retries on the next
scan and keeps the last usable rules. The 24-hour interval does not expire
the rules. No catalog key or renewal is required.

- The [reader](Sources/UpdateSources/MatoiCatalog.swift) validates the schema,
  bundle IDs, evidence URLs, feed hosts, repository names and App Store IDs.
  Only Sparkle feeds on three approved hosts, GitHub release lookups and
  App Store successors are supported. The catalog cannot disable other checks.
- An unchanged mapping refreshes automatically. If a rule or its evidence
  changes, choose **Review sources** to see the differences. **Later** keeps
  the current rules. **Accept changes** applies exactly the displayed revision
  and starts a new check. Compare with the publisher before accepting changes.
  A page cited by a contributor can itself be misleading.
- Matoi stores accepted bytes in Application Support, and the revision and
  SHA-256 digest in preferences. The digest identifies the local selection.
  GitHub cannot supply a replacement digest for the same revision. Older
  revisions and a changed file at the same serial are rejected. Removing
  both local records resets this history to the built-in baseline.
  Older Matoi releases use a different catalog format and need a new build.

### Network access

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
`./Matoi/build.sh` used for a local build. Tests use synthetic inventories and stub HTTP
responses. They cover malformed rules, rollback, offline reuse, review and
approval, source priority, scheduling, menu counts, network policy and the
final app's entitlements. The [catalog tests](https://github.com/kitsuyui/matoi-catalog#review-a-change)
run separately, including live checks of publisher evidence.

## License

GPL-3.0-only. See [LICENSE](LICENSE), [NOTICE](NOTICE),
[third-party notices](ThirdParty/Installomator/LICENSE) and the original
[trademark terms](TRADEMARKS.md). Matoi uses its own name, identifier and icon.
