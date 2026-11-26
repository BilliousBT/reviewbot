# ReviewBot runner

This directory is the working directory for the unattended `reviewbot` run on the pipeline agent.
The pipeline stages it from the repo on every run. Edit it in the repo, never in place on the agent.

The job is one thing only: post a labelled, automated first-pass standards banner on active SQL
pull requests, checked **solely** against the standards document named in the config.

## What runs here

`claude -p "reviewbot"`, invoked by `pipeline/reviewbot.yml`. The skill lives in
`$CLAUDE_CONFIG_DIR/skills/reviewbot/` and carries the whole spec. Read it before changing
anything here.

## Hard boundaries

These are enforced by `.claude/settings.json` and by `ado-post.sh` itself, not by good
intentions. They are restated here so a session working in this directory knows the shape of the
job it is in.

- **Two scripts reach Azure DevOps.** `ado-read.sh` for GETs, `ado-post.sh` for the banner and for
  replies to the bot's own thread. Nothing else is allowlisted, and an unlisted tool in headless
  mode is denied outright rather than prompting.
- **No vote, ever.** No `add-reviewer`. The write script has no such verb to reach for.
- **No inline threads.** One top-level banner per PR.
- **Never reply to a thread the bot did not author.** The script checks the author id and fails
  closed if it cannot read the thread.
- **Nothing outside the standards document.** No other rulebook, no schema lookup, no database
  connection. A finding that cannot be cited to a section of that document does not go in.
- **Nothing on code the author did not change**, and **merge conflicts are never a finding**.

## This is not the human review

ReviewBot removes the mechanical, repetitive comments. A person still reviews the code
afterwards: logic, performance, design, intent, and the vote.

## State

None. The posted thread is the record. The pipeline log is the run log. Do not add a state file,
a queue file, or a drafts tree.
