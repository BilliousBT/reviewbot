#!/usr/bin/env bash
#
# ado-read.sh - read-only Azure DevOps access for the reviewbot skill.
#
# v_threads returns each comment's author *id* as well as the display name.
# ReviewBot identifies its own threads by bot identity guid, not by display name.
#
# Every call here is a GET against the Azure CLI (`az` plus the azure-devops
# extension). Nothing in this file mutates a pull request, so it is safe to
# allowlist wholesale. The single write path lives in ado-post.sh.
#
# Org and project default to whatever `az devops configure` holds. Override per
# call with the environment:
#   ADO_ORG=https://dev.azure.com/YourOrg
#   ADO_PROJECT=YourProject
#
# Run this from Git Bash. MSYS_NO_PATHCONV is exported below because Git Bash
# otherwise rewrites a leading-slash repo path ("/Stored Procedures/x.sql") into
# a Windows path under the Git install directory, and the API then 404s on it.
# Running az from PowerShell instead is not a fix - the az.bat cmd shim mangles
# the braces in a --query projection.

set -euo pipefail
export MSYS_NO_PATHCONV=1

API=7.1

usage() {
  cat <<'EOF'
Usage: ado-read.sh <verb> [args]

  prs <repoId>                     Active PRs with reviewers and votes
  pr <prId>                        One PR: status, SHAs, refs, author, reviewers
  changes <repoId> <prId>          Files changed, with change type
  threads <repoId> <prId>          All threads with their comments (incl. author id)
  file <repoId> <sha> <path> [out] File content at a commit (stdout, or to a file)
  tree <repoId> <sha> <folder>     Files under a folder at a commit
  search <text> [repo] [top]       Code search across the project
  workitem <id>                    Work item title, state, type

Env: ADO_ORG, ADO_PROJECT override the az devops defaults.
EOF
}

# --- shared -----------------------------------------------------------------

az_project() {
  if [[ -n "${ADO_PROJECT:-}" ]]; then
    printf '%s' "$ADO_PROJECT"
  else
    az devops configure --list | sed -n 's/^project = //p' | head -1
  fi
}

# Emitted unquoted at the call site so it expands to nothing when unset.
org_arg() {
  if [[ -n "${ADO_ORG:-}" ]]; then printf -- '--org %s' "$ADO_ORG"; fi
}

# Minimal JSON string escaping, for the one verb that builds a request body.
# Backslash first, or it double-escapes the quotes it just added.
json_escape() {
  printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

# There is deliberately no python here any more. This script used to probe for
# an interpreter to decode file content, which made it depend on something the
# pipeline agent did not have: `py` was present there, passed a `-c pass` probe, and
# then died with a bare segfault on any real script. Nothing in this file needs
# an interpreter now.

# az is a native Windows build and cannot resolve an MSYS path such as
# /tmp/tmp.abc, which is what mktemp hands back under Git Bash. Anything given
# to --in-file, or to python, goes through here first.
winpath() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -w "$1"; else printf '%s' "$1"; fi
}

# Organisation URL, trailing slash stripped. Needed because the `file` verb goes
# straight at the REST API rather than through az. See v_file for why.
org_url() {
  local u
  if [[ -n "${ADO_ORG:-}" ]]; then
    u="$ADO_ORG"
  else
    u=$(az devops configure --list | sed -n 's/^organization = //p' | head -1 | tr -d '\r')
  fi
  [[ -n "$u" ]] || { echo "ado-read.sh: no organisation URL. Set ADO_ORG or run az devops configure." >&2; exit 3; }
  printf '%s' "${u%/}"
}

need() {
  if [[ -z "${2:-}" ]]; then
    echo "ado-read.sh $VERB: missing argument <$1>" >&2
    usage >&2
    exit 2
  fi
}

# --- verbs ------------------------------------------------------------------

