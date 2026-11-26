---
name: reviewbot
description: Automated first-pass standards check on SQL pull requests in Azure DevOps. Posts one labelled banner comment per PR, checked solely against the team standards document in the repo, and never votes. Runs unattended on a schedule, and can be invoked by hand as "reviewbot", "run the quick pass" or "standards banner". NOT a human review: no performance analysis, no schema lookup and no vote.
---

# ReviewBot

An automated standards check that lands on a pull request within the hour of a push, tells the
developer the mechanical things immediately, and leaves the judgement calls for the human review.

**What makes this skill different from every other review skill: it checks one document and
nothing else.** No wiki pages, no per-site exceptions list, no performance checklist, no schema
lookup, no house conventions held in a config. Every finding is traceable to a section of a
document the developer can open and read for themselves. If a finding cannot be cited to a
section, it does not go in.

That constraint is the design, not a shortcut. An unsupervised reviewer with a broad remit raises
things it cannot defend; one confined to a published document can only say what the document says.

## What it is, and is not

| | |
|---|---|
| Posts | One top-level banner comment per PR, labelled as automated |
| Never posts | Inline threads. Replies to anyone else's thread |
| Never casts | A vote. Not even Approved on a clean PR |
| Never reads | Anything but the standards document and the diff: wiki pages, table DDL, any database |
| Identity | The project's Build Service identity, via the pipeline's job token. Never a person's `az login` |
| State | None on disk. The posted thread is the record |

The reviewer's own obligation is untouched. Their approvals-group vote stays outstanding, so a PR
is never unblocked by machine output and their queue still shows everything needing a human pass.

## Azure DevOps access

Two scripts in `scripts/`, and nothing else touches ADO.

- `ado-read.sh` - `prs`, `pr`, `changes`, `threads`, `file`, `tree`, `search`, `workitem`. GETs
  only, safe to allowlist. It returns each
  comment's author id, which this skill needs.
- `ado-post.sh` - `banner` and `reply`. **There is no vote verb, no add-reviewer verb and no
  status verb.** That absence is why the script can be allowlisted at all. It refuses a body
  carrying `threadContext`, a body missing the footer marker, a reply to a thread the bot did not
  author, and running without `AZURE_DEVOPS_EXT_PAT`.

**Run both from Git Bash.** They set `MSYS_NO_PATHCONV` themselves, which Git Bash needs or a
leading-slash repo path is rewritten into the Git install directory. Running `az` from PowerShell
is not an alternative, because the `az.bat` shim mangles the braces in a `--query`.

Environment the scheduled run needs. The pipeline in `pipeline/reviewbot.yml` sets it on the
build agent, so there is no stored PAT to create, rotate or expire:

```
AZURE_DEVOPS_EXT_PAT     the pipeline's job token, $(System.AccessToken). The build service needs
                         Read and Contribute to pull requests on each repo, and the job declares
                         each repo under `uses`
REVIEWBOT_BOT_ID    the build service's ADO identity guid, same value as config.botIdentityId
REVIEWBOT_DRYRUN=1  optional belt-and-braces: the script prints and makes no call
```

## Configuration

Load `reviewbot.config.json` from the working directory, then `.claude/`, then this skill
directory. First one found wins. Confirm which path loaded before doing anything.

`dryRun: true` means compose every banner, write it to the log, and post nothing. That is the
setting to run under until the output has been read for a week.

No credential lives in the config.

---

## The run

### 1. Build the candidate list

One call per configured repo:

```
scripts/ado-read.sh prs <repo.id>
```

Every active PR is a candidate, drafts included when `config.includeDrafts` is true.

**Then drop anything older than `config.maxPrAgeHours`**, measured from the PR's `created` field to
now. This runs first, before the thread check, because it needs no API call at all: the creation
date is already in the `prs` response.

This is what stops the pass ever working through a backlog. The point of it is a first opinion
within the hour of a PR being raised, and a machine comment arriving on somebody's year-old PR is
not that. Without it, a first run against a repo with a backlog would comment on a dozen
year-old PRs at once.

Two things follow from measuring **creation**, not last push, and both are deliberate:

- A PR raised three days ago and pushed to this morning gets nothing. The pass is a greeting, not
  a watchdog.
- On a quiet week the pass has nothing to do and posts nothing. That is the expected state, not a
  fault. Do not widen the window to find work.

There is still no reviewer filter beyond the skips in step 2 - within the window this pass
comments on everything, which is safe precisely because it never votes.

### 2. Skip anything already done - before fetching a single file

For each candidate, one call:

```
scripts/ado-read.sh threads <repo.id> <prId>
```

**One banner per pull request, for the life of that pull request.** If the PR already carries a
banner from this pass, skip it entirely and move on. Do not compare SHAs, do not compose a delta,
do not reply. A PR that has been bannered is done.

