#!/usr/bin/env bash
#
# ado-post.sh - the ONLY write path for the reviewbot skill.
#
# WHERE THIS IS ALLOWLISTED
#   On a pipeline agent, under the project's Build Service identity (the job's
#   System.AccessToken), and nowhere else. Never on a workstation. The whole
#   point of this file is that it is narrow enough to run unattended, which is
#   only true where nothing else can reach it.
#
# WHY THIS EXISTS AT ALL, rather than allowlisting a general write script, one
# that carries `vote`, `add-reviewer` and `status`. Allowlisting that to make an
# automated comment possible would also hand an unsupervised agent the
# reviewer's vote and the approvals gate. This script has no such verb to reach
# for. Blast radius is one comment on one pull request,
# enforced by the tool rather than by a rule in a markdown file.
#
# WHAT IT REFUSES, before any az call:
#   - a banner body carrying threadContext        (it cannot post inline)
#   - a body whose content lacks the footer marker (it cannot post prose that
#     does not identify itself as automated)
#   - a reply to a thread the bot did not author  (it cannot join a human
#     conversation)
#   - running at all without AZURE_DEVOPS_EXT_PAT (it cannot fall through to a
#     cached az login and post under a person's name)
#
# Same Git Bash requirement as ado-read.sh: MSYS_NO_PATHCONV, and az from
# PowerShell is not an alternative because the az.bat shim mangles --query
# braces.
#
# Env:
#   AZURE_DEVOPS_EXT_PAT     required. In the pipeline this is $(System.AccessToken), the
#                            build service's job token. No stored PAT.
#   REVIEWBOT_BOT_ID    required for `reply`. The build service's ADO identity guid.
#   REVIEWBOT_DRYRUN=1  print what would be posted and exit 0. No az call.
#   ADO_ORG, ADO_PROJECT     override the az devops defaults.

set -euo pipefail
export MSYS_NO_PATHCONV=1

API=7.1

# Every body this script posts must carry this string in its content. It is the
# visible attribution in the footer AND the idempotency marker the skill greps
# for on the next run. Changing it orphans every banner already posted, so a
# later run stops recognising its own work and comments again. Do not change it.
FOOTER_MARKER='reviewbot'

usage() {
  cat <<'EOF'
Usage: ado-post.sh <verb> [args]

  banner <repoId> <prId> <bodyFile|->              Post a top-level thread
  reply  <repoId> <prId> <threadId> <bodyFile|->   Reply to the bot's own thread

There is no vote verb, no add-reviewer verb and no status verb. That is
deliberate and is the reason this script can be allowlisted.

`banner` and `reply` take DIFFERENT body shapes.

`banner` body - a whole thread, comments WRAPPED in an array:
  {"comments":[{"parentCommentId":0,"content":"...","commentType":1}],"status":1}
It must NOT carry threadContext. A banner is top-level by definition.

`reply` body - a SINGLE comment object, NO array, no "status":
  {"parentCommentId":1,"content":"...","commentType":1}

Both bodies must carry the footer marker in their content.

A bodyFile of "-" reads the JSON body from stdin, which is what the unattended
pass uses. Every gate still applies. Nothing is written to disk.

Env: AZURE_DEVOPS_EXT_PAT (required), REVIEWBOT_BOT_ID (required for
reply), REVIEWBOT_DRYRUN=1, ADO_ORG, ADO_PROJECT.
EOF
}

# --- shared (twins of ado-read.sh) -------------------------------------------

az_project() {
  if [[ -n "${ADO_PROJECT:-}" ]]; then
    printf '%s' "$ADO_PROJECT"
  else
    az devops configure --list | sed -n 's/^project = //p' | head -1
  fi
}

org_arg() {
  if [[ -n "${ADO_ORG:-}" ]]; then printf -- '--org %s' "$ADO_ORG"; fi
}

winpath() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -w "$1"; else printf '%s' "$1"; fi
}

die() {
  echo "ado-post.sh $VERB: $1" >&2
  exit "${2:-1}"
}

need() {
  [[ -n "${2:-}" ]] || { echo "ado-post.sh $VERB: missing argument <$1>" >&2; usage >&2; exit 2; }
}

need_file() {
  need "$1" "${2:-}"
  [[ "$2" == "-" ]] && return 0
  [[ -f "$2" ]] || die "no such body file: $2" 2
}

# A bodyFile of "-" means the JSON arrives on stdin, and that is the path the
# unattended pass actually uses.
#
# It is here because staging a file first turned out to be the hardest part of
# the whole job. Claude Code refuses writes outside the session working
# directory, and its Write permission patterns did not match a Windows absolute
# path in any spelling tried: forward slash, backslash, or relative. Three live
# runs composed a correct banner and then died with nowhere to put it.
#
# Reading from stdin removes the problem rather than working around it. The body
# never touches the disk, which also suits a pass whose whole design is to keep
# no state.
#
# Every gate still applies. They run against the materialised copy below, not
# against the caller's claim about it, so "-" buys no exemption from the footer
# marker check or the inline refusal.
BODY=""
BODY_TMP=""
materialise_body() {
  if [[ "$1" == "-" ]]; then
    BODY_TMP=$(mktemp)
    cat > "$BODY_TMP"
    [[ -s "$BODY_TMP" ]] || die "body was read from stdin and was empty." 2
    BODY="$BODY_TMP"
  else
    BODY="$1"
  fi
}