# Active PRs, with the full reviewer array. The CLI returns votes here, which
# the REST list endpoint does not - so one call per repo classifies every PR and
# no per-PR get is needed to build the queue.
v_prs() {
  need repoId "${1:-}"
  az repos pr list --repository "$1" --status active $(org_arg) \
    --query "[].{id:pullRequestId,title:title,author:createdBy.displayName,created:creationDate,isDraft:isDraft,src:sourceRefName,tgt:targetRefName,srcSha:lastMergeSourceCommit.commitId,reviewers:reviewers[].{name:displayName,id:id,vote:vote,isContainer:isContainer}}" \
    -o json
}

v_pr() {
  need prId "${1:-}"
  az repos pr show --id "$1" $(org_arg) \
    --query "{id:pullRequestId,status:status,title:title,author:createdBy.displayName,created:creationDate,closed:closedDate,isDraft:isDraft,src:sourceRefName,tgt:targetRefName,srcSha:lastMergeSourceCommit.commitId,tgtSha:lastMergeTargetCommit.commitId,repo:repository.name,repoId:repository.id,autoComplete:autoCompleteSetBy.displayName,description:description,reviewers:reviewers[].{name:displayName,id:id,vote:vote,isContainer:isContainer},workItems:workItemRefs[].id}" \
    -o json
}

# Changed files come from the latest iteration's change set. Note this returns
# paths and change types only, not diffs - fetch each side with `file` at the
# source and target SHAs and diff locally.
v_changes() {
  need repoId "${1:-}"; need prId "${2:-}"
  local proj iter
  proj=$(az_project)
  iter=$(az devops invoke --area git --resource pullRequestIterations $(org_arg) \
    --route-parameters project="$proj" repositoryId="$1" pullRequestId="$2" \
    --api-version "$API" --query "max_by(value,&id).id" -o tsv)
  az devops invoke --area git --resource pullRequestIterationChanges $(org_arg) \
    --route-parameters project="$proj" repositoryId="$1" pullRequestId="$2" iterationId="$iter" \
    --api-version "$API" \
    --query "changeEntries[?item.isFolder==null].{path:item.path,change:changeType}" -o json
}

# authorId lets ReviewBot decide "is this my
# own thread?" from the identity guid, because a display name is neither stable
# nor unique and getting it wrong means replying into a human conversation.
v_threads() {
  need repoId "${1:-}"; need prId "${2:-}"
  az devops invoke --area git --resource pullRequestThreads $(org_arg) \
    --route-parameters project="$(az_project)" repositoryId="$1" pullRequestId="$2" \
    --api-version "$API" \
    --query "value[].{id:id,status:status,file:threadContext.filePath,line:threadContext.rightFileStart.line,comments:comments[].{id:id,author:author.displayName,authorId:author.id,date:publishedDate,type:commentType,content:content}}" \
    -o json
}

