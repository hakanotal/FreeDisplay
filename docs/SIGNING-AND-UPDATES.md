# Signing and in-app updates

How FreeDisplay signs its builds without an Apple Developer account and updates itself with one click. Written so the same setup can be copied to FreeAudio: the files to port are listed at the end.

## Why

Every update used to cost users four steps: download the DMG, drag it to Applications, click **Open Anyway** for Gatekeeper, and grant the Accessibility permission again. The last two come from how the app was signed:

- **Ad-hoc signatures change every build.** An ad-hoc signature's *designated requirement* (what macOS uses to recognise "the same app") is its code hash, so each build counts as a new app. macOS then forgets privacy grants such as Accessibility.
- **Downloaded files are quarantined.** A browser marks the DMG, Gatekeeper checks the app on first launch, and without notarization ($99/year) it blocks it once.

The fix has two parts:

1. **Sign every build with one self-signed certificate.** The designated requirement becomes `identifier "com.freedisplay.app" and certificate leaf = H"<certificate hash>"`, which is the same in every build. macOS keeps the permissions, and the updater can insist that an update satisfies it.
2. **Install updates from inside the app.** A file the app downloads itself with URLSession isn't quarantined, so the new version opens without the Gatekeeper prompt.

The very first download from the website still shows **Open Anyway** once. Only notarization removes that.

## Part 1: the signing certificate

### One-time setup per Mac: `scripts/setup-signing.sh`

1. Generate an RSA 3072 key and a self-signed certificate valid for 20 years, with the extensions `basicConstraints=CA:false`, `keyUsage=digitalSignature` and `extendedKeyUsage=codeSigning`. The common name (`CN`) is the identity name, `FreeDisplay Code Signing`.
2. Pack the key and certificate into a PKCS#12 file encrypted with a password the developer chooses. Use **`/usr/bin/openssl`** (LibreSSL): Homebrew's OpenSSL 3 writes files the keychain refuses ("MAC verification failed").
3. Create a **dedicated keychain**, `~/Library/Keychains/freedisplay-signing.keychain-db`, with a random password and auto-lock off.
4. Import the PKCS#12 into it with `-T /usr/bin/codesign`.
5. Run `security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k <password>` so codesign can use the key without a prompt.
6. Store the keychain's password in the login keychain (`security add-generic-password -s "FreeDisplay code signing keychain"`). The build scripts read it with `security find-generic-password -w` to unlock the keychain.
7. Copy the encrypted PKCS#12 to `~/Documents/FreeDisplay-signing-backup.p12`. Write it at creation time: exporting a private key later always shows a GUI confirmation.

To restore on another Mac: `./scripts/setup-signing.sh --import backup.p12`.

**Keep the backup and its password.** Installed copies only accept updates signed with this certificate. With a new certificate, every user would have to update by hand once and grant the permission again. Never commit the key or the backup.

Notes:
- The certificate isn't trusted, and doesn't need to be: `codesign` signs with it, `codesign --verify` passes, and TCC only compares the certificate hash.
- `security find-identity -v` lists it as invalid (`CSSMERR_TP_NOT_TRUSTED`), and `codesign -dv` shows no `Authority=` line. To check a signature, read `codesign -d -r-` instead.

### Builds: `scripts/signing.sh`

The build scripts source it:

- **`fd_sign_app <app> <entitlements>`** strips extended attributes, then signs. With the certificate on the Mac, it unlocks the keychain and runs `codesign --sign "FreeDisplay Code Signing" --keychain …`. Otherwise it signs ad hoc, which is fine for contributors.
- **`fd_require_release_signature <app>`** fails unless `codesign -d -r-` names the certificate's SHA-1. `release.sh` runs it on the app unpacked from the release zip.

### Release artifacts: `scripts/build-dmg.sh` and `scripts/release.sh`

- **`FreeDisplay-x.y.dmg` and `.dmg.sha256`** are for manual installs (drag to Applications).
- **`FreeDisplay-x.y.zip` and `.zip.sha256`** are for the updater, made with `ditto -c -k --keepParent FreeDisplay.app`.
  - Why not the DMG: a mounted disk image is a removable volume, and macOS won't let the app read it without the Removable Volumes permission (EPERM).
  - `ditto` keeps the bundle's symlinks, permissions and signature.

`release.sh` refuses to run without the certificate, verifies the zip, and uploads all four files.

## Part 2: the updater (`UpdateService`)

1. **Check.** At launch, when the menu opens (at most hourly) and every 6 hours, it requests `GET api.github.com/repos/<owner>/<repo>/releases/latest`.
   - From the reply it takes `tag_name`, `html_url`, and the `browser_download_url` of the assets ending in `.zip` and `.zip.sha256`.
   - Requests use an **ephemeral, cache-free URLSession**. With the shared session, a revalidated request came back as status 304, and the code expecting 200 failed.
