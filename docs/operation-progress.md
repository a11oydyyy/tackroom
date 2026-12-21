# Operation progress

Each task owns its ID until completion. Its visible control or pane takes
precedence. Otherwise, after 200 ms, the matching sidebar icon shows progress.
Writes take precedence over checks. Usage counting is silent.

A write captures its page, subject and original update candidate before
dispatch. A confirmed card owns the retained row until its fade completes.
Replacement discards the handoff. Success starts a six-second result only
after that handoff. Failure persists separately, keyed by subject, until
dismissed or resolved. A retry prepares a fresh review and never confirms it.
A retry keeps the full candidate from the failed review. A rescan with the
same row ID and a different candidate invalidates that retry. A new preview
or write cancels a pending skill follow-up even if it closes before the scan ends.

Restoring a managed project copy keeps its installation receipt unchanged.
Both restore and undo verify that receipt under the writer lock before writing.
After an interrupted restore, discarding the pending operation preserves the
journal for recovery. A local restore can resume only for the same installation,
unchanged receipt, verified snapshot and backup. Completion clears the archive
and keeps the original undo record. No upstream commit is required for local files.

Recovery and decisions requiring consent retain their dialogs. Progress and
results do not affect write admission, journal order or permission checks.

### Where a change shows

A state change shows where the person caused it, or on the thing it changed.
An unhosted scan uses Overview, a check or pack sync uses Updates, and
other work follows its originating section. The same work appears once.

- A button that starts work keeps it: its label shrinks and blurs into a working
  ring, the ring into a checkmark when the work succeeded, and the checkmark back
  into the label (`WorkLabel`, `PillButton(work:)`). Work tracked with
  `tracked(at: WorkPlace.x)` while that place is on screen stays out of the sidebar.
- A pane that loads shows one `ProgressLine` inside itself, hosted at its place.
- A small edit that is done at once shows no 「已儲存」. The edited thing confirms
  itself: a pin grows in, a tag pops in, a button turns to a check and then to
  its new title. A small edit whose trigger is gone shows its effect where the
  thing lives (the row or sidebar count).
- Text that changes swaps in place: the old words shrink, blur and fade while
  the new ones grow out of a blur (`WorkSwap`). Numbers turn one notch with
  `Odometer`; only the digits that changed move.
- A confirmed card stays while its change is written (`AppModel.parting`): it
  takes no more clicks, its confirm button turns and checks, then the card
  leaves and only then does its result show. It leaves at once if the write
  failed or ended within 0.2 s outside deletion, and after 2 s at most once writing stops. Only
  a card on screen parts (`cardsOnScreen`); a new card or batch replaces it.
  Writing, holding the check, fading and releasing the result belong to one
  card ID. The check stays through the fade. Only the end of that fade may
  release the queued result and start its undo timeout. Replacement discards
  the old handoff, including late completions. These are presentation states
  only and do not extend the write lock or grant permission to write.
  The button on a parting card uses Core Animation for its artwork. Only
  the phase driver decides when to show the ring, hold the check or leave.
  Repeated updates do not restart the ring or the swap. Reduced motion
  uses the regular crossfade. Fast writes outside the deletion flow create no animation layers.
  During adoption the confirmed skill's row and detail show their managed
  marks without playing a second check. If the same skill stays selected in
  the unfiltered list, publish the new contents without animating the whole
  layout. Filtered removals, other skills and deletion keep their transitions.
  After adoption, queue the result and its undo action before refreshing.
  Deletion has its own timing, even for a fast write. The confirmed card
  shows a ring immediately, draws the check only on success and fades out.
  These phases belong to the card ID and never prolong the writer lock.
  The post-write scan waits for that card before applying the list change.
  Fade the removed content first, then close the gap. Use the displayed row
  order, including collapsed pack headers, for selection. For a pack, stagger
  member fades from the bottom up and close the panel before the header.
  For a surviving skill fade only the removed icons. Roll the count, then
  show the result and start the six-second undo window. Restoration opens
  the space before fading in the row. Reduce Motion uses fades. Failed
  writes refresh the actual inventory without staging a successful exit.
  Undo reads the committed change on demand, even if Activity has not caught up.
  Only the first full scan started after deletion may move the selection.
  Publish the new selection with the remaining rows, and keep a newer
  user selection if the user navigated during the write or scan.