# The one verb that does NOT go through az, and the reason is encoding.
#
# az writes its stdout in the machine's ANSI codepage, not UTF-8, and no amount
# of PYTHONIOENCODING or PYTHONUTF8 changes it. On Windows a file containing
# "cafe" with an acute comes back as the single byte 0xE9 rather than C3 A9, and
# anything outside cp1252 would be replaced outright rather than merely
# re-encoded. That is lossy, and a review that quotes a line back at a developer
# needs the file exactly as the server has it.
#
# `$format=text` returns the blob raw, so there is no JSON to decode and no
# interpreter involved at all. That also disposes of the old `py` dependency,
# which was absent on the pipeline agent and failed there as a bare segfault.
v_file() {
  need repoId "${1:-}"; need sha "${2:-}"; need path "${3:-}"
  local out="${4:-}"
  local auth=() tok

  # The pipeline agent runs on the job token in AZURE_DEVOPS_EXT_PAT. The workstation runs on a
  # cached az login, so mint a short-lived token instead. 499b84ac... is the
  # Azure DevOps resource id.
  if [[ -n "${AZURE_DEVOPS_EXT_PAT:-}" ]]; then
    auth=(-u ":$AZURE_DEVOPS_EXT_PAT")
  else
    tok=$(az account get-access-token --resource 499b84ac-1321-427f-aa17-267ca6975798 \
            --query accessToken -o tsv 2>/dev/null | tr -d '\r')
    [[ -n "$tok" ]] || { echo "ado-read.sh file: no AZURE_DEVOPS_EXT_PAT and no az login to mint a token from." >&2; exit 3; }
    auth=(-H "Authorization: Bearer $tok")
  fi

  # curl is a native Windows build and cannot write to an MSYS path, so -o always
  # gets a Windows path. -G with --data-urlencode rather than a hand-built query
  # string, so a path with a space in it survives.
  local tmp dest code
  tmp=$(mktemp)
  dest=$(winpath "${out:-$tmp}")
  code=$(curl -sS -G "${auth[@]}" \
    "$(org_url)/$(az_project)/_apis/git/repositories/$1/items" \
    --data-urlencode "path=$3" \
    --data-urlencode "versionDescriptor.version=$2" \
    --data-urlencode "versionDescriptor.versionType=commit" \
    --data-urlencode '$format=text' \
    --data-urlencode "api-version=$API" \
    -o "$dest" -w '%{http_code}')

  if [[ "$code" != "200" ]]; then
    echo "ado-read.sh file: HTTP $code for $3 at $2" >&2
    [[ -s "$tmp" ]] && head -c 400 "$tmp" >&2
    rm -f "$tmp"
    exit 4
  fi

  if [[ -n "$out" ]]; then
    echo "wrote $dest"
  else
    cat "$tmp"
  fi
  rm -f "$tmp"
}

# objectId in the output is the blob SHA. That is what ReviewBot compares
# to decide whether the standards document has moved since the last run.
v_tree() {
  need repoId "${1:-}"; need sha "${2:-}"; need folder "${3:-}"
  az devops invoke --area git --resource items $(org_arg) \
    --route-parameters project="$(az_project)" repositoryId="$1" \
    --query-parameters "scopePath=$3" "versionDescriptor.version=$2" \
      versionDescriptor.versionType=commit recursionLevel=oneLevel \
    --api-version "$API" \
    --query "value[].{path:path,folder:isFolder,id:objectId}" -o json
}

v_search() {
  need text "${1:-}"
  local repo="${2:-}" top="${3:-20}" filters
  # Built with printf rather than python. The body is three fields and a couple
  # of string literals, which is not worth a dependency that is absent on the
  # pipeline agent. Single-quoted format string, or bash would eat the $top key.
  filters="\"Project\":[\"$(json_escape "$(az_project)")\"]"
  [[ -n "$repo" ]] && filters="$filters,\"Repository\":[\"$(json_escape "$repo")\"]"
  local tmp; tmp=$(mktemp)
  printf '{"searchText":"%s","$top":%d,"filters":{%s}}' \
    "$(json_escape "$1")" "$top" "$filters" > "$tmp"
  az devops invoke --area search --resource codesearchresults $(org_arg) \
    --http-method POST --in-file "$(winpath "$tmp")" --api-version "$API" \
    --query "results[].{repo:repository.name,path:path,matches:matches.content[].charOffset}" -o json
  rm -f "$tmp"
}

v_workitem() {
  need id "${1:-}"
  az boards work-item show --id "$1" $(org_arg) \
    --query "{id:id,type:fields.\"System.WorkItemType\",title:fields.\"System.Title\",state:fields.\"System.State\"}" \
    -o json
}

# --- dispatch ---------------------------------------------------------------

VERB="${1:-}"
shift || true

case "$VERB" in
  prs)      v_prs "$@" ;;
  pr)       v_pr "$@" ;;
  changes)  v_changes "$@" ;;
  threads)  v_threads "$@" ;;
  file)     v_file "$@" ;;
  tree)     v_tree "$@" ;;
  search)   v_search "$@" ;;
  workitem) v_workitem "$@" ;;
  ""|-h|--help|help) usage ;;
  *) echo "ado-read.sh: unknown verb '$VERB'" >&2; usage >&2; exit 2 ;;
esac