# Never leave a composed banner lying in the temp directory.
cleanup_body() { [[ -n "$BODY_TMP" ]] && rm -f "$BODY_TMP"; return 0; }
trap cleanup_body EXIT

# --- gates -------------------------------------------------------------------

# Posting must never fall back to whoever happens to be logged in. Without an
# explicit PAT the az CLI would cheerfully use a cached `az login`, and the
# banner would appear under a real person's name.
require_pat() {
  [[ -n "${AZURE_DEVOPS_EXT_PAT:-}" ]] \
    || die "AZURE_DEVOPS_EXT_PAT is not set. Refusing to post - without it az would fall back to the cached login and comment as a person." 3
}

require_marker() {
  grep -q "$FOOTER_MARKER" "$1" \
    || die "body does not carry the '$FOOTER_MARKER' footer marker. Refusing to post unattributed text." 4
}

# A banner is top-level by definition. An automated pass that can anchor to a
# line is an automated pass that can bury a developer in inline comments.
refuse_inline() {
  ! grep -q 'threadContext' "$1" \
    || die "body carries threadContext. This script posts top-level banners only - it cannot post inline threads." 5
}

# The bot may only ever continue its own thread. Identity is checked by guid,
# not display name: a name is neither stable nor unique, and being wrong here
# means replying into a human conversation.
require_own_thread() {
  local repoId="$1" prId="$2" threadId="$3"
  [[ -n "${REVIEWBOT_BOT_ID:-}" ]] \
    || die "REVIEWBOT_BOT_ID is not set. Cannot confirm the target thread is the bot's own." 3

  # Note this fails closed. If the read itself errors - bad PAT, network gone -
  # author comes back empty and the reply is refused rather than attempted. A
  # blip reads as "cannot confirm", which is the safe way round.
  local q author
  q=$(printf 'value[?id==`%s`].comments[0].author.id | [0]' "$threadId")
  author=$(az devops invoke --area git --resource pullRequestThreads $(org_arg) \
    --route-parameters project="$(az_project)" repositoryId="$repoId" pullRequestId="$prId" \
    --api-version "$API" --query "$q" -o tsv 2>/dev/null || true)

  [[ -n "$author" && "$author" != "None" ]] \
    || die "thread $threadId not found on PR $prId, or it has no first comment." 6

  [[ "$author" == "$REVIEWBOT_BOT_ID" ]] \
    || die "thread $threadId was opened by $author, not the bot ($REVIEWBOT_BOT_ID). Refusing to reply into a conversation the bot did not start." 6
}

dry_run_out() {
  echo "DRY RUN - no az call made."
  echo "  verb   : $VERB"
  echo "  target : repo $1 / PR $2${3:+ / thread $3}"
  echo "  body   :"
  sed 's/^/    /' "${4:-$3}"
}

# --- verbs -------------------------------------------------------------------

v_banner() {
  need repoId "${1:-}"; need prId "${2:-}"; need_file bodyFile "${3:-}"
  materialise_body "$3"
  refuse_inline "$BODY"
  require_marker "$BODY"
  require_pat

  if [[ "${REVIEWBOT_DRYRUN:-}" == "1" ]]; then
    dry_run_out "$1" "$2" "" "$BODY"; return 0
  fi

  # An ADO write can time out after succeeding. A retry must be preceded by
  # re-reading the thread list, which is the skill's job, not this script's.
  az devops invoke --area git --resource pullRequestThreads $(org_arg) \
    --route-parameters project="$(az_project)" repositoryId="$1" pullRequestId="$2" \
    --http-method POST --in-file "$(winpath "$BODY")" --api-version "$API" \
    --query "{id:id,status:status}" -o json
}

v_reply() {
  need repoId "${1:-}"; need prId "${2:-}"; need threadId "${3:-}"; need_file bodyFile "${4:-}"
  materialise_body "$4"
  refuse_inline "$BODY"
  require_marker "$BODY"
  require_pat
  require_own_thread "$1" "$2" "$3"

  if [[ "${REVIEWBOT_DRYRUN:-}" == "1" ]]; then
    dry_run_out "$1" "$2" "$3" "$BODY"; return 0
  fi

  az devops invoke --area git --resource pullRequestThreadComments $(org_arg) \
    --route-parameters project="$(az_project)" repositoryId="$1" pullRequestId="$2" threadId="$3" \
    --http-method POST --in-file "$(winpath "$BODY")" --api-version "$API" \
    --query "{id:id}" -o json
}

# --- dispatch ----------------------------------------------------------------

VERB="${1:-}"
shift || true

case "$VERB" in
  banner) v_banner "$@" ;;
  reply)  v_reply "$@" ;;
  ""|-h|--help|help) usage ;;
  vote|add-reviewer|status|thread)
    echo "ado-post.sh: '$VERB' does not exist here, by design." >&2
    echo "This script posts a labelled banner and replies to its own thread. Nothing else." >&2
    echo "Voting and inline threads are for a human reviewer." >&2
    exit 2 ;;
  *) echo "ado-post.sh: unknown verb '$VERB'" >&2; usage >&2; exit 2 ;;
esac
