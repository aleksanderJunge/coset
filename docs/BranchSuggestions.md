# Bring one proof back for review

Start with two disposable writers sharing a copy of the Example Paper. For a self-contained test, run the commands below. Both writers and the relay run on this Mac.

1. Start on `main`. Create `proof` in **File → Live Branches**. Leave one writer on each branch.
2. In `sections/counting.tex` on `proof`, shorten the proof following `\label{thm:lagrange}` and independently change an exercise. On `main`, expand the opening paragraph in that file.
3. On `main`, open **Live Branches → Compare…** beside `proof`. Click **Lagrange’s theorem**. **Result** shows the new introduction, the shorter proof and the original exercise. Cancel once to check the editor, then reopen the comparison.
4. Choose **Suggest on main**. Ask “Can we spell out the inverse map here?” in the discussion. A reviewer can join `main` to reply. Changes made later on `proof` leave this proposal alone. Compare **Original** and **Proposed**. Only acceptance changes the approved text and its file. Undo in the affected tab to reverse the acceptance. Use **Back to writing** to return to the starting tab.
5. Repeat with a new argument on the child. Have another writer on `main` add a paragraph above the proof while the comparison is open. The passage still maps. If the other writer rewrites the proof instead, the stale submission stops. **Refresh** shows **Both drafts changed this passage**. Inspect **Common original** and **Result**. Choose **Keep main** or explicitly propose the other wording. Rejection leaves the approved paper alone.

## Scope

- Compare a direct child from its open parent. Only text files present at the fork and on both tips participate. Renames follow file IDs. No file operation, binary, pending suggestion or discussion is imported.
- The sheet is a private snapshot. The folder service rechecks the selection on submission. A received change never silently replaces the text being read. Offline comparisons use downloaded history. Missing history requires finishing sync.
- Intervening parent edits can split a proof into several safe passages. Large replacements, overlapping pending changes and ambiguous surrounding rewrites require manual review. Grouping uses ordinary text boundaries and simple proof delimiters. It does not interpret TeX macros.
- One proposal uses the normal 64 KiB limit on each side. Reopening or retrying the same change cannot create another pending or accepted copy. Existing review and undo rules still apply. If disconnected writers independently start the same thread, review the converged thread before continuing a discussion.

## Local checks

```sh
scripts/build.sh --tests
COSET_TEST_COMPARISON=1 scripts/qa.sh --integration
python3 -B tests/branches.py
scripts/check.sh
```

The focused check uses the bundled paper, disposable accounts and the loopback relay. The full integration test also exercises local Git. Its capture directory is under the QA home printed by the script. To verify an upgrade, set `COSET_TEST_082_HELPER` to an absolute path to a disposable v0.8.2 test helper before running the full check.
