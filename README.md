# Git Review

Git Review is a native macOS utility for keeping track of unfinished Git work across many local repositories. Choose your workspace folders to see local changes, incoming commits, branches worth reviewing, stashes and linked worktrees across your projects.

It follows the same lightweight SwiftUI approach as Container Review: no third-party dependencies, a focused list/detail workspace, a menu-bar companion, and a local `.app` build.

## Where you left off

Open **Overview** in the sidebar or menu bar. The summary shows up to five findings per section. Select a section to see all its entries. Search matches project names, paths, branch names and latest commit subjects. Select a project and choose **Browse all branches** to see even branches with no findings.

- **Incoming** shows local branches that fell behind or diverged from an upstream, even when you have something else checked out. **Inspect** compares the two tips. **Swap Sides** shows what the other side has.
- **On this Mac** shows changed files, unpublished work, missing upstreams, stashes and detached commits that no local or fetched branch contains.
- **Merge review** shows published branch tips outside the comparison branch, including fetched branches with no local checkout. A tracked branch needing a push or update appears in the corresponding section first. **Inspect** reads up to 20 recent commits and a file summary without switching branches. Git history alone cannot tell whether work is finished. Squash merges, rebases and cherry-picks can leave the original commit outside the comparison branch.
- **Worktrees** lists linked checkouts across all projects. **Open** selects that exact checkout. **Review for cleanup** highlights clean, unlocked checkouts whose commits are in the comparison history. Check ignored files and whether the checkout is still in use before removing it.
- **Incomplete checks** flags fetch, checkout and history problems. When fetching is off, remote results use saved information.

Choose **Compare with** in each repository to set its integration branch, for example `origin/release`. This setting stays on this Mac and applies to all linked checkouts. Automatic selection prefers the remote default, then tries `origin/main`, `origin/master`, `main` and `master`. If a chosen branch disappears, the app asks you to choose again.

## Switching Macs

Fetching only reveals work that reached a remote. To see local work left on another Mac, open **Overview → Other Macs** on both machines and select the same private synced folder outside your repositories, such as a folder in iCloud Drive. Refresh before leaving one Mac and after arriving at the other. Check the report time, especially if either Mac was asleep, offline or running with Git Review closed. A repository detail shows a hint when the same project folder name appears in another Mac’s report. Different repositories can have the same name.

Sharing is off by default. After each completed scan, each participating Mac writes one JSON report containing a random device ID, the Mac name, time, repository count and project names, branch names and statuses for outstanding local work or incomplete checks. Anyone with access to the folder can read it. Reports omit source files, filenames, full paths, commit subjects and remote addresses. Your folder provider handles synchronization. Reports are informational and cannot be used to modify another checkout. **Stop Sharing** stops future updates on this Mac and leaves the last report in the folder.

## What it checks

- Staged, modified, untracked, and conflicted files in each working tree.
- Every registered linked worktree, including checkouts in hidden directories or outside watched folders. Checkouts are grouped under one repository, with individual paths, branches, and changed-file counts.
- Unavailable worktrees and incomplete worktree discovery, which keep a repository in Attention instead of reporting it fully checked.
- Commits ahead of the configured upstream on every local branch, not only the checked-out branch.
- Local branches without an upstream, unless their tip is already present on a remote branch.
- Branch activity context: reliable last-commit age, local reflog-derived last-used age, and an approximate creation age when the original branch-creation reflog entry still exists.
- Incoming and diverged histories on every local branch with a configured upstream.
- Remote fetch failures, kept in Attention without hiding the local status result.
- **Clean Gone Branches** uses Git’s safe delete for branches whose upstream disappeared. The individual **Delete** action can discard unmerged commits after confirmation.
- A commit flow with manual writing or AI generation from compact change summaries, then staging and committing all changes after confirmation.
- Separate Commit and Push actions, plus a fast-forward-only Pull action for clean working trees.
- Inline actions to publish a local-only branch to `origin`, delete an unpublished or stale branch, or push a tracked branch that is ahead without checking it out first.

Remote fetching is enabled by default so the result reflects work pushed from other computers. Git prompts are disabled during automated refreshes; repositories that need interactive credentials show a fetch warning instead of blocking the scan. Automatic refresh runs every five minutes while the app is open.

Git Review follows Git's registered worktree list from each discovered checkout, so watching a linked checkout also finds its main checkout and siblings. It fetches and counts shared branches once per repository. Select a checkout in the Worktrees section to inspect its files and scope Commit, Push, Pull, Finder, and Terminal actions to that path. Missing or inaccessible checkouts retain their paths and show “Unavailable”; they are not automatically removed or pruned. Missing folders are collapsed under a count and show 0 B of checkout files. Clear Missing removes their stale Git registrations in one confirmed action while protecting other registered checkouts. Independently cloned repositories remain separate even when they have the same remote.

