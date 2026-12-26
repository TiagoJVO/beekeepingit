# Review: <PR title>

<!--
Copy this file to `.reviews/pr-<number>.md` and fill it in, in the user's language. That folder is
ignored by Git: the document stays in the checkout where the work was done.
Plain, short sentences. Only the points a person must decide, as few as possible.
Delete these comments.
-->

[PR <number>](https://github.com/owner/repo/pull/number) · commit `<short sha>`

<Two to four sentences: what changes for whoever uses the app, why it is needed, and why a person
has to look at it.>

## 1. <The question to answer, in plain words>

<What changes here and what could go wrong, in one to three sentences.>

`<path/to/file>`

```diff
 <only the lines this point is about, copied from the real diff>
-<before>
+<after>
```

- <A note that helps to read these lines: what a name means, why it is done this way.>

**Recommendation:** <approve, or what to change, and why>

**Answer:**

<!-- A point may have several pieces of diff, each followed by its own notes. -->

## What the agents checked

- **Checked:** <tests, reviews, and what they proved>
- **Not checked:** <what nobody could prove, and how it will be known>