A thread counts as this pass's own if **either** test passes:

1. its first comment's `authorId` equals `config.botIdentityId`, **or**
2. any of its comments contains `config.footerMarker`.

Either is sufficient, and the second is the one that matters. `botIdentityId` is a guid that can be
wrong, and if it is wrong the first test never matches and the pass comments on every PR on every
run. The footer marker is text the pass wrote itself, so it matches whatever the identity turns out
to be. Never drop the marker test because the guid "should" be right.

**Skip a PR the reviewer has already reviewed, too.** If any thread's first comment has `authorId`
equal to `config.reviewerIdentityId` and a `commentType` of `text`, the human has been there and
the mechanical pass has nothing useful to add. Restating a month-old human review back at the
author is worse than saying nothing.

`commentType` is load bearing in that test. ADO raises `system` threads in the reviewer's own name
when they are added to a PR or cast a vote, so matching on author alone would count a vote as a
review. Only a `text` comment is a person actually saying something.

The test is about the reviewer's comments, not their vote. A vote on its own is not enough to skip
on: it may be an approval on a PR nobody wrote a word about, and the mechanical asks are still
worth making there.

This gate is what keeps a quiet run cheap, and it is the only thing standing between a scheduled
job and a developer's inbox. It must run before any file fetch and before the standards document is
read. A run with nothing to do costs one `prs` call per repo plus one `threads` call per open PR,
and reads no file at all.

The cost of one banner per PR is that a developer who pushes a fix gets no second opinion from the
pass. That is deliberate. The human review covers the second round, and a machine that comments
again every time a branch moves is the failure mode this rule exists to prevent.

**It also means the one banner has to say everything worth saying, first time.** There is no second
pass to fall back on, so never hold a finding over for a later round that will not come. Step 5 is
explicit about the case where this bites hardest: a PR that cannot have built still gets the full
checklist, because stopping at the build tell would spend the only comment the PR ever gets on a
single finding.

### 3. Check the standards document is current

Only once at least one PR needs reviewing. One call:

```
scripts/ado-read.sh tree <standards.repoId> <devSha> /docs
```

The `id` field for `/docs/SQL-Standards.md` is the blob SHA. Fetch the document body with
`ado-read.sh file` and hold it for the run. Record both the blob SHA and the "last updated" date
from the document's own header - both go in every footer.

Checking on every run rather than daily is deliberate: it costs almost nothing, and a standards
change pushed at 11:00 applies at the next run rather than the next day.

### 4. Read the changed SQL

```
scripts/ado-read.sh changes <repo.id> <prId>
scripts/ado-read.sh file <repo.id> <srcSha> <path>
```

Changed `.sql` files only. Where a file was edited rather than added, fetch the target-SHA copy
too, so a finding can be confined to lines the author actually changed.

The target-SHA copy is still needed under the two whole-file rules in step 5, and for a different
reason: it is how you tell a pre-existing inline comment from one this change introduced, which
decides how the ask is worded rather than whether it is raised.

Filter the change list properly, because most of what comes back is not reviewable:

- Keep paths ending exactly `.sql`. That excludes `.sqlproj`, which is a project file, not an
  object, and appears on nearly every PR.
- Drop build output and infrastructure - anything under `bin/`, `obj/` or `_Output_Dacpacs/`, and
  `.gitignore`, `.yml`, `.dacpac`, `.dll`, `.pdb`, `.user`.
- **A deleted file comes back with `"path": null`.** Skip those without dereferencing them.

**If nothing reviewable survives the filter, skip the PR silently - post no banner at all.** A
"standards check found nothing" comment on a PR that changes only `.sqlproj` files and build
output is pure noise. The clean-PR banner in step 6 is for a PR that *did* change SQL and passed, which is a
different thing from a PR with no SQL in it.

### 5. Check it against the document

Work the changed code against the document. For a new or edited procedure, its `### New
procedure` checklist is the rubric and covers header block, naming, SSDT structure, SET options,
error handling, parameters, query hygiene, comments, and build & deploy. Tables and databases have
their own checklists.

Use **the document's own severity words** - `blocker`, `fix`, `minor`, defined in its header. Do
not import a scale from anywhere else.

