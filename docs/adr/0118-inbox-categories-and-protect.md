# 0118: Inbox categories and Protect

## Status

Proposed (2026-12-09). Adds to ADR 0095 and brings back ADR 0046 decision 4. Wire: `protocol/PROTOCOL-v2.md`, `inbox-protect`, `inbox-unprotect`, `inbox-delete-category`.

## Context

- Routines publish many Read items. News from one Routine and work briefings from another look the same in the Inbox. The developer wants to see them apart and to delete the old ones of one kind without touching the other.
- `inbox-delete-older` (ADR 0095) removes every item older than N days. ADR 0095 left Protect out until a delete removed items the user wanted to keep.
- Every item a Routine makes already carries `routine` `{workspace, name}`, stamped by the host. The agent's output cannot name it.

## Decision

1. **A Routine may name a category**: `[routine.output] category = "News"` in `.muxa/routines.toml`. It is a free label of 1 to 32 characters with no control characters, matched exactly. The product names no category and never reads titles or Bot names to pick one.
2. **The host puts the category on the items**, as `category`. A new item gets its Routine's category. On each feed pass the host also gives every open and done item the current category of the Routine in its `routine`, so existing items follow when the user sets or changes one. Items of a Routine that no longer exists keep their last category. Items without `routine` (a capture, a Task, a talk) have none.
3. **`inbox-protect` and `inbox-unprotect`** set and clear `protected` (Unix seconds) on an open or done item. They change nothing else: not the order, not the Bot counts, not the `once` keys.
4. **Bulk deletes skip protected items.** `inbox-delete-older` skips them on the host, so an older app cannot remove them either. `inbox-delete-category {days, category}` deletes items older than `days` in one category; `""` is the items with no category. Both delete as ADR 0095 decision 2.
5. **`inbox-delete` still deletes a protected item.** The apps ask first. An older app that does not know Protect still deletes.
6. **Done items keep their limit.** The host keeps the newest 100 done items, protected or not, as ADR 0046 said: only a delete skips a protected item.
7. **The apps** show the category on each row as an outlined label under the Kind chip, in a color picked by a stable hash of the label from the theme's status colors (not failure red), and a lock when protected. The Kind chip stays: it says how to answer. A category bar above the list (All, each label, No category) shows the picked category, its counts and the way back; the title says `Inbox · <category>`. Kind and Workspace stay in the filter menu, and a strip shows them with a button to clear each. Show Done follows the filter. A new filter keeps the selected item while it shows, else selects the first that does. Delete Older asks for a scope (all, one category, no category) and an age (1, 3, 5, 7 or 30 days), and its count leaves out protected items.

## Consequences

- News and work briefings can be shown and cleared apart, and the user keeps what they protected.
- The category is a new optional field and a new request type, so older apps ignore it and an older host does not misread the scoped delete as a delete of everything. An older host answers the new requests with `bad-request` without the request's `id` (ADR 0095).
- A host rolled back to an older version drops `category` and `protected` on its next Inbox write, and refuses a `routines.toml` with `category`.
- A `routine-update` without `category` keeps it in the file, so an older app's edit does not remove it. `""` removes it.
- Alternatives not taken:
  - A category per Bot: one Bot may publish news and family events.
  - A fixed set of categories: the developer chose a free label.
  - A section per category: the Inbox stays one list in the user's order.
  - The category in place of the Read chip: it hides how to answer.
  - A list of categories in the host's Settings: more model, and a free label already does the job.
  - Categories as their own sidebar rows: one more level, and no phone form.
  - The category picker in the filter menu only (the first version): the picked category was hard to see and to clear.
  - Refuse `inbox-delete` on a protected item: an older app could not delete it and could not unprotect it.
  - Keep protected done items past 100: the developer chose ADR 0046's rule.
