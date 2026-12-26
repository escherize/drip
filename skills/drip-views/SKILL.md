---
name: drip-views
description: Author declarative ViewSpecs for custom layouts, label conventions, subtree slices, and evidence queues.
---

# Author workflow views

Keep workflow vocabulary in labels, ViewSpecs, and skills. The same graph can support an intake board, a project DAG, and an evidence queue.

```json
{
  "slug": "import-proofs",
  "title": "Import Proofs",
  "layout": "board",
  "stream": "DRIP",
  "group_by": "status",
  "columns": ["priority", "area"],
  "filter": ["team=import"],
  "under_node": "DRIP-42",
  "has_schema": "proof@1",
  "sort": ["number"],
  "ready_only": false
}
```

- Only `slug`, `title`, and `layout` are required. An `under_node` must exist when you save the view.
- Pick `board` for grouped columns, `list` for a backlog or queue, `dag` for dependencies, `agents` for delegation, or `log` for activity.
- Set `group_by` to a label key (boards group by it, with `status` ordered `backlog`, `todo`, `in-progress`, `in-review`, `done`, `cancelled`) and `columns` to the label keys that matter to readers. `drip view SLUG --json` returns whole issues, so read a column from the row's `labels`.
- Put label predicates in `filter` (`key=value`, `key!=value`, `key?`, or `!key`). `under_node` selects the root and its `parent_of` descendants. `has_schema` selects nodes carrying the exact schema version. Set `ready_only` to `true` for the Ready Frontier. Combine these constraints to narrow the authorized projection.
- Use `sort` (`number`, `title`, `created`, `updated`, `priority` (urgent first, no priority last), or `label:<key>`, with a leading `-` for descending) for deterministic display order. End with `number` if earlier sort fields can tie. Cancelled issues always come last in a list or column.

The example shows work in one subtree with a submitted proof. For an active-work board, omit `has_schema`. The presence of a proof says only that evidence was submitted. Use a review decision to record acceptance.

Agree on the label meanings and transitions in a skill or team decision. For instance, a worker sets `status=in-review` at handoff and a reviewer sets `status=done` after acceptance. Claims, dependency completion, and capability checks still come from the kernel.

Save the spec with `drip view --save FILE` and an identity holding `manage_views`. A save records `ViewSaved`. Compare the web rendering with `drip view <slug>` using the same identity and event state. Check a matching node, an excluded node, a missing label, and a viewer with narrower access. A view can narrow visibility inside a capability's scope.
