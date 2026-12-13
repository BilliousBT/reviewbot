# I Got Fed Up of Code Reviews, So I Built a Bot

Slides for a talk on ReviewBot: how repetitive SQL code review comments led from a chat window, to a Claude Code skill, to a bot that does the mechanical checks. A person still reviews the code afterwards.

## The code

ReviewBot checks new SQL pull requests in Azure DevOps against one standards document and posts a
single comment. It never votes, so a person still reviews the code afterwards.

| Path | What it is |
|---|---|
| `skill/SKILL.md` | The spec. A Claude Code skill, and the whole behaviour of the bot |
| `skill/scripts/ado-read.sh` | Read-only Azure DevOps calls (GETs only) |
| `skill/scripts/ado-post.sh` | The only write path. Posts a banner. It has no vote verb |
| `skill/reviewbot.config.example.json` | Copy to `reviewbot.config.json` and fill in |
| `pipeline/reviewbot.yml` | The scheduled pipeline that runs it unattended |
| `runner/` | The working directory and permission allowlist for that run |
| `docs/SQL-Standards.md` | An example standards document. Replace it with yours |

It runs `claude -p` from an Azure DevOps pipeline, so you need Claude Code, the Azure CLI with the
`azure-devops` extension, and Git Bash. Leave `dryRun` true in the config until you have read a
week of its output.

**Status.** The two scripts have been syntax-checked and their refusals tested offline: no vote
verb, no inline body, no footer marker, no token, and the dry run. The pipeline and the skill are
a scrubbed copy of a setup that runs for real, but this public copy has not been run end to end
against a live Azure DevOps organisation.

## View

Open `index.html` in a browser. No install, no build.

| Key | Action |
|---|---|
| Arrows, space | Next and previous slide |
| `o` | Slide overview |
| `n` | Speaker notes |
| `t` | Light and dark theme |
| `f` | Fullscreen |

Ctrl+P prints one slide per page, or saves a PDF.

## Credits

- Proofread and edited by Durva Chobe.
- Starting point: Chrissy's talk at Data Céilí and 8KB,
  <https://www.youtube.com/watch?v=4ClKmfHJrww>.
- Photos from StockSnap, all CC0: Bango Renders (`paper-notes.jpg`), Christina Morillo
  (`woman-developer.jpg`, `developer-discuss.jpg`) and LinkedIn Sales Navigator (`thinking-man.jpg`).
  The robot drawings are original.
- The EIGHTKB logo (`assets/eightkb-logo.png`) belongs to EIGHTKB and is used with their
  permission. It is not covered by the licence below.
- The error handling example in `docs/SQL-Standards.md` is inspired by Erland Sommarskog's articles on
  error and transaction handling.

## Licence

Code is MIT, see [LICENSE](LICENSE). Slides and text are
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