- A change's result shows on the thing it changed, for 6 s, with its undo
  (`ResultInPlace.swift`). `showToast(on:saying:)` names the subject; the plan
  results are chosen by `changeResult(of:approving:)` from the plan's op.
  - `.skill(name)`: the skill's detail line, in place of 「已管理」/「納入管理…」:
    「✓ 已管理　復原管理… ⌘Z」, 「✓ 已對 Codex 關閉　改回開啟 ⌘Z」 (`ResultSlot`).
    The line keeps its height (`ResultLineHeight`): what no longer fits, 「＋ 新增標籤」
    first, steps aside until the result leaves, so the receipt below never moves.
  - `.update(candidate.id)`: the update's row on the Updates page. A row that leaves
    the list stays where it was for those 6 s: green check, 「已更新 · 舊 → 新」,
    「剛剛」, and the undo where its date was (`PendingUpdateRows`).
  - `.document(path)`: the open editor, including on project and agent pages.
  - `.page(page)`: the page's grey subtitle (「9 個 skill」) gives way to the
    result: 「✓ 已刪除 beta-skill　復原刪除… ⌘Z」, 「✓ 已更新 3 個　復原這批更新… ⌘Z」 (`PageTitle`).
  When the subject is not on screen the result goes to the current page's
  subtitle, and when that is about something else it shows nowhere: the
  change is still in 紀錄. A note (nothing changed, 「技能包已是最新版本」)
  shows the same way without the check or the undo. Automatic refreshes do not
  displace a result or its undo action.
- The undo names what it brings back (`undoName(of:approving:)`), with 「…」 when a
  preview opens first, and shows ⌘Z as a keycap. 編輯 ▸ 復原 carries the same name
  and ⌘Z runs it while the result shows. Typing being edited is undone first;
  with no result on screen, ⌘Z is the window's usual undo (`performUndo`).
- Automatic rescans do not displace an active card or result.
  Scans still publish the inventory. First and manual scans report normally.
  A job that starts and finishes before it appears records its outcome without
  notifying the controls. When a button stops, it reads that outcome as it
  leaves the working phase. The scan refreshes previously displayed sources
  and dates off the main thread and publishes them with their inventory.
  Missing or newly visible rows still use the normal lookup on demand.
- A short reason about the control just pressed shows beside it, with a 3 pt
  nudge (`AppModel.fail` → `progress.problem`, shown by `WorkLabel` places):
  one line, at most 60 characters, and only while the control is on screen.
  Longer failures stay on the affected row or page until dismissed or resolved.
- A button that must wait for other work (a write, an open card) keeps its look
  (`waitsWhile`); a click nudges it and says why. Menus, toggles and
  checkboxes still grey out.
- An incomplete batch uses an amber summary with undo for committed changes
  only. Each failed row keeps its risk line and offers the full reason. Retry
  rechecks the same installation against the local source cache. A changed
  candidate or local edit blocks the new preview. No retry confirms a write.
  Recovery, changed agent folders and unhosted decisions keep their dialogs.

Motion: 150–300 ms, no bounce except the odometer's settle, at most 3 pt of
travel, one thing moving at a time, and only when the state actually changes
(never on first appearance or on a re-render with the same value). Work that
ends within 0.2 s shows nothing. With Reduce Motion on, every swap is a plain
crossfade.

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

Recovery claims the app writer before clearing the interruption. It invalidates
pending previews and releases the writer on either outcome. Discard never runs
alongside a writer. The store lock still guards execution across processes.
Only confirmation of the matching card can retire it. Direct actions must wait
while another review owns the window. Refused saves complete with an error.
A successful save clears only the submitted draft, never later input.

Delete, MCP, create, undo and direct update preparation own a preview ID.
A superseded request cannot publish or execute. A direct update also requires
the same selected candidate at completion. Repeated presses during preparation
cannot start another write. Each independent background read publishes only
its most recent generation, using the model’s home.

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
