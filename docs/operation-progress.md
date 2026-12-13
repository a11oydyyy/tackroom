# Operation progress

The app keeps one main-actor entry per running task. A read or a confirmed write
starts with a unique ID, can report completed units and a total, and finishes
when its worker returns, including errors and cancellation. Late reports are
ignored. A task with no known total uses an indeterminate bar. Short background
reads can finish before becoming visible. A write takes precedence over reads,
and the most recent foreground task takes precedence over background work.
Completing one operation restores any other active operation. A brief saved
indicator is reserved for successful synchronous edits.

Progress is observational. The worker retains its isolated home. It cannot
change admission, consent, ordering, locking or journal recovery. Plan counters
use the existing cursor, including a resumed cursor, and report only performed
steps. The bar stays busy during final cleanup. A completed count never
authorizes another operation or signals success. Only the operation result does.

The install sheet starts in retrieval mode. A fetch can only move to review,
never directly to execution. Every change to the selection invalidates the old
preview. Only the latest matching plan with no blocker can enable installation.
Closing the sheet invalidates pending results. Neither a late download nor
pressing Return while waiting can authorize an installation.

A batch reports its completed item count. Nested operations do not publish a
second, unrelated step count. Failure leaves the failed item uncounted and
propagates the original error. Single operations still report journal steps.

A new generic preview supersedes its predecessor. Publishing another plan,
leaving its page or starting a write invalidates an in-flight preview. The
latest matching request may publish only while no other review or writer
owns the window. Pack synchronization waits for an outstanding preview.

A project-list edit claims the writer before dispatch and releases it on
success or failure. It keeps security-scoped access until the worker finishes,
checks the previous list under the same file lock as before and only publishes
a new list after success. A competing edit fails without overwriting the list.
Registration does not move the user back to an earlier page if they navigate
while the write is pending.

### Install review

Each source request owns its discovery and risk results. Review uses the paths of
the discovered candidates as selection IDs. A member with the same canonical source,
ref and relative path reuses its managed copy. A different source keeps both
copies by giving the incoming skill a distinct name. The reviewed name is also
used in the copied manifest and in future upstream snapshots. Plugin originals
are never edited. An opt-in takeover only applies to eligible local copies.
Changing the destination or inventory cancels that opt-in and invalidates
the preview. Only the current request and plan may publish results. Filtering
and paging never modify selection. Bulk installation requires a visit to the
current preview and a separate confirmation. Execution still validates paths,
fingerprints and lock preconditions.

### Batch update review and pack sync

Opening a batch invalidates unfinished single-skill and pack previews. Its review
ID owns selection until cancellation or confirmation. Pack sync checks this
ownership before planning and again after planning, before it can claim the
writer. The batch uses the existing single-writer checks, revalidates each item
and reports completed items across successes and failures. Nested plan steps
cannot report that the entire batch has finished. A cancelled review ignores
later preparation results.


### Skill actions

Choosing a version can lead to an adoption preview. Requesting a switch on
an unmanaged skill starts with adoption. Each preview owns at most one next
step. Replacing or cancelling it discards that step. Only a successful write
can offer the next preview, after refreshing the inventory. Navigating away,
starting another preview, or starting another write cancels the handoff.
A follow-up never approves a write. Choosing a permission source replaces
the blocked preview and carries the same request into the new preview.

### Skill switches

Global and project switches share the preview request ID. The latest request
owns `pendingToggle` until the preview opens or the request becomes invalid.
Cancelling the preview leaves the disk unchanged. Confirmation claims the same
writer as other plans and rechecks the folders and the journal.

After a successful global `.toggle`, the app refreshes the affected placements,
including inherited project placements, the lock, and Activity. Existing update
results stay valid because the upstream and installed content have not changed.
Other plans and failed writes keep their full refresh. A full refresh requested
during a focused read still runs afterward.

The inventory watcher coalesces the app's own writes with the explicit refresh.
External edits still request a full scan, including edits during a write.
A comparison against cached upstream data runs silently. Only a fetch displays
the update check indicator.

### Retrying after access is granted

Retry closes the blocked preview and reserves a new preview ID. It waits for
a fresh inventory before choosing copies because an unreadable file can have
an incomplete hash. Navigation, a newer preview or a write invalidates the
request. A changed or missing skill stops the retry. No retry confirms a plan.
