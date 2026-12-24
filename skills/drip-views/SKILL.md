---
name: drip-views
description: Author declarative ViewSpecs for custom layouts, label conventions, subtree slices, and evidence queues.
---

# Author workflow views

Keep workflow vocabulary in labels, ViewSpecs, and skills. The same graph can support an intake board, a project DAG, and an evidence queue. Use the target ViewSpec below as the contract for this checkout.

```json
{
  "layout": "board",
  "group_by": "status",
  "columns": ["todo", "in-progress", "in-review", "done"],
  "filter": {"labels": {"team": "import"}},
  "under_node": "DRIP-42",
  "has_schema": "proof@1",
  "sort": [{"by": "key", "direction": "asc"}]
}
```

- Pick `board` for grouped columns, `list` for a backlog or queue, `dag` for dependencies, or `feed` for activity.
- Set `group_by` to a label key and `columns` to the ordered label values the board displays. Include an appropriate column for each status the team expects to see.
- Put label filters in `filter` (singular). `under_node` selects the root and its `parent_of` descendants. `has_schema` selects nodes carrying the exact schema version. Combine these constraints to narrow the authorized projection.
- Use `sort` for deterministic display order. End with a stable key if earlier sort fields can tie.

The example shows work in one subtree with a submitted proof. For an active-work board, omit `has_schema`. The presence of a proof says only that evidence was submitted. Use a review decision to record acceptance.

Agree on the label meanings and transitions in a skill or team decision. For instance, a worker sets `status=in-review` at handoff and a reviewer sets `status=done` after acceptance. Claims, dependency completion, and capability checks still come from the kernel.

Save the spec with an identity holding `manage_views`. A save records `ViewSaved`. Compare the web rendering with `drip view run <slug>` using the same identity and event state. Check a matching node, an excluded node, a missing label, and a viewer with narrower access. A view can narrow visibility inside a capability's scope.
