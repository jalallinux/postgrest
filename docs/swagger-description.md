# PostgREST Query Syntax

PostgREST filters use the following syntax:

`column=operator.value`

> **Important:** Do not pass raw values to filter parameters. Always include the appropriate operator prefix.

| Operator | Description                       | Example                   |
| -------- | --------------------------------- | ------------------------- |
| `eq`     | Equal                             | `id=eq.<uuid>`            |
| `neq`    | Not equal                         | `status=neq.deleted`      |
| `gt`     | Greater than                      | `age=gt.18`               |
| `gte`    | Greater than or equal             | `age=gte.18`              |
| `lt`     | Less than                         | `age=lt.65`               |
| `lte`    | Less than or equal                | `age=lte.65`              |
| `like`   | Pattern matching                  | `title=like.*test*`       |
| `ilike`  | Case-insensitive pattern matching | `title=ilike.*test*`      |
| `in`     | Match any value in a list         | `status=in.(open,closed)` |
| `is`     | NULL / boolean check              | `deleted_at=is.null`      |

### Example

❌ Incorrect:

`id=430a41e8-7ff0-445f-a000-0ab4f6b8e066`

✅ Correct:

`id=eq.430a41e8-7ff0-445f-a000-0ab4f6b8e066`

For Swagger query fields, enter the **operator and value**, for example:

`eq.430a41e8-7ff0-445f-a000-0ab4f6b8e066`