The build gate is not a separate step here. It falls out of the document's `### SQL projects
(SSDT)` section, which already calls a literal cross-database name a blocker and covers
`CREATE OR ALTER` and Script-As boilerplate.

**A build tell is a blocker to report, never a reason to stop.** Raise it first, then work the rest
of the checklist anyway and report everything in the one banner.

This matters more here than it would in a human review. The pass gets **one banner per PR for the
life of that PR**, so stopping at the build tell spends the only comment it will ever make on a
single finding, and the standards review never happens at all: the developer fixes the build,
pushes, and step 2 skips the PR forever after. A banner saying only "this cannot have built" is
therefore not a partial review, it is the whole review, and it leaves every real finding unsaid.

The objection to carrying on is that line numbers and structure may shift once the file is fixed.
That is true and it is worth saying inside the banner, in one line, rather than withholding the
findings. Word the rest as "once the structure is sorted, these also apply", and do not restate
anything that the build fix itself will obviously resolve.

If the file is so mangled that the SQL cannot be read at all, say that and stop. That is a
different case from a file that reads perfectly well and simply would not deploy.

**Diff only, no schema lookup.** Every finding must be settleable from the changed file plus the
document. "This proc has no header block" is in scope. "This index does not cover that predicate"
is not, because it needs DDL this pass does not fetch. That boundary is what keeps a quick pass
quick, and what leaves the judgement calls where they belong.

### Two rules that apply to the whole file, not just the diff

Findings otherwise stop at the lines the author changed. **These two do not**, by explicit
instruction, and they are the only two:

1. **Commented-out code.** Anywhere in a file this PR touches, ask for it to be stripped.
2. **Inline `--` comments.** Anywhere in a file this PR touches, ask for them as block `/* */`.

Both are already in the document under General > Comments, so they are cited the same way as
anything else. What changes is only the scope: a file being in the PR at all is enough.

**Keep this proportionate, because a legacy proc can carry dozens.** Do not list fifty lines.

- Up to three of a kind: list them with line numbers, as normal.
- More than three: one finding, a count, and the line numbers grouped, for example "inline `--`
  comments at 14, 22, 31, 40-44, 87 and 11 others". Name the file once, not per line.
- Say plainly which of them are pre-existing rather than from this change. An author who wrote
  none of it should be told that, so the ask reads as tidying rather than an accusation.

If a file is wall-to-wall inline comments and stripping them is a day's work, say so and let the
reviewer decide. A finding that nobody can act on is noise, and this pass has one banner to spend.

### 6. Post one banner

Fixed structure. Findings grouped by the document's severity words, each naming the section it
comes from:

```
**Automated standards check** - not a human review. <reviewer> picks this PR up once this
thread is resolved.

Checked 2 files against the team SQL standards. 3 items.

**Blocker**
1. `usp_UpdateOrder.sql:118` - inline `--` comment. Block `/* */` only.
   (General > Comments; New procedure checklist)

**Fix**
2. `usp_UpdateOrder.sql:42` - `SET NOCOUNT ON` alone, but the proc opens an explicit
   transaction at line 380. Needs `SET XACT_ABORT, NOCOUNT ON`.
   (New procedure checklist > SET options)
3. `usp_GetOrders.sql:1` - no header block before the SET options.
   (General > Header blocks)

**Minor** - none.

Sort these, or reply saying why one does not apply, then resolve this thread. <reviewer>
starts his review after that.

This pass only checks the standards document, and only the lines you changed. It does no
performance review and does not look at table definitions, so it is not a substitute for
review. No vote has been cast.

