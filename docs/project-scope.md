# Project skill switches

A global lock entry owns the source. For each agent, its switch can be off,
global, or active in one or more registered projects. A project stores a
relative entrance and the identities of its project and Git roots. Legacy
project installations keep their independent receipts and update flow.

The preview switches off an active global entrance before activating a project.
Enabling global removes that agent's registered project entrances first. Each
physical project entrance has a single owner. Other agents that read the same
directory appear in the preview. An existing copy at that entrance blocks a
second owner. Switching modes replaces only a matching link or a copy with its
recorded fingerprint. The default mode adds one literal, anchored rule in a
Tackroom block in Git's local exclude file. A copy or removal clears that rule.

The writer validates every affected project, entrance and lock delta before
writing. A journal step may move from the reviewed entrance through an empty
path to the desired entrance, then reconcile its Git rule. Replay accepts these
states, rechecks the project and verifies already completed steps. The writer
publishes lock changes and history after the entrances and rules are in place.
Plans prepared concurrently against an older lock must fail before mutation.
When the stored skill has advanced beyond an independent project copy, the plan
preserves that copy in local history before removing its entrance. Undo reads
the archived bytes only if their full fingerprint still matches the receipt.
A changed project copy remains in place and blocks the operation.

Project registration changes acquire the same store writer as these plans.
They compare the saved list with the list originally shown, and validate
affected projects against the current lock and any pending scope changes.
Either a removal wins and a concurrent activation fails registration checks,
or activation wins and the project stays registered until it is switched off.