Use a checkout's **… → Remove Worktree…** menu to remove a linked checkout after confirming its exact path. This deletes the checkout directory, including ignored files, but keeps its local branch and commits. For a missing directory, it removes only that worktree's registration. The main checkout cannot be removed; locked checkouts are protected; confirming removal discards uncommitted, untracked and ignored files, and detached commits without a branch or tag may be lost. Git Review rechecks the checkout before removal and only discards checkout files after individual confirmation.

Each worktree row measures checkout space in the background, including hidden files, dependencies and build output. Sizes exclude Git metadata and symlink targets; they estimate allocated file space, so filesystem sharing can reduce the space actually freed by deletion. Use the refresh icon beside a size to recalculate it.

Use **Discard…** beside a Working Tree item for a quick cleanup. Tracked items are restored to the last commit, including staged changes; untracked files and directories move to Finder’s Trash. The confirmation names the item and checkout. Rename confirmations name both affected paths.

## OpenRouter commit messages

Export either `openrouter_api_key` or `OPENROUTER_API_KEY` in your shell configuration (for example, `~/.zshrc`) or set it in the environment used to launch Git Review. Apps opened from Finder or the Dock do not inherit Terminal's shell exports, so when no key is inherited, Git Review reads the OpenRouter settings from your interactive login shell. This lookup runs in the background with a five-second timeout and keeps the values in memory. Inherited app settings take precedence. `openrouter_model` or `OPENROUTER_MODEL` can optionally override the default `openrouter/auto` model. The shell fallback is checked on each generation attempt, so changes to shell exports can be picked up by retrying.

The Commit button offers **Write Manually** (no API key or network request) and **Generate with AI**. AI generation sends a redacted prompt capped at 12,000 characters: file paths, added/removed line counts, and selected diff excerpts capped at 1,200 characters per file and 6,000 in total. New, deleted, and untracked file contents are omitted, including unstaged edits to newly staged files. Large file lists and excerpts are explicitly marked as shortened. The generated message remains editable. Requests do not stream and allow 4,096 completion tokens with minimal reasoning; an output-limit error still rejects the incomplete message and points to manual writing.

Full tracked diffs are read and fingerprinted locally as raw bytes, independently of the smaller AI summary. Before staging anything, both manual and AI flows verify that the working change set still matches the draft, protecting against another agent changing the repository during review. Commit confirmation also checks file contents across staging, including edits that Git picks up while staging; a detected change aborts the commit and leaves the staged files available for review. Unresolved conflicts must be resolved and staged before using Commit. If a hook rejects the commit, the draft remains available for retry after resolving the failure; files edited by a hook or another process still require a new draft. Commit and Discard also recheck the selected branch, so switching branches outside Git Review requires a refresh before acting. Run `scripts/check-commit-flows.sh` for local commit-flow smoke coverage without Swift Testing or OpenRouter credentials.

Push publishes existing commits from the current branch without staging or committing working-tree changes. It uses the existing branch remote when configured and creates an `origin` upstream for a new local branch. A local-only branch listed under Branch actions can also be published directly without checking it out. Pull is available only for clean working trees and runs with `--ff-only`, so it never creates an implicit merge commit.

Large generated dependency folders such as `node_modules`, `.build`, and `DerivedData` are skipped during discovery without inspection. Generically named folders such as `bin`, `dist`, `obj`, `vendor`, `Build`, `Library`, or `Temp` are skipped only when neither the folder itself nor its direct children contain a repository, so real projects that happen to use those names are still found. Nested repositories elsewhere are always discovered.

## Run from source

Requires macOS 14 or newer and Swift 6.

```bash
swift run
```

Or:

```bash
./run.sh
```

## Build or install the app

```bash
./scripts/build-app.sh
open ".build/Git Review.app"
```

Install to `/Applications`:

```bash
./scripts/install.sh
```

Create a release zip and SHA-256 file:

```bash
./package-release.sh
```

## Privacy

Outside the explicitly confirmed OpenRouter commit-message flow, Git Review uses your local Git CLI for status and remote operations. Git runs with interactive prompts disabled; a custom `GIT_SSH_COMMAND` or `GIT_SSH` from your environment is respected rather than replaced. It reads folder paths selected by you and the linked worktree paths registered by those repositories, including paths outside watched folders. It never automatically pushes or removes worktrees; repository actions are initiated by you.

## License

MIT No Attribution. See [LICENSE](LICENSE).
