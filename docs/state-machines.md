# Repository workflow state machines

`RepositoryStore` owns three value-type machines. Their published values have
private setters; UI busy flags, draft contents, and confirmation targets are
read-only projections. SwiftUI edits and dismissals invoke store actions.

## Commit flow (`CommitFlow`)

| Current phase | Store action / completion | Next phase |
| --- | --- | --- |
| Idle | `requestCommit`, with changes and no conflicts | Awaiting consent for the captured checkout |
| Awaiting consent | `cancelCommitConsent` | Idle |
| Awaiting consent | `writeManualCommitMessage` / `generateCommitMessage` | Preparing, with a unique request and method |
| Preparing | Matching preparation succeeds / fails | Reviewing a draft and message / idle with the shared error alert |
| Reviewing | `updateCommitMessage` | Reviewing the updated message |
| Reviewing | `cancelCommitDraft` | Idle |
| Reviewing | `commitDraftMessage` | Committing the captured review |
| Committing | Matching commit succeeds / fails | Idle / reviewing the retained draft and message with the shared error alert |

Only a `commitRejected` error updates the draft fingerprint to the reviewed
staged contents for retry. Other failures retain the original fingerprint. The
existing Git identity, conflict, fingerprint, staging-content and hook checks
remain in `CommitService`. Cancellation and text edits during submission are
ignored. Duplicate/out-of-phase actions and stale completions are ignored, so
they cannot replace a pending preparation or submitted review.

The action alert is independent of the commit phase because other repository
actions use it too, and a failed commit must keep its review visible.
While a draft is present, its sheet owns the alert; otherwise the main window
owns it. Dismissal from an inactive presenter cannot clear the active error.

## Operation coordination (`RepositoryOperations`)

Each operation starts through `begin` and owns a ticket containing its captured
request. `finish` releases a slot only for its current ticket. An absent slot is
idle; an occupied slot is running.

| Slot | Admission and identity |
| --- | --- |
| Current-checkout Push | At most one; independent of Pull and branch-row slots |
| Current-checkout Pull | At most one; independent of Push and branch-row slots |
| Bulk branch cleanup | At most one; independent of branch-row slots |
| Branch-row action | One Push/Publish/Delete per shared Git directory and branch, including across linked checkouts |
| Checkout mutation | One removal, missing-registration cleanup, or discard; requires no running operation, refresh, or active commit flow |

Removal consent captures a checkout. While it is pending, refreshes and ordinary
repository actions are suppressed. Individual removal must match the confirmed
checkout. Discard also requires no pending removal consent. Missing-registration
cleanup retains its existing admission rule, which checks otherwise idle state
without consuming an individual removal confirmation.

Refreshes remain permitted during ordinary Git actions and commit work. Command
admission preserves the existing independent slots; views retain their stricter
button predicates. The service layer still performs fresh registration, path,
branch and identity checks before mutations. Inline confirmed branch deletion
and bulk safe deletion retain their different force policies.

## Refresh lifecycle (`RepositoryRefresh`)

`begin` moves idle to scanning and captures a unique request, roots, and fetch
preference. Duplicate refresh requests are ignored. Checkout mutations and
pending removal consent suppress refresh admission.

`finish` accepts only the current request. If roots changed, it returns to idle
and the store requests a replacement scan without publishing stale repositories
or advancing the timestamp. Otherwise the store publishes results, clears a
selection absent from those results, and updates the timestamp and summary.
Changing the fetch preference affects the next scan without invalidating the
current one. With no watched roots, refresh clears repositories and selection
while retaining the last successful timestamp.

`AutoRefreshState` independently owns the stopped/running polling task. `start`
is idempotent, the interval remains five minutes, and store teardown cancels the
task. The task holds the store weakly between ticks.