2. **Can it update itself?** It needs the zip and checksum assets, and write access to the app bundle and its folder. A translocated or read-only copy can't update itself. If it can't, the banner shows only **View** (the release page).
3. **Download.** The checksum file and the zip go into `FileManager.url(for: .itemReplacementDirectory, appropriateFor: appBundle)`, a scratch folder on the app's volume, so the final swap is a rename. The SHA-256 is computed with CryptoKit and compared with the checksum file.
4. **Unpack.** It runs `ditto -x -k update.zip unpacked/`, through a `Process` with an async termination handler.
5. **Verify.**
   - The `.app` in the folder must have the running app's bundle ID, and the version from the release tag.
   - `SecStaticCodeCheckValidity` (strict, all architectures, nested code) must pass with a requirement compiled into the app, `UpdateService.releaseRequirement`: `identifier "com.freedisplay.app" and certificate leaf = H"<certificate SHA-1>"`.
   - Compiled in, not taken from the running copy: a copy signed ad hoc (anyone's local build) would otherwise have no certificate to pin and accept any validly signed update. A new certificate means a new hash, and copies with the old hash can't update to it.
6. **Swap.** `FileManager.replaceItemAt(appBundle, withItemAt: newApp, options: .usingNewMetadataOnly)` does it. The running process keeps its old files until it exits.
7. **Relaunch.** `NSWorkspace.openApplication` opens the new copy with `createsNewApplicationInstance` and the argument `--after-update`.
   - The new copy terminates the old one, just like the existing launch-agent hand-over in `AppDelegate`.
   - The old copy then quits without restoring the colour curves (`isRelaunching`), so there's no flash.
   - An after-update launch skips the hand-over to the launch agent, which starts the new version from the next login.
   - Why not `launchctl kickstart -k`: launchd's first start of a newly written executable is refused ("Launch Constraint Violation"). Only its retry 10 seconds later works, so that path costs 10–20 seconds and leaves a crash report. LaunchServices launches pass on the first try.
   - A helper process can't do the relaunch either: launchd kills a job's child processes when the job exits.
8. **Before swapping,** it flushes debounced settings (brightness, image adjustments), because the old copy may not get a normal quit.
9. **Logging.** Every step and failure goes to `log show --predicate 'subsystem == "com.freedisplay.app"'`, category `update`.

The UI is the existing banner: "New version vX available", **View** and **Update**. While working, it shows a spinner with "Downloading…" or "Installing…"; on failure, the reason in red.

### Brightness-key permission (FreeDisplay-specific; FreeAudio's media-key tap works the same way)

What macOS 27 does, from tccd's log:
- An active event tap (`.defaultTap`) rests on the **Accessibility** grant ("Device Control and Data Access" on macOS 27). WindowServer also checks PostEvent and ListenEvent, but macOS derives those from Accessibility ("service policy", `authReason=5`). It never prompts for them: `CGRequestPostEventAccess()` returns denied at once.
- Records left by a build with another signature (every ad-hoc build before the certificate) fail with "Failed to match existing code requirement" in tccd's log. Turning the app's existing entry on and off in the list doesn't repair them.

So `BrightnessKeyService` handles it like this:
1. **The first time a build can't start the tap** (once per build, so declining isn't asked again at every launch), and when the user clicks **Open** next to the hint in Settings:
   - it runs `tccutil reset Accessibility|PostEvent|ListenEvent <bundle id>`, which clears only the app's own records;
   - it calls `AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true])`. That shows the system prompt "… would like to control this computer using accessibility features" with **Open System Settings**, and adds a fresh entry to the list.
2. The user turns the app on. The app retries the tap on the `com.apple.accessibility.api` distributed notification and every 10 s, so it starts without a restart.
3. With the certificate, later updates keep the grant. Observed: a new build, with a different binary signed by the same certificate, started its tap at launch with no permission events at all.

Users upgrading from an ad-hoc version go through step 1 once.

## How it was tested

These test builds came from scratch copies of the repo; nothing test-only is in the sources:

- **Test app.** It reads `latest.json` from a local `python3 -m http.server`, and installs right after its launch check.
- **Fake "2.4.1" release.** Built with `build-dmg.sh` (version bumped in the copy) and served with its zip and checksum.
- **Successful update.** The installed test app downloaded, verified, swapped and relaunched into 2.4.1 within about a second, with no crash report.
- **Forged update.** The same 2.4.1 re-signed ad hoc, with a correct checksum, was refused: `Update to 2.4.1 failed: signature`, and the app stayed on 2.4.

## Porting to FreeAudio

1. Copy `scripts/signing.sh` and `scripts/setup-signing.sh`. Change `FD_SIGN_IDENTITY` to "FreeAudio Code Signing", and change the keychain file, password item and backup names.
2. Run `./scripts/setup-signing.sh` once and keep the backup and its password.
3. In the build scripts, replace the `codesign --sign -` lines with `fd_sign_app`. Make the release build also produce `FreeAudio-x.y.zip` and its `.sha256` with `ditto -c -k --keepParent`. In `release.sh`, add the certificate check, the zip verification, and the zip upload.
4. Copy `UpdateService`'s install part: the cache-free session, asset lookup, `canInstall`, `installUpdate`, `downloadAndVerify`, `verifySignature`, `releaseRequirement` (with FreeAudio's bundle ID and certificate SHA-1, printed by setup-signing.sh), `replace`, `relaunch`, `run`, `isRelaunching` and the 6-hour timer.
5. FreeAudio's media-key tap needs the same permission flow: on the first failed tap of each build, and from an **Open** button next to a hint, reset the app's own Accessibility, PostEvent and ListenEvent records and request Accessibility with the prompt option (see above). Without it, users upgrading from ad-hoc builds get a silent denial.
6. In `AppDelegate`:
   - replace other instances when launched with `--after-update`;
   - skip the launch-agent hand-over for such launches;
   - don't restore system state at quit while `isRelaunching` (for FreeAudio, whatever its quit cleanup undoes).
7. Swap the banner's link for View + Update + spinner + error, and rename the setting to "Check for updates automatically".
8. Test it with a local feed as above before the first release that contains the updater. Users on older versions update by hand one last time.
