# Skill pack synchronization

A repository or a local UUID identifies a pack. Aliases affect display and search. Existing lockfiles group on read. Each member carries its settings in the same lock patch as its installation. A mixed policy, a missing authorization, a pinned member or inconsistent upstream references prevents unattended updates.

1. A check captures the lock and fetches one revision per source. It indexes members from that same Git tree. Only the newest check generation may publish its results.
2. The app builds a preview against the captured installation identities. It uses normal update or three-way merge plans for changed files. Incomplete scans, missing sources, changed installations and unresolved merges stop publication. CLI text assistance is opt-in and limited to SKILL.md.
3. Manual changes require a confirmed preview. Enabling automatic updates in a confirmed pack policy preview authorizes subsequent clean updates, membership changes and expiry for that subscription. The app rechecks the policy before writing. A running write, interrupted journal or open review takes precedence.
4. New members inherit active global and project targets. A missing member loses its managed entrances and gains a removal timestamp plus full fingerprints of its base, variants and saved adaptation instructions. A move, ambiguous scan or lookup failure cannot start a retirement. Keeping a member locally clears the upstream and expiry. A returned member cancels expiry. The next successful online check after 14 days can move an unchanged retired installation to Trash and remove it from the lock. A missing fingerprint or any change to bytes, modes, links or ignored files blocks cleanup.
5. Plan preflight checks lock patches and reviewed file fingerprints before publication. Writes use the existing serialized journal and store history. A retry first resumes the pending plan, then recomputes from the resulting lock. After an interrupted expiry, a completed move to Trash stays complete. Only pending moves recheck the original file. Checks after a write are offline and cannot trigger another unattended write.

A local pack assembled from existing folders reviews every original, stages the full source and checks the set of entrances before any write. Copies with different full fingerprints require separate review. A change to an original, a new Git working tree, a plugin-owned destination or an occupied entrance invalidates the plan. Changes to a subscription and whole-pack switches recheck membership under the store writer.

## Per-agent adaptations

A variant is off, manually maintained, or explicitly authorized for repeated
adaptation. A confirmed adaptation plan binds the selected CLI, model, reasoning effort
and the digest of its private instructions to one skill and agent. A plain fork grants no
access. Stopping repeated adaptation revokes the authorization. Reset removes
the fork and its instructions.

Tool preferences are per CLI. An empty model or effort delegates that choice
to the CLI. The UI and the runner look up the same executable. Uninstalling
a tool disables its actions and keeps the saved selection visible. It cannot
redirect a request to another CLI. A one-off merge selection belongs to one
review and is captured before generation. Changing preferences cannot alter
an approved variant recipe. A canceled or superseded preview cannot publish
its result. Changing automatic merge settings invalidates the open automatic
preview. An explicit one-off request keeps its chosen tool. Model discovery reads local metadata or runs an explicit listing
request without sending a skill.

Only an update initiated by the app may run an authorized recipe. After a
clean three-way merge, the planner checks the recorded permission and prompt
before sending the merged document to the selected CLI. Missing or changed
instructions, conflicts and invalid results stop the entire skill update.
The planner rechecks the inputs and binds generated files to the same
preview, lock and journal as the base. Concurrent changes invalidate a stale
plan. Recovery reuses staged files and never calls the CLI again.

A pack imported from a GitHub folder retains its selected ref and repository-
relative folder. Its identity distinguishes that folder from a whole-repository
subscription. Discovery on the initial download and every membership check
starts inside that folder. Entry paths remain relative to the repository.
A missing or redirected folder stops membership changes. A link to SKILL.md
only matches that file's own folder. Legacy packs without a folder keep
repository-wide discovery.

A managed name can differ from the upstream name. The source, ref, relative
path and original name identify a member across repeated installs. The
installer reserves existing and incoming names before assigning a portable
pack prefix. A private copy carries the new name in both the folder and the
manifest. The source stays untouched. Git comparisons and three-way merges
use the same transformation for the baseline and new snapshots, cached
separately from the unmodified tree. Plugin copies track the original plugin
hash separately from the installed hash. A subscription with several paths for
one name follows the reviewed path. Ambiguous new members require review.
