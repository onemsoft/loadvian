# Loadvian 1.5.0

*Draft for release candidate 1 (v1.5.0-rc.1). Not released.*

## What's new

- **Empty the download cache of Composer or SwiftPM.** After you approve a preview in the app, or type a code in the terminal, Loadvian runs the tool's own cache command on that one folder. Packages installed in your projects, settings and sign-ins stay. What a project needs later is downloaded again.
- **Honest results.** "Deleted" is shown only when nothing of what you approved is left. What the tool keeps by design, what stayed and what was written meanwhile are listed separately.
- **Package caches at a glance.** The size of the caches of SwiftPM, npm, pnpm, Yarn, Composer, pip, uv and Homebrew.
- **Folders and projects.** In folders you add: dependency folders, large files, old packages, files with the same content and build data without a project. This only reads.
- **What grew** since an earlier storage scan.
- **Open apps with their memory.** You can ask an ordinary app to quit, the normal way; nothing is forced. Development tools, terminals and AI tools are not offered.

## What Loadvian can do with each kind of data

| Data | 1.5.0 |
|---|---|
| Build output of one Xcode project (Xcode 27.3, 27C47) | Deletes it after your approval, as in 1.4.0 |
| Cache of Composer (accepts 2.11 and later 2.x; tried on a real cache with 2.11.3 only) | Empties it after your approval |
| Cache of SwiftPM (Xcode 27.3, 27C47) | Empties it after your approval |
| Caches of npm, pip, uv, Yarn 1 | **Measures only.** Emptying them is not enabled in this version |
| Caches of pnpm, Homebrew | Measures only; shows the official command to copy |
| Cache of Yarn 2 and later | Protected: projects can read packages from it |
| Dependency folders, large files, duplicates | Shows them; deletes nothing |
| Data of Claude Code, Codex, Cursor and other AI tools | Read-only, never cleaned |
| Simulators, runtimes, archives, whole DerivedData folders | Never deleted |

Nothing is cleaned automatically, and no AI agent can start a cleanup.

## When Loadvian refuses

- the cache changed after you approved it, or in the last 10 minutes
- a program has a file of the cache open, or Loadvian could not check every process
- a Swift or Xcode build is running (SwiftPM), or a build that Loadvian coordinates
- the tool is another version than the checked ones, or was replaced since the preview

## Known limits

- **No promise of free space.** Sizes are upper bounds. The space macOS reports can grow by much less than what was deleted: in one check SwiftPM's cache lost 7.2 MB and the disk showed 20 KB more; the reason was not established.
- An emptied cache cannot be restored. You need a network connection for the next install.
- Do not start an install with the same tool while its cache is emptied: it can fail and has to be repeated.
- SwiftPM keeps some notes of its own in the folder. They are shown as "kept".
- A cache folder that you moved by configuration is not found.
- Checked on real, small caches (under 10 MB) on one Mac. How long large caches take was not measured.
- Simulator optimization still works on iOS 26.5 (23F73) **iPhone** simulators only. iOS 27.x and iPad simulators are refused.
- Tested on one Mac (Apple M4, 16 GB, macOS 27.3).

## Requirements

Apple silicon, macOS 26 or later.

## Upgrade

Quit Loadvian, replace the app, open it again. Store format and protocol are those of 1.4.0; nothing is migrated. Before going back to 1.4.0, finish an interrupted cleanup first ([upgrade and rollback](https://github.com/onemsoft/loadvian/blob/main/docs/upgrade-and-rollback.md)).