_Automated standards check via reviewbot  |  PR `a1b2c3d4`  |  standards `e5f6a7b8`
(docs/SQL-Standards.md, last updated 2026-01-01)_
```

**On the "resolve this thread" line.** It is the one sentence in the banner that makes a claim about
somebody else's behaviour, so it has to stay true. It is a soft gate and nothing more: this pass
never votes, so a PR is never actually blocked by machine output, and resolving a thread in ADO is
one click that requires no change to the code. What the line buys is an acknowledgement and a place
to disagree, not a fix.

Say "reply saying why one does not apply" and keep it. The pass is confined to one document and
will sometimes be wrong about intent, and a developer given no way to push back learns to resolve
without reading.

On a clean PR the wording still holds, and it reads oddly if the sentence lists asks that are not
there. Use the clean-PR form instead: the pass found nothing, and the thread is resolved to
acknowledge it, not to action it.

Write the body with the **Write tool** into `config.logDir`, then hand the script its path:

```
scripts/ado-post.sh banner <repo.id> <prId> <logDir>/banner_<prId>.json
```

Getting the body to the script was the single hardest part of standing this up, so the two routes
and their failure modes are worth knowing before improvising a third.

**Use the Write tool, not a shell redirect or a heredoc.** The Bash tool's static guard rejects any
command containing a brace next to a quote, reading `{"comments":` as a brace expansion. That kills
`cat > file <<'EOF'`, `echo '{...}' >`, and piping a heredoc into the script's `-` stdin form alike.
The guard is doing its job; do not encode, escape or split the JSON to slip past it. That is
circumventing a safety control, and a run that does it has stopped being trustworthy.

**The script's `-` stdin form still works** where the body can be got to it without a heredoc, for
instance `... banner <repo.id> <prId> - < somefile.json`. It is the right choice for a human
running the skill by hand. It saves nothing for the scheduled pass, which has to produce the file
either way.

Every refusal applies whichever route is used: the footer marker check, the inline refusal and the
PAT requirement all run against the body that actually arrived.

**If the write is refused, stop and report it.** Do not try other paths hunting for one that is
permitted, and do not fall back to `az` directly. A banner that cannot be staged is a banner that
does not get posted, and that is the correct outcome.

**Keep the whole banner ASCII.** The first live banner went out with a middle dot rendered as
`Ã‚Â·`, because `az --in-file` reads the body in the machine's ANSI codepage rather than UTF-8, so a
UTF-8 file is double-encoded on the way out. The same behaviour that broke reading file content
breaks writing comment content. Use `|` or `-` as separators, never a middle dot, an en dash or a
smart quote.

Where the changed SQL itself carries a non-ASCII character and a finding has to quote it, escape
it in the JSON body as `\uXXXX`. JSON escapes are plain ASCII, so they survive the trip intact and ADO
renders the right character at the other end.

**The footer is load-bearing.** It is the visible attribution and the idempotency marker, and the
write script refuses any body without it. Keep it visible rather than an HTML comment - ADO strips
those, and a marker that silently stops matching means every run comments again.

**A clean PR still gets a banner**, one line saying the standards check found nothing, with the
same footer. Silence is ambiguous; the developer needs to know it ran.

Its closing line is the acknowledgement form, since there is nothing to sort:

```
Nothing to action. Resolve this thread and <reviewer> will pick the PR up.
```

### 7. There is no re-run

A PR that already carries a banner is finished as far as this pass is concerned. Step 2 skipped it
before any file was fetched, so there is nothing to do here.

The `reply` verb still exists on the write script, and is still guarded by the author check, but
the scheduled pass does not use it. It is there for a human running the skill by hand who has a
specific reason to add to the pass's own thread. **A scheduled run must never reach for it.** The
moment a machine starts appending to its own thread on every push, a busy PR collects a column of
bot comments, which is precisely what this pass is meant not to do.

### 8. Report, and carry on past failures

**The run report is the final message of the session, and that is the record.** The scheduled run
is a pipeline step, so stdout is captured in the build log and kept. Say which config loaded, how
many PRs were considered, what each was skipped for, and every thread id posted.

Writing a log file is optional and best-effort. If a write is refused, say so once in the report
and carry on: a refused log must never stop a banner that would otherwise have posted. Do not try
other paths looking for one that is permitted.

One bad PR must not sink the rest. Note the failure, move to the next, and never post a partial
banner.

---

## Hard prohibitions

This is where an unsupervised reviewer does damage. Every one of these is here because the
equivalent mistake has already been made and cost somebody a commit.

1. **No vote, and no add-reviewer.** The script has no such verb; do not reach for `az` directly.
2. **No inline threads.** Banner only.
3. **Never reply to a thread the bot did not author.** The script checks by identity guid.
   A scheduled run replies to nothing at all, including its own threads. See step 7.
4. **One banner per PR, ever.** If step 2 finds this pass's own thread already on a PR, by author id
   or by footer marker, that PR is finished. No second banner, no delta, no "the branch has moved"
   follow-up. A machine that comments again every time somebody pushes is the thing this whole
   design is trying not to be.
5. **Nothing that is not in the document.** If a finding cannot be cited to a section, it does not
   go in. This is the single rule that does the most work - a missing-semicolon ask once reached a
   developer and cost them a commit, on the strength of a rule that exists in nobody's standards.
6. **Nothing on code the author did not change**, with exactly two exceptions. Review comments
   cover the diff. The exceptions are **commented-out code** and **inline `--` comments**, which
   are raised anywhere in a changed file whether or not the author touched those lines. See
   "Two rules that apply to the whole file" in step 5. Do not invent a third exception.
7. **Merge conflicts are never a finding.** The author hits them and resolves them.
8. **No claims about data.** This pass cannot run SQL. Row counts, nullability, leading zeros,
   collisions, cardinality and selectivity are all unknowable from here. A column being nullable
   tells you what it permits, not what it holds. Defer every one of these to the human pass and
   say nothing.
9. **No invented code snippets.** Quote the document's wording. A snippet handed to an author is a
   claim, and an untested one has already put a defect into a branch.
10. **Read the document's scoping, do not skim it.** Two of its rules are narrower than they first
   look and both have produced wrong asks: the square-brackets rule targets only names that
   *require* brackets to parse, and the error-handling section explicitly exempts read-only and
   single-statement procs from needing a CATCH.

## Where the rest of the review lives

This skill is deliberately small. Anything it defers to (performance, index fit, type-mismatch
joins, site-specific rulings, the single vote) belongs to the human reviewer, who is the only
one who votes.
