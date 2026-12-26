# Window

A native SSH and SFTP client for macOS 14 and later. Open a terminal, browse remote folders, and edit configuration files alongside your other sessions. Window uses the system OpenSSH client and [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm).

![Grouped hosts in Window](Previews/Hosts.png)

## Build and run

Use a Mac with Swift 6.1 or newer and the macOS SDK. Install the Xcode command line tools or Xcode if needed.

```sh
git clone https://github.com/UDPING/Window.git
cd Window
./script/build_and_run.sh --verify
```

The script stages an optimized app in `dist/0.6.0/Window.app`. Use `--build` to skip launching or set `CONFIG=debug` for development. To install locally, quit the running copy after saving your work and copy the staged app to Applications. This is a local build, not a notarized distribution.

The build uses the first available Apple Development identity, falling back to ad hoc signing. To pin the identity across updates, set `WINDOW_SIGNING_IDENTITY` to the certificate hash listed by `security find-identity -v -p codesigning`. Changing identity or rebuilding with ad hoc signing can trigger a macOS Keychain prompt.

## Connect

Click a host to open SSH. Right-click or use **… → Browse files** to open SFTP. Prefer starting in Files? Change the default in **Settings**. Choose two columns, three columns, or automatic layout based on available space and name length.

Quick Connect accepts SSH config aliases, `user@host:port`, and bracketed IPv6 addresses such as `dev@[2001:db8::1]:2222`. Verify new host fingerprints with the server operator. Window disables connection sharing, agent forwarding, configured forwarding and remote commands. SSH and SFTP have independent connections.

| Shortcut | Action |
| --- | --- |
| ⌘ K | Switch tabs, resume drafts or connect |
| ⌘ N | New host |
| ⌘ T | Local shell |
| ⌘ 1 | Hosts |
| ⌘ , | Settings |
| ⌘ W | Close the active session immediately |
| ⇧ ⌘ [ or ] | Previous or next session |
| ⌘ F | Find text or filter the current list |
| ⌘ G / ⇧ ⌘ G | Next or previous terminal match |
| ⌘ + / − / 0 | Zoom in, out or reset terminal text |
| ⌘ R | Refresh files or reconnect an ended shell |
| ⌘ L / ⇧ ⌘ L | Go to a remote or local path |
| ⇧ ⌘ . | Toggle hidden files |
| ⌘ S | Save remote edits |

![Terminal and connection preferences](Previews/Settings.png)

Choose a color palette, font and line spacing for open terminals. Scrollback limits and connection options apply to new sessions. By default, OpenSSH sends a keepalive after 15 seconds of inactivity and tolerates four missed responses. Reconnecting opens a fresh shell. Optional tmux support attaches to a session named `window` and requires tmux on the server.

## Saved logins

Window keeps host metadata, key paths and credential references in `~/Library/Application Support/Window/hosts.json`. Passwords stay in macOS Keychain. The bundled prompt helper can request one password for a standard login challenge through a private local socket. Additional challenges remain interactive.

Changing the user, host or port leaves the original password associated with that exact login. Switching back on the same host record restores its reference. Duplicating a host does not copy passwords. Choose **Forget** and save to remove the current password. Removing a host deletes its associated passwords. A session-only password does not change the saved one. Keep host configuration and private keys out of source control.

## Files

![Local and remote file browser](Previews/Files.png)

Select files and folders with Command or Shift, then choose Upload or Download. Folder copies include hidden files even when hidden entries are filtered out. Check for private files before uploading. Symbolic links and special files in a tree stop the transfer. Destination names must be unused. Window stages each selected item and renames it on success. Copies use private permissions and do not preserve metadata. A failed batch leaves earlier completed items in place.

Transfers use up to 32 outstanding 32 KiB requests. Window retries dropped directory reads once and never automatically replays shell commands or writes. Closing a tab cancels its transfer. Interrupted uploads can leave a hidden `.window-…part` file or directory on the server.

![Text editor showing a sample configuration](Previews/RemoteEditor.png)

Double-click a regular remote UTF-8 file up to 1 MiB. The editor highlights common configuration formats below 64K characters. Use the download icon to export a local copy. Unsaved drafts stay in memory after a tab closes and can be reopened with ⌘K until you quit.

Remote saves require write access, a temporary sibling file, and the OpenSSH POSIX rename extension. Window compares content and metadata before replacing the original, but another writer could still intervene during the final round trip. The replacement must match owner, group and basic permissions. Avoid editing files that depend on hard links, extended attributes or ACLs.

## Verification

```sh
swift test
./script/loopback.sh
WINDOW_BENCH=1 swift test -c release --filter performanceSample
```

The local suite uses the macOS SFTP server executable. The loopback test starts a key-only SSH daemon bound to 127.0.0.1 with disposable keys, checks shell output, files, directories and remote editing, then stops the daemon. It leaves system Remote Login settings alone. The saved login integration test requires a separate disposable password fixture. Screenshots use sample hosts.

The benchmark runs five iterations of a 2,500-entry listing and a 64 MiB upload and download. It reports median time, client CPU time and peak resident memory of the test process. It does not measure WAN speed or whole-app memory.

## License

[MIT](LICENSE) for the code. See the [artwork notice](Brand/NOTICE.md) for the icon. The app bundle includes the SwiftTerm license.
