#!/usr/bin/env bats
# PR 巡检（scripts/pr-sweep.sh + pr-sweeper.yml 的 run 块）。假 gh 回放 PR 状态，断言它写了什么。

load test_helper/common

H=1a7e81f6b5f27f0a1dbc33c6fafda1bb86f1483d
OTHER=9b14fe3aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
R=Melodymaifafa/private-caller
SWEEPER=.github/workflows/pr-sweeper.yml
# private-caller 是私有仓库：公开日志里只能出现这个标签。
LABEL="repo-$(printf '%s' "$R" | openssl dgst -sha256 -hmac owner-pat | awk '{print $NF}' | cut -c1-8)"
PUB=Melodymaifafa/gh-workflows

setup() {
  setup_fake_env
  export OWNER=Melodymaifafa SWEEP_MODE=live ONLY_REPOS=private-caller GH_TOKEN=owner-pat
  NOW_EPOCH="$(jq -n '"2026-09-18T12:00:00Z" | fromdateiso8601')"
  export NOW_EPOCH
  unset PUSHOVER_TOKEN PUSHOVER_USER
  fake_route "user/repos?affiliation=owner&per_page=100" sweep/user-repos.json
  stub "$R" "$(stub_yaml develop)"
  comments
  reviews
  quota_state
}

QUOTA_ROUTE="repos/Melodymaifafa/gh-workflows/issues?state=open&creator=Melodymaifafa&per_page=100"
# quota_issue hit until strikes [开 issue 的人]：列 issue 的响应，里面是记 Codex 额度的那条（#40）。
quota_issue() {
  jq -n --arg b "Codex 审查额度…"$'\n\n'"<!-- codex-quota-state: hit=$1 until=$2 strikes=$3 -->" \
    --arg u "${4:-Melodymaifafa}" '[{number: 40, body: $b, user: {login: $u}}]'
}
# quota_state [hit until strikes [开 issue 的人]]：gh-workflows 里记 Codex 额度的那条 issue；不给参数 = 还没有。
quota_state() {
  if [ "$#" = 0 ]; then fake_route "$QUOTA_ROUTE" '[]'; return; fi
  fake_route "$QUOTA_ROUTE" "$(quota_issue "$@")"
}
# codex_quota_at <分钟前> [id]：Codex 回的「额度用完」
codex_quota_at() { jq --arg at "$(ago "$1")" --argjson id "${2:-5711058128}" '.created_at = $at | .id = $id' "$FIXTURES_DIR/codex/quota-comment.json"; }

WF=.github/workflows
# stub_yaml [base_branch 那一行]：合并调用桩；不给参数就不写 base_branch。
stub_yaml() {
  printf '%s\n' 'name: Merge after clean Codex review' 'on:' '  issue_comment:' '    types: [created]' \
    'jobs:' '  merge:' '    uses: Melodymaifafa/gh-workflows/.github/workflows/codex-approved-merge.yml@v1' '    with:'
  [ "$#" = 0 ] || printf '      base_branch: %s\n' "$1"
  printf '%s\n' '    secrets: inherit'
}
# 内联副本：同名文件但没有共享 uses: 行。
INLINE_YAML="name: Merge after clean Codex review
jobs:
  watch:
    if: github.event.pull_request.base.ref == 'develop'
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v5"
# stub <owner/名> <内容> [文件名]（顺带清掉之前 stub_fail 留下的失败）
stub() {
  local route="repos/$1/contents/$WF/${3:-codex-approved-merge.yml}"
  rm -f "$FAKE_GH_DIR/api/GET/$(fake_route_key "$route").exit"
  fake_route "$route" "$2"
}
# stub_fail <owner/名> <HTTP 状态> [文件名]
stub_fail() {
  fake_route_fail "repos/$1/contents/$WF/${3:-codex-approved-merge.yml}" 1 "{\"message\":\"x\",\"status\":\"$2\"}"
}
# no_stub <owner/名>：两个文件都 404。
no_stub() { stub_fail "$1" 404; stub_fail "$1" 404 self-codex-approved-merge.yml; }
# 直接跑脚本里那个真函数（抠出来，不复制）。
load_integration_base() { eval "$(sed -n '/^integration_base() {$/,/^}$/p' "$REPO_ROOT/scripts/pr-sweep.sh")"; }

# ago <分钟> → NOW_EPOCH 之前那么多分钟的 ISO 时间
ago() { jq -nr --argjson t "$((NOW_EPOCH - $1 * 60))" '$t | todate'; }

# pr_json <number> <mergeable_state> <updated 分钟前> [head] [base] [draft] [title] [head repo]
pr_json() {
  jq -n --argjson n "$1" --arg ms "$2" --arg u "$(ago "$3")" --arg h "${4:-$H}" --arg b "${5:-develop}" \
    --argjson d "${6:-false}" --arg t "${7:-feat: something}" --arg hr "${8:-$R}" --arg r "$R" '{
      number: $n, state: "open", draft: $d, title: $t, merged: false, mergeable_state: $ms,
      updated_at: $u, html_url: "https://github.com/\($r)/pull/\($n)",
      head: {sha: $h, repo: {full_name: $hr}}, base: {ref: $b, repo: {full_name: $r}}
    }'
}

# repo_pr <owner/名> <number> <mergeable_state> <updated 分钟前> [base]：别的仓库的 PR
repo_pr() {
  pr_json "$2" "$3" "$4" "$H" "${5:-develop}" | jq --arg r "$1" \
    '.base.repo.full_name = $r | .head.repo.full_name = $r | .html_url = "https://github.com/\($r)/pull/\(.number)"'
}

# one_pr <mergeable_state> <updated 分钟前> [base]：private-caller 只有 PR #7
one_pr() {
  local pr; pr="$(pr_json 7 "$1" "$2" "$H" "${3:-develop}")"
  fake_route "repos/$R/pulls?state=open&per_page=100" "$(json_array "$pr")"
  fake_route "repos/$R/pulls/7" "$pr"
}

comments() { fake_route "repos/$R/issues/7/comments?per_page=100" "$(json_array "$@")"; }
reviews() { fake_route "repos/$R/pulls/7/reviews?per_page=100" "$(json_array "$@")"; }
owner_comment() { gh_comment "$1" Melodymaifafa OWNER "$2" "$(ago "$3")"; }
alert_comment() { gh_comment "$1" 'github-actions[bot]' NONE "告警。"$'\n\n'"$(m6_marker "$H" "$2" "${3:--}")" "$(ago "${4:-120}")"; }
kick_comment() { owner_comment "$1" "$(m1_body "$H" kick)" "$2"; }
codex_findings() { gh_review "${1:-4863267293}" 'chatgpt-codex-connector[bot]' NONE "${2:-$H}" '### 💡 Codex Review' "$(ago "${3:-180}")"; }
m5_review() { gh_review "$1" Melodymaifafa OWNER "$H" "🤖 巡检：…"$'\n'"<!-- fix-retry: head=$H review=4863267293 -->" "$(ago "$2")"; }

sweep() { run bash "$REPO_ROOT/scripts/pr-sweep.sh"; }

KICK_BODY="@codex review

<!-- codex-review-head: $H -->
<!-- pr-sweeper: kick -->"

refute_writes() {
  refute_called "gh api POST"
  refute_called "gh api PATCH"
  refute_called "gh api PUT"
  refute_called "gh pr"
  refute_called "curl"
}

# ── 规则 5：重新请求审查 ──

@test "the Mac-run sweeper scripts brace every variable that touches non-ASCII text" {
  # macOS /bin/bash 3.2 under a UTF-8 locale reads the first byte of （ as part of the name:
  # "$MODE）" became "MODE\xef: unbound variable" and every round failed (2026-10-11).
  run perl -ne 'print "$ARGV:$.: $_" if !/^\s*#/ && /\$[A-Za-z_][A-Za-z0-9_]*[\x80-\xff]/; close ARGV if eof' \
    "$REPO_ROOT/scripts/pr-sweep.sh" "$REPO_ROOT/scripts/pr-sweep-local.sh"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "backlog: a PR with only a Codex quota comment gets kicked with the exact M1 body" {
  one_pr clean 900
  comments "$(cat "$FIXTURES_DIR/codex/quota-comment.json")"
  sweep
  assert_equal "$status" 0
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  assert_called "[token=owner-pat]"
  assert_equal "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "$KICK_BODY"
  assert_contains "$(cat "$GITHUB_STEP_SUMMARY")" "kicked $LABEL"
}

@test "an unreferenced head is kicked after 10 idle minutes, not before" {
  one_pr clean 9
  sweep
  refute_writes
  one_pr clean 11
  sweep
  assert_called "gh api POST repos/$R/issues/7/comments" 1
}

@test "a referenced head (OWNER M4) waits for 60 idle minutes" {
  one_pr clean 200
  comments "$(owner_comment 1 "$(m4_body "$H")" 45)"
  sweep
  refute_writes
  comments "$(owner_comment 1 "$(m4_body "$H")" 61)"
  sweep
  assert_called "gh api POST repos/$R/issues/7/comments" 1
}

@test "M1, M2 and M3 for the head also count as references" {
  one_pr clean 200
  comments "$(owner_comment 1 "$(m1_body "$H" 2)" 45)"
  sweep
  refute_writes
  comments "$(gh_comment 1 'github-actions[bot]' NONE "🤖 Codex 这次审不了（额度用完/没回应），换 Claude 代审。
<!-- pr-guard: fallback head=$H reason=silent -->" "$(ago 45)")"
  sweep
  refute_writes
}

# iterate 请 Codex 出补丁的那句留言含 @codex、但不含「@codex review」，而且标记名
# 也不是 codex-review-head —— 巡检的召唤计数（M1）一次都不许算它，否则换人那几轮
# 会把每个 head 的 3 次召唤额度白白吃掉。
@test "the Codex fix request is not a summon: it never counts toward the 3 kicks" {
  one_pr clean 300
  request="$(printf '@codex fix the issues from your review, then paste the complete change as one unified diff (the format git apply accepts) in a diff code block in your reply.\n\n<!-- codex-fix-request: head=%s round=2 run=777 -->' "$H")"
  comments "$(kick_comment 1 200)" "$(kick_comment 2 130)" "$(owner_comment 3 "$request" 70)"

  sweep

  # 第 3 次召唤照旧发得出去 —— 上面那条请求没被算成第 3 次
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  assert_equal "$(fake_last_body "gh api POST")" "$KICK_BODY"
}

@test "markers for another head do not make this head referenced" {
  one_pr clean 200
  comments "$(owner_comment 1 "$(m4_body "$OTHER")" 45)"
  sweep
  assert_called "gh api POST repos/$R/issues/7/comments" 1
}

@test "kicks stop at 3 per head, 60 minutes apart, then one stalled alert" {
  one_pr clean 300
  comments "$(kick_comment 1 200)" "$(kick_comment 2 130)"
  sweep
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  assert_equal "$(fake_last_body "gh api POST")" "$KICK_BODY"

  : >"$FAKE_LOG"
  comments "$(kick_comment 1 200)" "$(kick_comment 2 130)" "$(kick_comment 3 61)"
  export PUSHOVER_TOKEN=t PUSHOVER_USER=u
  sweep
  assert_called "curl" 1
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  body="$(fake_last_body "gh api POST repos/$R/issues/7/comments")"
  assert_contains "$body" "<!-- pr-guard: alert head=$H reason=stalled until=- -->"
  refute_contains "$body" "@codex review"
}

@test "after the stalled alert: one kick per day for 7 days, then nothing" {
  one_pr clean 2000
  local k=("$(kick_comment 1 5000)" "$(kick_comment 2 4900)" "$(kick_comment 3 4800)")
  # 停了 1 小时：还不到一天，不踢。
  comments "${k[@]}" "$(alert_comment 9 stalled - 60)"
  sweep
  refute_writes
  # 停了 2 天、上次踢 25 小时前：踢一次。
  comments "${k[@]}" "$(alert_comment 9 stalled - 2880)" "$(kick_comment 4 1500)"
  sweep
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  assert_equal "$(fake_last_body "gh api POST")" "$KICK_BODY"
  # 停了 8 天：不再踢。
  : >"$FAKE_LOG"
  comments "${k[@]}" "$(alert_comment 9 stalled - 11520)"
  sweep
  refute_writes
}

@test "a merged PR is never kicked" {
  pr="$(pr_json 7 clean 300 | jq '.merged = true')"
  fake_route "repos/$R/pulls?state=open&per_page=100" "$(json_array "$pr")"
  fake_route "repos/$R/pulls/7" "$pr"
  sweep
  refute_writes
}

# ── 规则 1：冲突 ──

# 冲突先交给合并工作流的 resolve-conflict：这条留言（主人 PAT 发的）就是叫醒它的那一下，
# 人还不用管，所以不推手机。
@test "backlog: a conflicted PR gets one quiet marker that wakes the merge workflow" {
  one_pr dirty 900
  export PUSHOVER_TOKEN=t PUSHOVER_USER=u
  sweep
  assert_equal "$status" 0
  refute_called "curl"
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  body="$(fake_last_body "gh api POST repos/$R/issues/7/comments")"
  # resolve-conflict 的 if 认的就是这一串（codex-approved-merge.yml）。
  assert_contains "$body" "<!-- pr-guard: alert head=$H reason=conflict until=- -->"
  assert_contains "$body" "合并工作流会先自动把 develop 合进来"
  refute_contains "$body" "@codex review"
  refute_contains "$body" "claude-review-clean:"

  # 下一轮：标记已在、自动解冲突还在跑，什么也不做（也不踢）。
  : >"$FAKE_LOG"
  comments "$(owner_comment 5 "$body" 1)"
  sweep
  refute_writes
}

@test "a conflict nobody resolved within 2 hours is handed to a person once" {
  one_pr dirty 900
  export PUSHOVER_TOKEN=t PUSHOVER_USER=u
  comments "$(alert_comment 5 conflict - 119)"
  sweep
  refute_writes

  comments "$(alert_comment 5 conflict - 121)"
  sweep
  assert_called "curl" 1
  body="$(fake_last_body "gh api POST repos/$R/issues/7/comments")"
  assert_contains "$body" "<!-- pr-guard: alert head=$H reason=conflict-stuck until=- -->"
  assert_contains "$body" "自动解冲突 2 小时都没结果"

  # resolve-conflict 自己交给人了（或巡检告过了）：不再管这个 head。
  : >"$FAKE_LOG"
  comments "$(alert_comment 5 conflict - 300)" "$(alert_comment 6 conflict-stuck - 200)"
  sweep
  refute_writes
}

@test "a Pushover failure posts no marker, so the next sweep retries" {
  one_pr dirty 900
  comments "$(alert_comment 5 conflict - 180)"
  export PUSHOVER_TOKEN=t PUSHOVER_USER=u
  echo 22 >"$FAKE_GH_DIR/curl.exit"
  sweep
  assert_equal "$status" 0
  assert_called "curl" 1
  refute_called "gh api POST"
}

@test "without Pushover secrets the alert marker is still posted" {
  one_pr dirty 900
  sweep
  refute_called "curl"
  assert_called "gh api POST repos/$R/issues/7/comments" 1
}

# ── 规则 2 / 3：停车、额度 ──

@test "parked heads stop: no-fix, round-cap, merge-refused, and ci while unstable" {
  for r in no-fix round-cap merge-refused; do
    : >"$FAKE_LOG"
    one_pr clean 900
    comments "$(alert_comment 1 "$r")"
    reviews "$(codex_findings)"
    sweep
    refute_writes
  done
  : >"$FAKE_LOG"
  one_pr unstable 900
  comments "$(alert_comment 1 ci)"
  reviews
  sweep
  refute_writes
}

# 审查通过了，合并检查却因为更早一轮没推上去的意见拦着（carried-open）：再叫审只会
# 再拿一个「通过」、再被拦一次。停车等人。
@test "a carried-open alert parks the head instead of kicking it again" {
  one_pr clean 3700
  comments "$(alert_comment 1 carried-open - 3700)"
  reviews
  sweep
  assert_equal "$status" 0
  refute_writes
}

@test "a merge-failed alert does not park: the head is kicked again after 60 idle minutes" {
  one_pr clean 3700
  comments "$(alert_comment 1 merge-failed - 3700)"
  reviews
  sweep
  assert_equal "$status" 0
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  assert_contains "$(fake_all_bodies)" '<!-- pr-sweeper: kick -->'
}

@test "a ci alert stops parking once CI is green again" {
  one_pr clean 900
  comments "$(alert_comment 1 ci - 600)"
  sweep
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  assert_equal "$(fake_last_body "gh api POST")" "$KICK_BODY"
}

@test "an unexpired until stops; an expired one lets the kick through" {
  one_pr clean 900
  comments "$(alert_comment 1 review-quota "$((NOW_EPOCH + 3600))" 600)"
  sweep
  refute_writes
  comments "$(alert_comment 1 review-quota "$((NOW_EPOCH - 60))" 600)"
  sweep
  assert_called "gh api POST repos/$R/issues/7/comments" 1
}

# ── 规则 4：有意见就重修 ──

@test "a head with Codex findings gets M5 after 60 idle minutes, never a kick" {
  one_pr clean 30
  reviews "$(codex_findings 4863267293 "$H" 30)"
  sweep
  refute_writes

  one_pr clean 61
  reviews "$(codex_findings 4863267293 "$H" 61)"
  sweep
  assert_called "gh api POST repos/$R/pulls/7/reviews" 1
  refute_called "gh api POST repos/$R/issues/7/comments"
  assert_called "event=COMMENT -f commit_id=$H"
  assert_equal "$(fake_last_body "gh api POST repos/$R/pulls/7/reviews")" "🤖 巡检：上次自动修复没完成（一直没有结果），再修一次。
<!-- fix-retry: head=$H review=4863267293 -->"
}

# ---------- 4b. 修满轮数后 Claude 判过可合（M8） ----------

m8_comment() { # m8_comment <id> <reviews> <分钟前> [login] [assoc]
  gh_comment "$1" "${4:-Melodymaifafa}" "${5:-OWNER}" \
    "🤖 自动修了 5 轮…"$'\n\n'"<!-- claude-judge-clean: head=$H reviews=$2 -->" "$(ago "$3")"
}

# Codex 2026-10-04 的 P2：M8 发出时 CI 还没绿、合并检查没合上，巡检不认识 M8 的话，会把点名
# 的 review 当成没修的意见去发 M5 —— 那一轮被 Gate 当作「已判过」忽略，最后误报 retry-exhausted。
@test "an M8 head is not retried: the same M8 goes out again after 60 idle minutes" {
  one_pr clean 61
  reviews "$(codex_findings 111 "$H" 300)"
  comments "$(m8_comment 900 111 61)"
  sweep
  refute_called "gh api POST repos/$R/pulls/7/reviews"
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  body="$(fake_last_body "gh api POST repos/$R/issues/7/comments")"
  assert_contains "$body" '再请合并检查跑一次'
  assert_equal "${body##*$'\n'}" "<!-- claude-judge-clean: head=$H reviews=111 -->"
  refute_contains "$body" '@codex'
}

@test "an M8 head waits 60 idle minutes for the merge check it just triggered" {
  one_pr clean 30
  reviews "$(codex_findings 111 "$H" 300)"
  comments "$(m8_comment 900 111 30)"
  sweep
  refute_writes
}

@test "a review the M8 did not name is still findings and gets M5" {
  one_pr clean 61
  reviews "$(codex_findings 111 "$H" 300)" "$(codex_findings 222 "$H" 100)"
  comments "$(m8_comment 900 111 200)"
  sweep
  assert_called "gh api POST repos/$R/pulls/7/reviews" 1
  assert_contains "$(fake_last_body "gh api POST")" "<!-- fix-retry: head=$H review=222 -->"
}

@test "two re-requested merge checks later: one stalled alert, no fourth M8" {
  one_pr clean 61
  reviews "$(codex_findings 111 "$H" 400)"
  comments "$(m8_comment 900 111 300)" "$(m8_comment 901 111 200)" "$(m8_comment 902 111 100)"
  sweep
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  body="$(fake_last_body "gh api POST repos/$R/issues/7/comments")"
  assert_contains "$body" '合并检查跑了 3 次都没合上'
  assert_contains "$body" "<!-- pr-guard: alert head=$H reason=stalled until=- -->"
  refute_contains "$body" 'claude-judge-clean'
}

# claude_clean_comment <id> <分钟前> [head]：Claude 代审没意见的结论（路径 D）。
claude_clean_comment() { owner_comment "$1" "代审通过。"$'\n\n'"<!-- claude-review-clean: ${3:-$H} -->" "$2"; }

@test "a head Claude found clean is never reviewed again: the same marker wakes the merge check after 60 idle minutes" {
  one_pr clean 59
  comments "$(kick_comment 1 90)" "$(claude_clean_comment 900 59)"
  sweep
  refute_writes
  one_pr clean 61
  comments "$(kick_comment 1 90)" "$(claude_clean_comment 900 61)"
  sweep
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  body="$(fake_last_body "gh api POST repos/$R/issues/7/comments")"
  assert_contains "$body" 'Claude 代审没意见，但还没合上'
  assert_equal "${body##*$'\n'}" "<!-- claude-review-clean: $H -->"
  refute_contains "$body" '@codex'
}

@test "two more wake-ups after Claude's clean result: one stalled alert" {
  one_pr clean 61
  comments "$(claude_clean_comment 900 300)" "$(claude_clean_comment 901 200)" "$(claude_clean_comment 902 100)"
  sweep
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  body="$(fake_last_body "gh api POST repos/$R/issues/7/comments")"
  assert_contains "$body" '合并检查跑了 3 次都没合上'
  assert_contains "$body" "reason=stalled"
}

@test "Claude's clean result counts only from the owner, for this head, and without open findings" {
  one_pr clean 200
  comments "$(gh_comment 900 'github-actions[bot]' NONE "<!-- claude-review-clean: $H -->" "$(ago 100)")"
  sweep
  assert_equal "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "$KICK_BODY"
  : >"$FAKE_LOG"
  comments "$(claude_clean_comment 900 100 "$OTHER")"
  sweep
  assert_equal "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "$KICK_BODY"
  : >"$FAKE_LOG"
  comments "$(claude_clean_comment 900 200)"
  reviews "$(codex_findings 222 "$H" 100)"
  sweep
  assert_contains "$(fake_last_body "gh api POST")" "<!-- fix-retry: head=$H review=222 -->"
}

@test "Claude failed twice on a head: no third hand-over, one alert, and Codex is asked once it has quota" {
  silent_comment() { owner_comment "$1" "🤖 …"$'\n\n'"<!-- codex-review-head: $H -->"$'\n'"<!-- pr-sweeper: kick -->"$'\n'"<!-- pr-guard: codex-silent head=$H reason=quota -->" "$2"; }
  one_pr clean 61
  quota_state "$((NOW_EPOCH - 600))" "$((NOW_EPOCH + 3600))" 1
  # 第一次没审成：还可以再交一次。
  comments "$(silent_comment 1 200)" "$(alert_comment 2 review-failed - 190)"
  sweep
  assert_contains "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "codex-silent head=$H reason=quota"
  # 第二次也没留下结论。
  : >"$FAKE_LOG"
  comments "$(silent_comment 1 200)" "$(alert_comment 2 review-failed - 190)" "$(silent_comment 3 100)"
  sweep
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  assert_contains "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "reason=review-stuck"
  : >"$FAKE_LOG"
  comments "$(silent_comment 1 200)" "$(alert_comment 2 review-failed - 190)" "$(silent_comment 3 100)" "$(alert_comment 4 review-stuck - 70)"
  sweep
  refute_called "gh api POST repos/$R/issues/7/comments"
  # Codex 有额度了：请 Codex。
  quota_state
  sweep
  assert_equal "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "$KICK_BODY"
}

@test "a hand-over that ran into Claude's quota is not a failed review" {
  one_pr clean 61
  quota_state "$((NOW_EPOCH - 600))" "$((NOW_EPOCH + 3600))" 1
  comments "$(owner_comment 1 "<!-- pr-guard: codex-silent head=$H reason=quota -->" 300)" "$(alert_comment 2 review-failed - 290)" \
    "$(owner_comment 3 "<!-- pr-guard: codex-silent head=$H reason=quota -->" 200)" "$(alert_comment 4 review-quota "$((NOW_EPOCH - 60))" 190)"
  sweep
  assert_contains "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "codex-silent head=$H reason=quota"
}

@test "an M8 not written by the owner neither exempts findings nor re-requests a merge check" {
  for who in 'claude[bot]:NONE' 'github-actions[bot]:NONE'; do
    setup_fake_env
    one_pr clean 61
    reviews "$(codex_findings 111 "$H" 300)"
    comments "$(m8_comment 900 111 200 "${who%%:*}" "${who#*:}")"
    sweep
    assert_called "gh api POST repos/$R/pulls/7/reviews" 1
    refute_called 'claude-judge-clean'
  done
}

@test "an OWNER M3 counts as findings and is the M5 target when newest" {
  one_pr clean 200
  reviews "$(codex_findings 111 "$H" 300)" \
    "$(gh_review 222 Melodymaifafa OWNER "$H" "$(m3_body "$H")" "$(ago 200)")"
  sweep
  assert_called "gh api POST repos/$R/pulls/7/reviews" 1
  assert_contains "$(fake_last_body "gh api POST")" "<!-- fix-retry: head=$H review=222 -->"
}

@test "Codex findings on an older commit do not count for this head" {
  one_pr clean 200
  reviews "$(codex_findings 4863267293 "$OTHER" 300)"
  sweep
  refute_called "gh api POST repos/$R/pulls/7/reviews"
  assert_equal "$(fake_last_body "gh api POST")" "$KICK_BODY"
}

@test "a passed fix-quota until retries at once and names the reason" {
  one_pr clean 5
  reviews "$(codex_findings 4863267293 "$H" 600)"
  comments "$(alert_comment 1 fix-quota "$((NOW_EPOCH - 60))" 5)"
  sweep
  assert_called "gh api POST repos/$R/pulls/7/reviews" 1
  assert_contains "$(fake_last_body "gh api POST")" "（额度用完，现已恢复）"
}

@test "an until that passed before the last M5 does not skip the idle wait" {
  one_pr clean 10
  reviews "$(codex_findings 4863267293 "$H" 600)" "$(m5_review 5 10)"
  comments "$(alert_comment 1 fix-quota "$((NOW_EPOCH - 3000))" 500)"
  sweep
  refute_writes
}

@test "two counted failed retries: one retry-exhausted alert after 60 idle minutes, then parked" {
  export PUSHOVER_TOKEN=t PUSHOVER_USER=u
  reviews "$(codex_findings 4863267293 "$H" 600)" "$(m5_review 5 400)" "$(m5_review 6 200)"
  comments "$(alert_comment 1 fix-failed - 300)"
  # 第二次重修刚结束不久：先等。
  one_pr clean 30
  sweep
  refute_writes

  one_pr clean 200
  sweep
  refute_called "gh api POST repos/$R/pulls/7/reviews"
  assert_called "curl" 1
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  assert_equal "$(fake_last_body "gh api POST")" "🤖 自动修复重试 2 次还是没完成，已停。你来点 Merge 或关掉；推新提交会重新开始。

<!-- pr-guard: alert head=$H reason=retry-exhausted until=- -->"

  : >"$FAKE_LOG"
  comments "$(alert_comment 1 fix-failed - 300)" "$(alert_comment 2 retry-exhausted - 100)"
  sweep
  refute_writes
}

@test "a second quota hit waits for the new until and does not burn a retry" {
  one_pr clean 70
  local first m5 quiet
  first="$(alert_comment 1 fix-quota "$((NOW_EPOCH - 250 * 60))" 300)"
  m5="$(m5_review 5 240)"
  # M5 #1 之后又撞额度：iterate 补了一条不推送的新 until。
  quiet() { gh_comment 2 'github-actions[bot]' NONE "🤖 额度又用完了，改到北京时间 09-18 20:00 后继续（不再重复推送）。"$'\n\n'"$(m6_marker "$H" fix-quota "$1")" "$(ago 200)"; }
  reviews "$(codex_findings 4863267293 "$H" 600)" "$m5"
  comments "$first" "$(quiet "$((NOW_EPOCH + 3600))")" "$(alert_comment 3 fix-failed - 245)"
  sweep
  refute_writes
  assert_contains "$output" "等额度恢复"

  # 新 until 过了：马上重修，这次重修不算数。
  one_pr clean 5
  comments "$first" "$(quiet "$((NOW_EPOCH - 60))")" "$(alert_comment 3 fix-failed - 245)"
  sweep
  assert_contains "$output" "retries=0"
  assert_called "gh api POST repos/$R/pulls/7/reviews" 1
  assert_contains "$(fake_last_body "gh api POST")" "（额度用完，现已恢复）"
  refute_called "reason=fix-failed"
  refute_called "reason=retry-exhausted"

  # 又一次 M5 之后失败：算 1 次，还能再修一次，不停车。
  : >"$FAKE_LOG"
  one_pr clean 70
  reviews "$(codex_findings 4863267293 "$H" 600)" "$m5" "$(m5_review 6 70)"
  comments "$first" "$(quiet "$((NOW_EPOCH - 100 * 60))")" "$(alert_comment 3 fix-failed - 245)"
  sweep
  assert_contains "$output" "retries=1"
  assert_called "gh api POST repos/$R/pulls/7/reviews" 1
  refute_called "gh api POST repos/$R/issues/7/comments"
}

@test "the until is the latest one on the head, whichever alert carries it" {
  one_pr clean 900
  comments "$(alert_comment 1 review-quota "$((NOW_EPOCH - 600))" 900)" \
    "$(alert_comment 2 review-quota "$((NOW_EPOCH + 600))" 800)"
  sweep
  refute_writes
}

# ── 规则 6：替合并工作流盯 Codex（runner 不再开着等） ──

m7_comment() { gh_comment "$1" 'github-actions[bot]' NONE "🤖 自动修复第 $2 轮已推送。"$'\n\n'"<!-- pr-guard: fix-round head=$H round=$2 -->" "$(ago "$3")"; }
# summoned <分钟前> [id]：主人令牌发的 M1，绑定 H
summoned() { owner_comment "${2:-10}" "$(m1_body "$H" 2)" "$1"; }
pr_reactions() { fake_route "repos/$R/issues/7/reactions?per_page=100" "$(json_array "$@")"; }
summon_reactions() { fake_route "repos/$R/issues/comments/${2:-10}/reactions?per_page=100" "$(json_array ${1:+"$1"})"; }
codex_reaction_at() { gh_reaction "$1" 'chatgpt-codex-connector[bot]' "$(ago "$2")"; }
no_reactions() { pr_reactions; summon_reactions; }
no_held_runs() { fake_route "repos/$R/actions/runs?head_sha=$H&per_page=100" '{"workflow_runs":[]}'; }

@test "a fix round's head (M7) is summoned with its round once 6 minutes passed since the last review" {
  no_held_runs
  one_pr clean 3
  comments "$(m7_comment 1 2 3)"
  reviews "$(codex_findings 4863267293 "$OTHER" 5)"
  sweep
  refute_called "gh api POST repos/$R/issues/7/comments"
  assert_contains "$output" "等召唤冷却"
  reviews "$(codex_findings 4863267293 "$OTHER" 7)"
  sweep
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  assert_equal "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "$(m1_body "$H" 2)"
  assert_contains "$(cat "$GITHUB_STEP_SUMMARY")" "summoned Codex for fix round 2 $LABEL"
}

@test "an M7 head that is already summoned is not summoned again" {
  no_held_runs
  one_pr clean 3
  comments "$(m7_comment 1 2 9)" "$(summoned 3)"
  no_reactions
  sweep
  refute_called "gh api POST repos/$R/issues/7/comments"
}

@test "held CI on an M7 head is approved; on any other head it is left alone" {
  one_pr clean 3
  comments "$(m7_comment 1 2 3)"
  reviews "$(codex_findings 4863267293 "$OTHER" 5)"
  fake_route "repos/$R/actions/runs?head_sha=$H&per_page=100" \
    "{\"workflow_runs\":[{\"id\":55,\"head_sha\":\"$H\",\"conclusion\":\"action_required\"},{\"id\":56,\"head_sha\":\"$H\",\"conclusion\":\"success\"}]}"
  sweep
  assert_called "gh api POST repos/$R/actions/runs/55/approve" 1
  refute_called "repos/$R/actions/runs/56/approve"
  : >"$FAKE_LOG"
  comments
  sweep
  refute_called "actions/runs?head_sha"
}

@test "a Codex 👍 after the latest summon wakes the merge check once, then leaves it 60 idle minutes" {
  one_pr clean 3
  comments "$(summoned 8)"
  pr_reactions "$(codex_reaction_at +1 6)"
  summon_reactions
  sweep
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  assert_contains "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "<!-- pr-guard: codex-thumbs head=$H summon=10 -->"
  refute_contains "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "@codex review"
  local woke; woke="$(fake_last_body "gh api POST repos/$R/issues/7/comments")"
  : >"$FAKE_LOG"
  comments "$(summoned 8)" "$(owner_comment 11 "$woke" 5)"
  sweep
  refute_called "gh api POST repos/$R/issues/7/comments"
}

# thumbs_comment <id> <分钟前>：巡检留的路径 F 标记，点名 id 10 那次召唤。
thumbs_comment() { owner_comment "$1" "🤖 巡检：…"$'\n\n'"<!-- pr-guard: codex-thumbs head=$H summon=10 -->" "$2"; }

@test "a woken merge check that did not merge is woken again after 60 idle minutes" {
  one_pr clean 61
  comments "$(summoned 70)" "$(thumbs_comment 11 65)"
  pr_reactions "$(codex_reaction_at +1 68)"
  summon_reactions
  sweep
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  body="$(fake_last_body "gh api POST repos/$R/issues/7/comments")"
  assert_contains "$body" '再请合并检查跑一次'
  assert_equal "${body##*$'\n'}" "<!-- pr-guard: codex-thumbs head=$H summon=10 -->"
  refute_contains "$body" '@codex'
}

@test "a 👍 head parked on red CI is woken again once a rerun turns the same head green" {
  comments "$(summoned 90)" "$(thumbs_comment 11 85)" "$(alert_comment 12 ci - 70)"
  pr_reactions "$(codex_reaction_at +1 88)"
  summon_reactions
  one_pr unstable 65
  sweep
  refute_writes
  one_pr clean 65
  sweep
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  assert_contains "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "<!-- pr-guard: codex-thumbs head=$H summon=10 -->"
}

@test "two re-woken merge checks later: one stalled alert, no fourth codex-thumbs" {
  one_pr clean 61
  comments "$(summoned 300)" "$(thumbs_comment 11 280)" "$(thumbs_comment 12 200)" "$(thumbs_comment 13 100)"
  pr_reactions "$(codex_reaction_at +1 290)"
  summon_reactions
  sweep
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  body="$(fake_last_body "gh api POST repos/$R/issues/7/comments")"
  assert_contains "$body" '合并检查跑了 3 次都没合上'
  assert_contains "$body" "<!-- pr-guard: alert head=$H reason=stalled until=- -->"
  refute_contains "$body" 'codex-thumbs'
}

@test "a 👍 on the summon comment counts too" {
  one_pr clean 3
  comments "$(summoned 8)"
  pr_reactions
  summon_reactions "$(codex_reaction_at +1 6)"
  sweep
  assert_contains "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "pr-guard: codex-thumbs head=$H"
}

@test "a 👍 from before the latest summon is not a sign-off; the silent Codex goes to Claude" {
  one_pr clean 3
  comments "$(summoned 8)"
  pr_reactions "$(codex_reaction_at +1 10)"
  summon_reactions
  sweep
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  assert_contains "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "<!-- pr-guard: codex-silent head=$H reason=silent -->"
}

@test "silent: 5 minutes with no reaction, comment or review after the summon hands the head to Claude" {
  one_pr clean 4
  comments "$(summoned 4)"
  no_reactions
  sweep
  refute_called "gh api POST repos/$R/issues/7/comments"
  one_pr clean 6
  comments "$(summoned 6)"
  sweep
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  assert_contains "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "reason=silent -->"
  assert_contains "$(cat "$GITHUB_STEP_SUMMARY")" "handed $LABEL to Claude (silent)"
}

@test "timeout: Codex's 👀 holds the handoff until 20 minutes" {
  one_pr clean 8
  comments "$(summoned 8)"
  pr_reactions
  summon_reactions "$(codex_reaction_at eyes 7)"
  sweep
  refute_called "gh api POST repos/$R/issues/7/comments"
  one_pr clean 21
  comments "$(summoned 21)"
  summon_reactions "$(codex_reaction_at eyes 20)"
  sweep
  assert_contains "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "reason=timeout -->"
}

@test "timeout: a Codex status comment is activity, not a conclusion" {
  one_pr clean 3
  status_comment() { gh_comment 13 'chatgpt-codex-connector[bot]' NONE '<!-- codex-pull-request-review-summary -->
## Codex Review Summary' "$(ago "$1")"; }
  comments "$(summoned 8)" "$(status_comment 7)"
  no_reactions
  sweep
  refute_called "gh api POST repos/$R/issues/7/comments"
  comments "$(summoned 21)" "$(status_comment 20)"
  sweep
  assert_contains "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "reason=timeout -->"
}

@test "timeout: a Codex clean comment after the summon is a conclusion only when it reviewed this head" {
  one_pr clean 3
  clean_comment() { gh_comment 13 'chatgpt-codex-connector[bot]' NONE "Codex Review: Didn't find any major issues."$'\n\n'"**Reviewed commit:** \`${1:0:10}\`" "$(ago 25)"; }
  comments "$(summoned 30)" "$(clean_comment "$H")"
  no_reactions
  sweep
  refute_contains "$(fake_all_bodies)" "codex-silent"
  # 上一个 head 的 clean 评论晚于召唤才到：有动静，不算结论。
  comments "$(summoned 30)" "$(clean_comment "$OTHER")"
  sweep
  assert_contains "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "reason=timeout -->"
}

@test "a Codex conclusion that lands after the first read is seen before acting" {
  one_pr clean 3
  # 第一遍读到的只有 30 分钟前的召唤；动手前再读，Codex 已经审完了这个 head。
  fake_route "repos/$R/issues/7/comments?per_page=100" "$(json_array "$(summoned 30)")" 1
  fake_route "repos/$R/issues/7/comments?per_page=100" "$(json_array "$(summoned 30)" \
    "$(gh_comment 13 'chatgpt-codex-connector[bot]' NONE "Codex Review: Didn't find any major issues."$'\n\n'"**Reviewed commit:** \`${H:0:10}\`" "$(ago 1)")")" 2
  no_reactions
  sweep
  assert_equal "$status" 0
  refute_called "gh api POST repos/$R/issues/7/comments"
}

@test "quota: a Codex usage-limit comment after the summon hands the head to Claude at once" {
  one_pr clean 1
  comments "$(summoned 2)" "$(jq --arg at "$(ago 1)" '.created_at = $at' "$FIXTURES_DIR/codex/quota-comment.json")"
  no_reactions
  sweep
  assert_contains "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "reason=quota -->"
}

@test "a head already handed to Claude after this summon is not handed again" {
  one_pr clean 3
  comments "$(summoned 30)" \
    "$(gh_comment 12 'github-actions[bot]' NONE "换 Claude 代审。"$'\n\n'"<!-- pr-guard: fallback head=$H reason=silent -->" "$(ago 24)")"
  no_reactions
  sweep
  refute_called "gh api POST repos/$R/issues/7/comments"
}

@test "a Codex review of an older head after the summon is activity, not a conclusion" {
  one_pr clean 3
  comments "$(summoned 8)"
  reviews "$(codex_findings 4863267293 "$OTHER" 6)"
  no_reactions
  sweep
  refute_called "gh api POST repos/$R/issues/7/comments"
  comments "$(summoned 21)"
  reviews "$(codex_findings 4863267293 "$OTHER" 20)"
  sweep
  assert_contains "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "reason=timeout -->"
}

@test "unreadable reactions skip the 👍 / silence rules instead of guessing" {
  one_pr clean 30
  comments "$(summoned 30)"
  fake_route_fail "repos/$R/issues/7/reactions?per_page=100" 1
  sweep
  refute_contains "$(fake_all_bodies)" "codex-silent"
  refute_contains "$(fake_all_bodies)" "codex-thumbs"
}

@test "a summon written by claude[bot] does not count as a summon" {
  one_pr clean 3
  comments "$(gh_comment 10 'claude[bot]' NONE "$(m1_body "$H" 2)" "$(ago 30)")"
  sweep
  refute_contains "$(fake_all_bodies)" "codex-silent"
}

# ── 6d / 6e：Codex 的审查摘要（打开 PR 时的自动审查审完没意见，只把摘要改成 Completed） ──

# codex_summary <fixture> <审完 / 开审几分钟前> [审的 commit] [作者] [身份]：Codex 的审查摘要（真数据，
# 评论 6230570700）。早 2 分钟发的，之后原地改：updated_at 是审完 / 开审的时间。
codex_summary() {
  jq --arg at "$(ago "$2")" --arg c "$(ago $(($2 + 2)))" --arg sha "${3:-$H}" --arg h "$H" \
    --arg login "${4:-chatgpt-codex-connector[bot]}" --arg assoc "${5:-NONE}" '
      .body |= gsub($h; $sha) | .created_at = $c | .updated_at = $at | .author_association = $assoc
      | .user.login = $login | .user.type = (if ($login | endswith("[bot]")) then "Bot" else "User" end)' \
    "$FIXTURES_DIR/codex/$1.json"
}
SUMMARY_MARKER="<!-- pr-guard: codex-summary head=$H comment=6230570700 -->"

# stdin 里的摘要评论：把 security_review 改成正在审 H（真数据里它全是 null）。写成顶层函数而不是
# 内联在 "$(...)" 里：macOS 的 /bin/bash 3.2 会把 "$(...)" 里单引号中的 {a,b} 当花括号展开，造出几条坏 JSON。
security_running() {
  jq --arg h "$H" '.body |= sub("\"security_review\":\\{[^}]*\\}";
    "\"security_review\":{\"commit_sha\":\"" + $h + "\",\"has_any_findings\":null,\"has_unresolved_findings\":null,\"status\":\"running\"}")'
}

@test "a summary Completed on H with no findings wakes the merge check, never kicks, then waits for it" {
  one_pr clean 14
  comments "$(codex_summary summary-completed 12)"
  sweep
  assert_equal "$status" 0
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  body="$(fake_last_body "gh api POST repos/$R/issues/7/comments")"
  assert_equal "${body##*$'\n'}" "$SUMMARY_MARKER"
  refute_contains "$body" '@codex'
  assert_contains "$(cat "$GITHUB_STEP_SUMMARY")" "woke the merge check $LABEL"
  : >"$FAKE_LOG"
  comments "$(codex_summary summary-completed 12)" "$(owner_comment 11 "$body" 5)"
  sweep
  refute_writes
  assert_contains "$output" "等合并检查"
}

@test "a summary that completed under 2 minutes ago waits instead of waking or kicking" {
  one_pr clean 14
  comments "$(codex_summary summary-completed 1)"
  sweep
  refute_writes
  assert_contains "$output" "Codex 刚审完"
}

@test "a summary Completed on H does not hide a Codex review on H: that is findings, never a wake" {
  one_pr clean 14
  comments "$(codex_summary summary-completed 12)"
  reviews "$(codex_findings 4863267293 "$H" 12)"
  sweep
  refute_writes
  assert_contains "$output" "findings=1"
}

@test "a summary Running on H holds the kick; 20 minutes of Running counts as stuck and kicks" {
  one_pr clean 14
  comments "$(codex_summary summary-running 13)"
  sweep
  refute_writes
  assert_contains "$output" "Codex 正在审"
  one_pr clean 21
  comments "$(codex_summary summary-running 21)"
  sweep
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  assert_equal "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "$KICK_BODY"
}

# stdin 里的摘要评论：改成 Codex 没审成（LinearAgentTeam PR #130 的真数据：额度用完时 status 是 failed，
# has_any_findings 却是 true）。
review_failed() {
  jq '.body |= (sub("\"has_any_findings\":null,\"has_unresolved_findings\":null,\"status\":\"running\"";
    "\"has_any_findings\":true,\"has_unresolved_findings\":true,\"status\":\"failed\""))'
}

@test "a summary Failed on H is not waited for: out of quota the head goes to Claude at once, once" {
  one_pr clean 1
  comments "$(codex_summary summary-running 1 | review_failed)" "$(codex_quota_at 1)"
  sweep
  assert_equal "$status" 0
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  body="$(fake_last_body "gh api POST repos/$R/issues/7/comments")"
  assert_contains "$body" "<!-- pr-guard: codex-silent head=$H reason=quota -->"
  refute_contains "$body" '@codex'
  : >"$FAKE_LOG"
  comments "$(codex_summary summary-running 2 | review_failed)" "$(codex_quota_at 2)" "$(owner_comment 11 "$body" 1)"
  no_reactions
  sweep
  refute_called "gh api POST repos/$R/issues/7/comments"
}

@test "a summary Failed on H with quota left asks Codex again at once; on an older commit it still waits" {
  one_pr clean 1
  comments "$(codex_summary summary-running 1 "$OTHER" | review_failed)"
  sweep
  refute_writes
  comments "$(codex_summary summary-running 1 | review_failed)"
  sweep
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  assert_equal "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "$KICK_BODY"
}

@test "a summoned Codex whose summary then shows Failed hands the head to Claude; a failure before the summon does not count" {
  one_pr clean 1
  comments "$(summoned 2)" "$(codex_summary summary-running 3 | review_failed)"
  no_reactions
  sweep
  refute_called "gh api POST repos/$R/issues/7/comments"
  comments "$(summoned 2)" "$(codex_summary summary-running 1 | review_failed)"
  sweep
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  body="$(fake_last_body "gh api POST repos/$R/issues/7/comments")"
  assert_contains "$body" "Codex 没审成"
  assert_contains "$body" "<!-- pr-guard: codex-silent head=$H reason=silent -->"
}

@test "a summary whose code review Completed on H but security review is still Running on H holds the kick" {
  one_pr clean 14
  comments "$(codex_summary summary-completed 13 | security_running)"
  sweep
  refute_writes
  assert_contains "$output" "Codex 正在审"
}

@test "a summary Completed on an older commit still kicks after 10 idle minutes" {
  comments "$(codex_summary summary-completed 12 "$OTHER")"
  one_pr clean 9
  sweep
  refute_writes
  one_pr clean 11
  sweep
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  assert_equal "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "$KICK_BODY"
}

@test "a forged summary from the OWNER or github-actions is ignored: the head is kicked" {
  for who in "Melodymaifafa OWNER" "github-actions[bot] NONE"; do
    : >"$FAKE_LOG"
    one_pr clean 14
    # shellcheck disable=SC2086  # 故意拆成 login 和身份两个参数
    comments "$(codex_summary summary-completed 12 "$H" $who)"
    sweep
    assert_called "gh api POST repos/$R/issues/7/comments" 1
    assert_equal "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "$KICK_BODY"
  done
}

@test "a summoned head whose summary shows Completed on H goes to the merge check, not to Claude" {
  one_pr clean 3
  comments "$(summoned 25)" "$(codex_summary summary-completed 20)"
  no_reactions
  sweep
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  body="$(fake_last_body "gh api POST repos/$R/issues/7/comments")"
  assert_equal "${body##*$'\n'}" "$SUMMARY_MARKER"
  refute_contains "$body" 'codex-silent'
}

@test "a Codex clean comment on H counts as the first wake; 60 idle minutes later the summary wakes again, no kick" {
  receipt="$(gh_comment 13 'chatgpt-codex-connector[bot]' NONE "Codex Review: Didn't find any major issues."$'\n\n'"**Reviewed commit:** \`${H:0:10}\`" "$(ago 65)")"
  comments "$(summoned 70)" "$receipt" "$(codex_summary summary-completed 65)"
  no_reactions
  one_pr clean 30
  sweep
  refute_writes
  one_pr clean 61
  sweep
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  body="$(fake_last_body "gh api POST repos/$R/issues/7/comments")"
  assert_contains "$body" '再请合并检查跑一次'
  assert_equal "${body##*$'\n'}" "$SUMMARY_MARKER"
}

# ── 信任：claude[bot] / 非 OWNER 写的标记一律不算 ──

@test "forged M1/M2/M4 and a contributor M4 do not make the head referenced" {
  for f in claude-bot-m1-comment claude-bot-fallback-comment claude-bot-clean-comment contributor-clean-comment; do
    : >"$FAKE_LOG"
    one_pr clean 45
    comments "$(cat "$FIXTURES_DIR/forged/$f.json")"
    sweep
    assert_called "gh api POST repos/$R/issues/7/comments" 1
  done
}

@test "a forged no-fix alert neither parks the head nor dedupes a real alert" {
  one_pr clean 900
  comments "$(cat "$FIXTURES_DIR/forged/claude-bot-alert-comment.json")"
  sweep
  assert_equal "$(fake_last_body "gh api POST")" "$KICK_BODY"

  : >"$FAKE_LOG"
  one_pr dirty 900
  comments "$(jq --arg m "$(m6_marker "$H" conflict)" '.body = $m' "$FIXTURES_DIR/forged/claude-bot-alert-comment.json")"
  sweep
  assert_contains "$(fake_last_body "gh api POST")" "reason=conflict"
}

@test "a forged M3 is not findings and a forged M5 does not use up retries" {
  one_pr clean 45
  reviews "$(cat "$FIXTURES_DIR/forged/claude-bot-findings-review.json")"
  sweep
  refute_called "gh api POST repos/$R/pulls/7/reviews"
  assert_equal "$(fake_last_body "gh api POST")" "$KICK_BODY"

  : >"$FAKE_LOG"
  one_pr clean 200
  reviews "$(codex_findings 4863267293 "$H" 600)" \
    "$(cat "$FIXTURES_DIR/forged/claude-bot-fix-retry-review.json")" \
    "$(jq '.id = 99' "$FIXTURES_DIR/forged/claude-bot-fix-retry-review.json")"
  sweep
  assert_called "gh api POST repos/$R/pulls/7/reviews" 1
}

@test "a forged kick by claude[bot] does not count toward the kick cap" {
  one_pr clean 300
  forged() { gh_comment "$1" 'claude[bot]' NONE "$(m1_body "$H" kick)" "$(ago "$2")"; }
  comments "$(forged 1 250)" "$(forged 2 180)" "$(forged 3 120)"
  sweep
  assert_equal "$(fake_last_body "gh api POST")" "$KICK_BODY"
  refute_called "reason=stalled"
}

# ── 动手前复查 head ──

@test "no write when the head moves between reading and acting" {
  local pr moved
  pr="$(pr_json 7 clean 900)"
  moved="$(pr_json 7 clean 900 "$OTHER")"
  fake_route "repos/$R/pulls?state=open&per_page=100" "$(json_array "$pr")"
  # 第一遍读一次、动手前再读一次，都还是 H；写之前那次复查 head 已经变了。
  fake_route "repos/$R/pulls/7" "$pr" 1
  fake_route "repos/$R/pulls/7" "$pr" 2
  fake_route "repos/$R/pulls/7" "$moved" 3
  sweep
  assert_equal "$status" 0
  refute_writes
}

# ── dry / off ──

@test "dry mode writes would-lines to the summary and performs zero writes" {
  export SWEEP_MODE=dry PUSHOVER_TOKEN=t PUSHOVER_USER=u
  local conflict kickme fixme offbase
  conflict="$(pr_json 1 dirty 900)"
  kickme="$(pr_json 7 clean 900)"
  fixme="$(pr_json 8 clean 900)"
  offbase="$(pr_json 9 clean 900 "$H" main)"
  fake_route "repos/$R/pulls?state=open&per_page=100" "$(json_array "$conflict" "$kickme" "$fixme" "$offbase")"
  fake_route "repos/$R/pulls/1" "$conflict"
  fake_route "repos/$R/pulls/7" "$kickme"
  fake_route "repos/$R/pulls/8" "$fixme"
  fake_route "repos/$R/pulls/9" "$offbase"
  for n in 1 8 9; do
    fake_route "repos/$R/issues/$n/comments?per_page=100" '[]'
    fake_route "repos/$R/pulls/$n/reviews?per_page=100" '[]'
  done
  fake_route "repos/$R/pulls/8/reviews?per_page=100" "$(json_array "$(codex_findings)")"
  sweep
  assert_equal "$status" 0
  refute_writes
  summary="$(cat "$GITHUB_STEP_SUMMARY")"
  assert_contains "$summary" "would alert $LABEL reason=conflict"
  assert_contains "$summary" "would kick $LABEL"
  assert_contains "$summary" "would retry fix $LABEL"
  assert_contains "$summary" "would alert $LABEL reason=unwatched"
}

@test "SWEEP_MODE off or unset does nothing at all" {
  export SWEEP_MODE=off
  sweep
  assert_equal "$status" 0
  assert_equal "$(fake_calls)" ""
  unset SWEEP_MODE
  sweep
  assert_equal "$status" 0
  assert_equal "$(fake_calls)" ""
}

# ── 仓库、PR 筛选 ──

@test "discovery: owned, unarchived repos of any default branch; drafts, forks, opt-outs and momo's agent/* PRs are skipped" {
  export ONLY_REPOS=""
  fake_route "repos/Melodymaifafa/gh-workflows/pulls?state=open&per_page=100" '[]'
  fake_route "repos/Melodymaifafa/main-default/pulls?state=open&per_page=100" '[]'
  fake_route "repos/$R/pulls?state=open&per_page=100" "$(json_array \
    "$(pr_json 3 clean 900 "$H" develop true)" \
    "$(pr_json 4 clean 900 "$H" develop false '[no-claude] wip')" \
    "$(pr_json 5 clean 900 "$H" develop false '[no-codex-merge] x')" \
    "$(pr_json 6 clean 900 "$H" develop false 'x' someone/fork)" \
    "$(pr_json 8 clean 900 | jq '.head.ref = "agent/mel-9"')")"
  sweep
  assert_equal "$status" 0
  assert_called "gh api GET repos/Melodymaifafa/gh-workflows/pulls"
  assert_called "gh api GET repos/Melodymaifafa/main-default/pulls"
  refute_called "old-archived"
  refute_called "someone-elses"
  refute_called "repos/$R/pulls/"
  # 没有要管的 PR：不读调用桩。
  refute_called "/contents/"
  refute_writes
}

@test "backlog shape: quota-only PR kicked, conflicted PR alerted once, empty repo costs one list call" {
  export ONLY_REPOS="private-caller, main-default"
  local quota conflicted
  quota="$(pr_json 7 clean 900)"
  conflicted="$(pr_json 1 dirty 70000 "$OTHER")"
  fake_route "repos/$R/pulls?state=open&per_page=100" "$(json_array "$quota" "$conflicted")"
  fake_route "repos/$R/pulls/7" "$quota"
  fake_route "repos/$R/pulls/1" "$conflicted"
  comments "$(cat "$FIXTURES_DIR/codex/quota-comment.json")"
  fake_route "repos/$R/issues/1/comments?per_page=100" '[]'
  fake_route "repos/$R/pulls/1/reviews?per_page=100" "$(json_array "$(codex_findings 1 "$OTHER" 70000)")"
  fake_route "repos/Melodymaifafa/main-default/pulls?state=open&per_page=100" '[]'
  sweep
  assert_equal "$status" 0
  assert_called "main-default" 1
  refute_called "main-default/contents"
  assert_called "gh api POST" 2
  assert_equal "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "$KICK_BODY"
  assert_contains "$(fake_last_body "gh api POST repos/$R/issues/1/comments")" \
    "<!-- pr-guard: alert head=$OTHER reason=conflict until=- -->"
}

@test "one broken PR does not stop the others, and the sweep exits 1" {
  local bad good
  bad="$(pr_json 1 clean 900)"
  good="$(pr_json 7 clean 900)"
  fake_route "repos/$R/pulls?state=open&per_page=100" "$(json_array "$bad" "$good")"
  fake_route "repos/$R/pulls/1" "$bad"
  fake_route "repos/$R/pulls/7" "$good"
  # PR #1 没有评论 fixture → 假 gh exit 97
  sweep
  assert_equal "$status" 1
  assert_contains "$output" "$LABEL 巡检出错"
  assert_called "gh api POST repos/$R/issues/7/comments" 1
}

@test "invariant: no sweeper alert or retry body contains trigger text" {
  export PUSHOVER_TOKEN=t PUSHOVER_USER=u
  one_pr dirty 900
  sweep
  one_pr clean 200
  reviews "$(codex_findings)" "$(m5_review 5 400)" "$(m5_review 6 300)"
  sweep
  reviews "$(codex_findings)"
  sweep
  comments "$(kick_comment 1 300)" "$(kick_comment 2 200)" "$(kick_comment 3 100)"
  reviews
  sweep
  comments
  one_pr clean 900 main
  sweep
  no_stub "$R"
  one_pr clean 900
  sweep
  local line body n=0
  while IFS= read -r line; do
    n=$((n + 1))
    case "$line" in *"gh api POST"*|curl*) ;; *) continue ;; esac
    body="$(cat "$FAKE_DIR/bodies/$n")"
    case "$body" in *"pr-guard: alert"*|*"fix-retry:"*|"") ;; *) continue ;; esac
    refute_contains "$body" "@codex review"
    refute_contains "$body" "claude-review-clean:"
  done <"$FAKE_LOG"
  assert_contains "$(fake_all_bodies)" "reason=conflict"
  assert_contains "$(fake_all_bodies)" "reason=retry-exhausted"
  assert_contains "$(fake_all_bodies)" "fix-retry: head=$H"
  assert_contains "$(fake_all_bodies)" "reason=stalled"
  assert_equal "$(fake_count "reason=unwatched")" 2
}

# ── 集成分支：从调用桩读 base_branch ──

@test "integration_base: 0 with the stub's base; 3 for 404 or an inline copy; 4 for 403, other errors or a bad value" {
  load_integration_base
  run integration_base "$R"
  assert_equal "$status" 0
  assert_equal "$output" develop

  no_stub "$R"
  run integration_base "$R"
  assert_equal "$status" 3

  stub "$R" "$INLINE_YAML"
  run integration_base "$R"
  assert_equal "$status" 3

  : >"$FAKE_LOG"
  stub_fail "$R" 403
  run integration_base "$R"
  assert_equal "$status" 4
  # 403 就停，不再去试第二个文件。
  refute_called "self-codex-approved-merge.yml"

  stub_fail "$R" 502
  run integration_base "$R"
  assert_equal "$status" 4
  # 没有 JSON 的错误（网络断了之类）
  rm -f "$FAKE_GH_DIR/api/GET/$(fake_route_key "repos/$R/contents/$WF/codex-approved-merge.yml").json"
  run integration_base "$R"
  assert_equal "$status" 4

  local bad
  # shellcheck disable=SC2016  # 字面量 ${{ }}
  # `-` 是主循环里「没接入」的占位值，必须读不进来。
  for bad in '${{ vars.BASE }}' 'feat/../x' 'develop#x' '"a b"' '' "$(printf 'a%.0s' {1..101})" \
    - . / -x a//b feat/ x. feat/.x; do
    stub "$R" "$(stub_yaml "$bad")"
    run integration_base "$R"
    assert_equal "$status" 4
  done
}

@test "integration_base: quoted values, trailing comments and a missing base_branch parse" {
  load_integration_base
  local line want
  while IFS='|' read -r line want; do
    stub "$R" "$(stub_yaml "$line")"
    run integration_base "$R"
    assert_equal "$status" 0
    assert_equal "$output" "$want"
  done <<'EOF'
develop|develop
"release/2.0"|release/2.0
'feat/some_x'|feat/some_x
main   # 集成分支|main
"feat/y" # 注释|feat/y
EOF
  stub "$R" "$(stub_yaml)"
  run integration_base "$R"
  assert_equal "$output" develop

  stub "$R" "$(stub_yaml main | sed "s#uses: \(.*\)#uses: '\1'#")"
  run integration_base "$R"
  assert_equal "$output" main
}

@test "the caller stub is read with GH_TOKEN; a leftover SWEEP_READ_TOKEN is ignored" {
  export SWEEP_READ_TOKEN=stale-pat
  one_pr clean 900
  sweep
  assert_equal "$status" 0
  assert_contains "$(fake_calls "contents/$WF/codex-approved-merge.yml")" "[token=owner-pat]"
  refute_contains "$(fake_calls "contents/$WF/codex-approved-merge.yml")" "stale-pat"
  assert_contains "$(fake_calls "gh api POST")" "[token=owner-pat]"
}

@test "a main-default repo onboarded with base main: its main PR is swept, its develop PR is unwatched" {
  export ONLY_REPOS=main-default
  local M=Melodymaifafa/main-default into_main into_develop
  stub "$M" "$(stub_yaml main)"
  into_main="$(repo_pr "$M" 1 dirty 900 main)"
  into_develop="$(repo_pr "$M" 2 clean 900 develop)"
  fake_route "repos/$M/pulls?state=open&per_page=100" "$(json_array "$into_main" "$into_develop")"
  fake_route "repos/$M/pulls/1" "$into_main"
  fake_route "repos/$M/pulls/2" "$into_develop"
  for n in 1 2; do
    fake_route "repos/$M/issues/$n/comments?per_page=100" '[]'
    fake_route "repos/$M/pulls/$n/reviews?per_page=100" '[]'
  done
  sweep
  assert_equal "$status" 0
  assert_contains "$output" "$M: 集成分支 main"
  assert_contains "$(fake_last_body "gh api POST repos/$M/issues/1/comments")" "这个 PR 和 main 有冲突"
  body="$(fake_last_body "gh api POST repos/$M/issues/2/comments")"
  assert_contains "$body" "只管打向 main 的 PR"
  assert_contains "$body" "reason=unwatched"

  # 冲突解了：打向 main 的 PR 照常叫审。
  : >"$FAKE_LOG"
  into_main="$(repo_pr "$M" 1 clean 900 main)"
  fake_route "repos/$M/pulls?state=open&per_page=100" "$(json_array "$into_main")"
  fake_route "repos/$M/pulls/1" "$into_main"
  sweep
  assert_equal "$(fake_last_body "gh api POST repos/$M/issues/1/comments")" "$KICK_BODY"
}

@test "an unreadable stub falls back to develop-only: develop-default repo swept, main-default skipped, one warning" {
  export ONLY_REPOS="private-caller, main-default"
  local M=Melodymaifafa/main-default into_main
  stub_fail "$R" 403
  stub_fail "$M" 403
  into_main="$(pr_json 2 clean 900 "$H" main)"
  fake_route "repos/$R/pulls?state=open&per_page=100" "$(json_array "$(pr_json 7 clean 900)" "$into_main")"
  fake_route "repos/$R/pulls/7" "$(pr_json 7 clean 900)"
  fake_route "repos/$M/pulls?state=open&per_page=100" "$(json_array "$(repo_pr "$M" 1 clean 900)")"
  sweep
  assert_equal "$status" 0
  # 旧规则：develop 仓库里合进 develop 的照常叫审，别的一概不碰。
  assert_called "gh api POST" 1
  assert_equal "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "$KICK_BODY"
  refute_called "repos/$R/pulls/2"
  refute_called "repos/$M/pulls/1"
  refute_called "reason=unwatched"
  assert_equal "$(grep -c '::warning::' <<<"$output")" 1
  assert_contains "$output" "::warning::2 个仓库读不到合并调用桩"
  assert_contains "$output" "CODEX_TRIGGER_TOKEN 缺 Contents 权限"
  assert_contains "$output" "$LABEL"
  refute_contains "$output" "private-caller"
}

@test "a repo without shared automation: one unwatched alert per head after 60 idle minutes, never a kick or M5" {
  export PUSHOVER_TOKEN=t PUSHOVER_USER=u
  local how
  for how in missing inline; do
    : >"$FAKE_LOG"
    comments
    if [ "$how" = missing ]; then no_stub "$R"; else stub "$R" "$INLINE_YAML"; fi
    reviews "$(codex_findings 4863267293 "$H" 900)"
    one_pr clean 59
    sweep
    assert_equal "$status" 0
    refute_writes

    one_pr clean 900
    sweep
    assert_equal "$status" 0
    assert_called "curl" 1
    assert_called "gh api POST" 1
    curl_line="$(grep -n '^curl' "$FAKE_LOG" | cut -d: -f1)"
    post_line="$(grep -n '^gh api POST' "$FAKE_LOG" | cut -d: -f1)"
    [ "$curl_line" -lt "$post_line" ]
    body="$(fake_last_body "gh api POST repos/$R/issues/7/comments")"
    assert_contains "$body" "没接共享的审查自动化"
    assert_contains "$body" "<!-- pr-guard: alert head=$H reason=unwatched until=- -->"
    refute_contains "$body" "@codex review"

    # 同一个 head：已经空闲够了，但有标记，不再推。
    : >"$FAKE_LOG"
    comments "$(gh_comment 5 Melodymaifafa OWNER "$body" "$(ago 120)")"
    sweep
    refute_writes
  done
}

@test "a repo without shared automation is named every run, even once its head is already alerted" {
  no_stub "$R"
  reviews "$(codex_findings 4863267293 "$H" 900)"
  one_pr clean 900

  # 第一轮：告警照旧写一次，同时点名这个仓库并给出接入命令。
  sweep
  assert_equal "$status" 0
  assert_contains "$output" "::warning::1 个仓库有开着的 PR 但没接共享自动化"
  assert_contains "$output" "./onboard.sh <仓库> <python|node>"
  assert_contains "$output" "$LABEL"
  refute_contains "$output" "private-caller"
  assert_contains "$(cat "$GITHUB_STEP_SUMMARY")" "没接共享自动化却有开着的 PR（1 个仓库"
  # onboard.sh 自己拼 owner，只给名字。
  assert_contains "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "./onboard.sh ${R#*/} <python|node>"

  # 第二轮：这个 head 已经有告警标记，一个字都不再写进 PR —— 但仓库级的点名照旧，
  # 不跟着 head 去重（MEL-308：漏接的仓库告完一次就彻底没声音，卡了两周）。
  : >"$FAKE_LOG"; : >"$GITHUB_STEP_SUMMARY"
  comments "$(alert_comment 5 unwatched - 120)"
  sweep
  assert_equal "$status" 0
  refute_writes
  assert_contains "$output" "::warning::1 个仓库有开着的 PR 但没接共享自动化"
  assert_contains "$(cat "$GITHUB_STEP_SUMMARY")" "没接共享自动化却有开着的 PR（1 个仓库"
  refute_contains "$output" "private-caller"
}

@test "a repo with the shared stub is never named as unonboarded" {
  one_pr clean 900
  sweep
  assert_equal "$status" 0
  refute_contains "$output" "没接共享自动化却有开着的 PR"
  refute_contains "$(cat "$GITHUB_STEP_SUMMARY")" "没接共享自动化却有开着的 PR"
}

@test "a PR off the integration branch: one unwatched alert per head, a new head alerts again" {
  one_pr clean 900 main
  sweep
  assert_called "gh api POST" 1
  body="$(fake_last_body "gh api POST repos/$R/issues/7/comments")"
  assert_equal "$body" "🤖 巡检：自动审查和合并只管打向 develop 的 PR，这个 PR 不会有人管。请把 base 改成 develop，或关掉。

<!-- pr-guard: alert head=$H reason=unwatched until=- -->"

  : >"$FAKE_LOG"
  comments "$(gh_comment 5 Melodymaifafa OWNER "$body" "$(ago 120)")"
  sweep
  refute_writes

  # 推了新提交：新 head，再告一次。
  : >"$FAKE_LOG"
  pr="$(pr_json 7 clean 900 "$OTHER" main)"
  fake_route "repos/$R/pulls?state=open&per_page=100" "$(json_array "$pr")"
  fake_route "repos/$R/pulls/7" "$pr"
  sweep
  assert_called "gh api POST" 1
  assert_contains "$(fake_last_body "gh api POST")" "alert head=$OTHER reason=unwatched"
}

@test "unwatched beats conflict and parked: an unwatched, conflicting, parked PR gets only the unwatched alert" {
  local how body
  for how in offbase missing; do
    : >"$FAKE_LOG"
    if [ "$how" = missing ]; then no_stub "$R"; one_pr dirty 900; else stub "$R" "$(stub_yaml develop)"; one_pr dirty 900 main; fi
    comments "$(alert_comment 5 no-fix)"
    sweep
    assert_equal "$status" 0
    assert_called "gh api POST" 1
    body="$(fake_last_body "gh api POST repos/$R/issues/7/comments")"
    assert_contains "$body" "reason=unwatched"
    refute_contains "$body" "冲突"
  done
}

# ── 公开日志不出现私有仓库 ──

@test "private repo: logs and summary show only the opaque label, never the name, PR number or SHA" {
  export PUSHOVER_TOKEN=t PUSHOVER_USER=u
  # 私有仓库的集成分支名也不能进日志。
  local B=feat/secret-branch conflict kickme bad offbase
  stub "$R" "$(stub_yaml "$B")"
  conflict="$(pr_json 1 dirty 900 "$H" "$B")"
  kickme="$(pr_json 7 clean 900 "$H" "$B")"
  bad="$(pr_json 3 clean 900 "$H" "$B")"
  offbase="$(pr_json 4 clean 900 "$H" main)"
  fake_route "repos/$R/pulls?state=open&per_page=100" "$(json_array "$conflict" "$kickme" "$bad" "$offbase")"
  fake_route "repos/$R/pulls/1" "$conflict"
  fake_route "repos/$R/pulls/7" "$kickme"
  fake_route "repos/$R/pulls/3" "$bad"
  fake_route "repos/$R/pulls/4" "$offbase"
  for n in 1 4; do
    fake_route "repos/$R/issues/$n/comments?per_page=100" '[]'
    fake_route "repos/$R/pulls/$n/reviews?per_page=100" '[]'
  done
  # PR #3 没有评论 fixture → 假 gh 报错（报错里带仓库名）
  for mode in dry live; do
    : >"$FAKE_LOG"; : >"$GITHUB_STEP_SUMMARY"
    SWEEP_MODE=$mode run bash "$REPO_ROOT/scripts/pr-sweep.sh"
    assert_equal "$status" 1
    local all; all="$output$(cat "$GITHUB_STEP_SUMMARY")"
    assert_contains "$all" "$LABEL"
    refute_contains "$all" "private-caller"
    refute_contains "$all" "#1"
    refute_contains "$all" "#7"
    refute_contains "$all" "#3"
    refute_contains "$all" "#4"
    refute_contains "$all" "${H:0:7}"
    refute_contains "$all" "secret-branch"
  done
  # Pushover 和 PR 评论是私人通道，照写真名和分支名。
  assert_contains "$(fake_calls curl)" "$R#4"
  assert_contains "$(fake_last_body "gh api POST repos/$R/issues/1/comments")" "这个 PR 和 $B 有冲突"
  assert_contains "$(fake_last_body "gh api POST repos/$R/issues/4/comments")" "把 base 改成 $B"
  assert_equal "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "$KICK_BODY"

  # 读不到调用桩、没接自动化：日志同样只有标签。
  for setup_stub in "stub_fail $R 403" "no_stub $R"; do
    : >"$FAKE_LOG"; : >"$GITHUB_STEP_SUMMARY"
    $setup_stub
    sweep
    all="$output$(cat "$GITHUB_STEP_SUMMARY")"
    refute_contains "$all" "private-caller"
    refute_contains "$all" "secret-branch"
    refute_contains "$all" "FAKE"
  done

  # 列 PR 失败：只有标签和通用警告。
  : >"$FAKE_LOG"
  fake_route_fail "repos/$R/pulls?state=open&per_page=100" 1 '{"message":"Not Found"}'
  sweep
  assert_contains "$output" "::warning::$LABEL 列 PR 失败"
  refute_contains "$output" "private-caller"
}

@test "public repo: logs and summary may show the name, PR number and SHA" {
  export ONLY_REPOS=gh-workflows
  local pr
  pr="$(pr_json 7 clean 900 | jq --arg r "$PUB" '.base.repo.full_name = $r | .head.repo.full_name = $r')"
  fake_route "repos/$PUB/pulls?state=open&per_page=100" "$(json_array "$pr")"
  fake_route "repos/$PUB/pulls/7" "$pr"
  fake_route "repos/$PUB/issues/7/comments?per_page=100" '[]'
  fake_route "repos/$PUB/pulls/7/reviews?per_page=100" '[]'
  # 本仓库的 codex-approved-merge.yml 是定义本身，调用桩是 self-codex-approved-merge.yml。
  stub "$PUB" "$INLINE_YAML"
  stub "$PUB" "$(stub_yaml develop)" self-codex-approved-merge.yml
  sweep
  assert_equal "$status" 0
  assert_contains "$output" "$PUB: 集成分支 develop"
  assert_contains "$output" "$PUB#7 (${H:0:7}): idle="
  assert_contains "$(cat "$GITHUB_STEP_SUMMARY")" "kicked $PUB#7 (${H:0:7})"
}

# ── pr-sweeper.yml 的 run 块 ──

@test "workflow: SWEEP_MODE resolves to off when unset or unknown; dispatch dry_run downgrades live" {
  unset SWEEP_MODE DRY_RUN
  run run_block "$SWEEPER" "Resolve sweep mode"
  assert_equal "$(step_output mode)" off
  SWEEP_MODE=bogus run run_block "$SWEEPER" "Resolve sweep mode"
  assert_equal "$(step_output mode)" off
  SWEEP_MODE=live DRY_RUN=true run run_block "$SWEEPER" "Resolve sweep mode"
  assert_equal "$(step_output mode)" dry
  SWEEP_MODE=live DRY_RUN='' run run_block "$SWEEPER" "Resolve sweep mode"
  assert_equal "$(step_output mode)" live
  SWEEP_MODE=dry run run_block "$SWEEPER" "Resolve sweep mode"
  assert_equal "$(step_output mode)" dry
}

@test "workflow: the sweep step refuses to run without the PAT" {
  GH_TOKEN="" run run_block "$SWEEPER" "Sweep open PRs"
  assert_equal "$status" 1
  assert_contains "$output" "CODEX_TRIGGER_TOKEN"
}

@test "workflow: the sweep step reads the repos input from the event file, not env" {
  cd "$REPO_ROOT"
  export GITHUB_EVENT_PATH="$BATS_TEST_TMPDIR/event.json"
  echo '{"inputs":{"repos":"private-caller"}}' >"$GITHUB_EVENT_PATH"
  one_pr clean 900
  ONLY_REPOS="" run run_block "$SWEEPER" "Sweep open PRs"
  assert_equal "$status" 0
  refute_called "gh-workflows/pulls"
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  refute_contains "$(sed -n '/- name: Sweep open PRs/,/run: |/p' "$REPO_ROOT/$SWEEPER")" "inputs.repos"
}

@test "workflow: a failed sweep alerts only after a successful previous run" {
  export REPO=Melodymaifafa/gh-workflows PUSHOVER_TOKEN=t PUSHOVER_USER=u RUN_URL=https://x/run/1
  runs="repos/$REPO/actions/workflows/pr-sweeper.yml/runs?status=completed&per_page=1"
  fake_route "$runs" '{"workflow_runs":[{"conclusion":"success"}]}'
  run run_block "$SWEEPER" "Alert when the sweep starts failing"
  assert_equal "$status" 0
  assert_called "curl" 1
  assert_contains "$(fake_last_body curl)" "https://x/run/1"

  : >"$FAKE_LOG"
  fake_route "$runs" '{"workflow_runs":[{"conclusion":"failure"}]}'
  run run_block "$SWEEPER" "Alert when the sweep starts failing"
  assert_equal "$status" 0
  refute_called "curl"
}

@test "workflow: the 45-day quiet alert fires once, on the run that crosses the line" {
  export REPO=Melodymaifafa/gh-workflows PUSHOVER_TOKEN=t PUSHOVER_USER=u FAKE_NOW=2026-09-18T12:00:00Z
  runs="repos/$REPO/actions/workflows/pr-sweeper.yml/runs?status=completed&per_page=1"
  fake_route "repos/$REPO/commits?per_page=1" '[{"commit":{"committer":{"date":"2026-08-04T11:50:00Z"}}}]'
  # 45 天整是 09-18 11:50；上一轮 11:37 还没到 → 推。
  fake_route "$runs" '{"workflow_runs":[{"run_started_at":"2026-09-18T11:37:00Z"}]}'
  run run_block "$SWEEPER" "Alert when gh-workflows goes quiet"
  assert_equal "$status" 0
  assert_called "curl" 1

  # 上一轮 11:52 已经过线（那一轮推过了）→ 不再推。
  : >"$FAKE_LOG"
  fake_route "$runs" '{"workflow_runs":[{"run_started_at":"2026-09-18T11:52:00Z"}]}'
  run run_block "$SWEEPER" "Alert when gh-workflows goes quiet"
  refute_called "curl"

  # 最近有提交 → 不推。
  : >"$FAKE_LOG"
  fake_route "repos/$REPO/commits?per_page=1" '[{"commit":{"committer":{"date":"2026-09-10T00:00:00Z"}}}]'
  fake_route "$runs" '{"workflow_runs":[]}'
  run run_block "$SWEEPER" "Alert when gh-workflows goes quiet"
  assert_equal "$status" 0
  refute_called "curl"
}

@test "workflow: keepalive calls the enable endpoint and never fails the job" {
  export REPO=Melodymaifafa/gh-workflows
  run run_block "$SWEEPER" "Keep the schedule alive"
  assert_equal "$status" 0
  assert_called "gh api PUT repos/$REPO/actions/workflows/pr-sweeper.yml/enable" 1
  fake_route_fail -X PUT "repos/$REPO/actions/workflows/pr-sweeper.yml/enable" 1
  run run_block "$SWEEPER" "Keep the schedule alive"
  assert_equal "$status" 0
}

# quota_trail <M5 个数>：每次 M5 之后 10 分钟都撞了额度（不计数），最后一个 until 已过。
quota_trail() {
  local k m5s=() alerts=() at
  for ((k = 1; k <= $1; k++)); do
    at=$((700 - k * 100))
    m5s+=("$(m5_review "$((10 + k))" "$at")")
    alerts+=("$(alert_comment "$((20 + k))" fix-quota "$((NOW_EPOCH - 60))" "$((at - 10))")")
  done
  reviews "$(codex_findings 4863267293 "$H" 800)" "${m5s[@]}"
  comments "${alerts[@]}"
}

@test "retries that all hit quota still stop at 6 M5s with one retry-exhausted alert" {
  one_pr clean 70
  quota_trail 6
  sweep
  assert_contains "$output" "retries=0"
  refute_called "gh api POST repos/$R/pulls/7/reviews"
  assert_called "reason=retry-exhausted" 1
  assert_contains "$(fake_last_body "gh api POST")" "试了 6 次都卡在 Claude 额度上"
}

@test "five quota-ended retries still leave room for one more" {
  one_pr clean 70
  quota_trail 5
  sweep
  assert_called "gh api POST repos/$R/pulls/7/reviews" 1
  refute_called "reason=retry-exhausted"
}

@test "the private label is keyed, so hashing a guessed name does not match it" {
  one_pr clean 10
  sweep
  assert_contains "$output" "$LABEL"
  refute_contains "$output" "repo-$(printf '%s' "$R" | sha256sum | cut -c1-8)"
}

@test "without any key the private label carries no hash at all" {
  one_pr clean 10
  GH_TOKEN="" LABEL_KEY="" run bash "$REPO_ROOT/scripts/pr-sweep.sh"
  assert_contains "$output" "repo-private"
  refute_contains "$output" "private-caller"
}

# ── Codex 额度（全局，记在 gh-workflows 的一条 issue 里） ──

QUOTA_ISSUES="gh api POST repos/Melodymaifafa/gh-workflows/issues"
QUOTA_PATCH="gh api PATCH repos/Melodymaifafa/gh-workflows/issues/40"
claude_review_on() { gh_review "$1" Melodymaifafa OWNER "$2" "$(m3_body "$2")" "$(ago "$3")"; }

@test "quota: a fresh usage-limit answer is recorded, and the head goes straight to Claude without @codex review" {
  one_pr clean 11
  comments "$(codex_quota_at 11)"
  sweep
  assert_equal "$status" 0
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  assert_equal "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "🤖 Codex 审查额度用完了，这次请 Claude 审。北京时间 09-18 20:49 之后再试 Codex。

<!-- codex-review-head: $H -->
<!-- pr-sweeper: kick -->
<!-- pr-guard: codex-silent head=$H reason=quota -->"
  q=$((NOW_EPOCH - 660))
  assert_called "$QUOTA_ISSUES" 1
  assert_contains "$(fake_last_body "$QUOTA_ISSUES")" "<!-- codex-quota-state: hit=$q until=$((q + 3600)) strikes=1 -->"
  assert_contains "$(cat "$GITHUB_STEP_SUMMARY")" "handed $LABEL to Claude (quota)"
}

@test "quota: while Codex is out, a fix round's head goes to Claude at once with its round, no 6-minute cooldown" {
  no_held_runs
  quota_state "$((NOW_EPOCH - 1800))" "$((NOW_EPOCH + 1800))" 1
  one_pr clean 2
  comments "$(m7_comment 1 2 2)"
  reviews "$(claude_review_on 4863267293 "$OTHER" 3)"
  sweep
  assert_called "gh api POST repos/$R/issues/7/comments" 1
  assert_equal "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "🤖 Codex 审查额度用完了，这次请 Claude 审。北京时间 09-18 20:30 之后再试 Codex。

<!-- codex-review-head: $H -->
<!-- fix-round: 2 -->
<!-- pr-guard: codex-silent head=$H reason=quota -->"
  refute_called "gh api PATCH"
  refute_called "$QUOTA_ISSUES"
}

@test "quota: a head handed to Claude in place of a summon is not summoned or handed again" {
  no_held_runs
  quota_state "$((NOW_EPOCH - 1800))" "$((NOW_EPOCH + 1800))" 1
  one_pr clean 3
  comments "$(m7_comment 1 2 9)" "$(owner_comment 10 "🤖 Codex 审查额度用完了，这次请 Claude 审。"$'\n\n'"<!-- codex-review-head: $H -->"$'\n'"<!-- fix-round: 2 -->"$'\n'"<!-- pr-guard: codex-silent head=$H reason=quota -->" 3)"
  no_reactions
  sweep
  refute_called "gh api POST repos/$R/issues/7/comments"
}

@test "quota: once the retry time passes, the next kick asks Codex again" {
  quota_state "$((NOW_EPOCH - 7200))" "$((NOW_EPOCH - 60))" 1
  one_pr clean 900
  sweep
  assert_equal "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "$KICK_BODY"
  refute_called "gh api PATCH"
  refute_called "$QUOTA_ISSUES"
}

@test "quota: Codex still out at the retry time doubles the wait" {
  quota_state "$((NOW_EPOCH - 7200))" "$((NOW_EPOCH - 3600))" 1
  one_pr clean 1
  comments "$(summoned 3)" "$(codex_quota_at 2 11)"
  no_reactions
  sweep
  q=$((NOW_EPOCH - 120))
  assert_called "$QUOTA_PATCH" 1
  assert_contains "$(fake_last_body "$QUOTA_PATCH")" "<!-- codex-quota-state: hit=$q until=$((q + 7200)) strikes=2 -->"
  assert_contains "$(fake_last_body "$QUOTA_PATCH")" "北京时间 09-18 21:58 之后再试 Codex"
  assert_equal "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "🤖 Codex 审查额度用完了，这次请 Claude 审。北京时间 09-18 21:58 之后再试 Codex。

<!-- pr-guard: codex-silent head=$H reason=quota -->"
}

@test "quota: a usage-limit answer before the retry time moves the hit, not the retry time" {
  quota_state "$((NOW_EPOCH - 1800))" "$((NOW_EPOCH + 1800))" 1
  one_pr clean 5
  comments "$(codex_quota_at 5)"
  sweep
  assert_called "$QUOTA_PATCH" 1
  assert_contains "$(fake_last_body "$QUOTA_PATCH")" "<!-- codex-quota-state: hit=$((NOW_EPOCH - 300)) until=$((NOW_EPOCH + 1800)) strikes=1 -->"
}

@test "quota: a hit more than a day after the last one starts over at one hour" {
  quota_state "$((NOW_EPOCH - 3 * 86400))" "$((NOW_EPOCH - 3 * 86400 + 28800))" 4
  one_pr clean 5
  comments "$(codex_quota_at 5)"
  sweep
  q=$((NOW_EPOCH - 300))
  assert_contains "$(fake_last_body "$QUOTA_PATCH")" "<!-- codex-quota-state: hit=$q until=$((q + 3600)) strikes=1 -->"
}

@test "quota: a Codex clean result after the hit clears the state, and the next kick asks Codex" {
  quota_state "$((NOW_EPOCH - 1800))" "$((NOW_EPOCH + 1800))" 1
  one_pr clean 20
  comments "$(gh_comment 13 'chatgpt-codex-connector[bot]' NONE "Codex Review: Didn't find any major issues." "$(ago 20)")"
  sweep
  assert_equal "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "$KICK_BODY"
  assert_contains "$(fake_last_body "$QUOTA_PATCH")" "Codex 审查额度正常。"
  assert_contains "$(fake_last_body "$QUOTA_PATCH")" "<!-- codex-quota-state: hit=$((NOW_EPOCH - 1800)) until=0 strikes=0 -->"
}

@test "quota: a usage-limit answer older than another PR's clean result is not a new hit, whichever PR is swept first" {
  quota_state "$((NOW_EPOCH - 1800))" "$((NOW_EPOCH + 1800))" 1
  local ok_pr hit_pr
  ok_pr="$(pr_json 1 clean 900)"
  hit_pr="$(pr_json 7 clean 900)"
  # 先扫 #1（10 分钟前 Codex 审完），再扫 #7（20 分钟前回的「额度用完」）。
  fake_route "repos/$R/pulls?state=open&per_page=100" "$(json_array "$ok_pr" "$hit_pr")"
  fake_route "repos/$R/pulls/1" "$ok_pr"
  fake_route "repos/$R/pulls/7" "$hit_pr"
  fake_route "repos/$R/issues/1/comments?per_page=100" \
    "$(json_array "$(gh_comment 13 'chatgpt-codex-connector[bot]' NONE "Codex Review: Didn't find any major issues." "$(ago 10)")")"
  fake_route "repos/$R/pulls/1/reviews?per_page=100" '[]'
  comments "$(codex_quota_at 20)"
  sweep
  assert_equal "$status" 0
  assert_equal "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "$KICK_BODY"
  assert_contains "$(fake_last_body "$QUOTA_PATCH")" "Codex 审查额度正常。"
  assert_contains "$(fake_last_body "$QUOTA_PATCH")" "<!-- codex-quota-state: hit=$((NOW_EPOCH - 1200)) until=0 strikes=0 -->"
}

@test "quota: a usage-limit answer on a later PR keeps an earlier PR's kick away from Codex too" {
  local kick_pr hit_pr
  kick_pr="$(pr_json 1 clean 900)"
  hit_pr="$(pr_json 7 clean 11)"
  # 先扫 #1（该 kick 了），再扫 #7（11 分钟前 Codex 回的「额度用完」）。
  fake_route "repos/$R/pulls?state=open&per_page=100" "$(json_array "$kick_pr" "$hit_pr")"
  fake_route "repos/$R/pulls/1" "$kick_pr"
  fake_route "repos/$R/pulls/7" "$hit_pr"
  fake_route "repos/$R/issues/1/comments?per_page=100" '[]'
  fake_route "repos/$R/pulls/1/reviews?per_page=100" '[]'
  comments "$(codex_quota_at 11)"
  sweep
  assert_equal "$status" 0
  refute_contains "$(fake_all_bodies)" "@codex review"
  assert_equal "$(fake_last_body "gh api POST repos/$R/issues/1/comments")" "🤖 Codex 审查额度用完了，这次请 Claude 审。北京时间 09-18 20:49 之后再试 Codex。

<!-- codex-review-head: $H -->
<!-- pr-sweeper: kick -->
<!-- pr-guard: codex-silent head=$H reason=quota -->"
  assert_contains "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "reason=quota -->"
}

@test "quota: a Codex 👍 after a summon clears the state" {
  quota_state "$((NOW_EPOCH - 1800))" "$((NOW_EPOCH - 60))" 1
  one_pr clean 3
  comments "$(summoned 8)"
  pr_reactions "$(codex_reaction_at +1 6)"
  summon_reactions
  sweep
  assert_contains "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "pr-guard: codex-thumbs head=$H"
  assert_contains "$(fake_last_body "$QUOTA_PATCH")" "until=0 strikes=0 -->"
}

@test "quota: a newer state another sweep wrote meanwhile is not overwritten" {
  # 开头读到：半小时前撞上、还在等。写回前再读：另一个巡检刚又撞上一次，等待已经加长到 2 小时。
  fake_route "$QUOTA_ROUTE" "$(quota_issue "$((NOW_EPOCH - 1800))" "$((NOW_EPOCH + 1800))" 1)" 1
  fake_route "$QUOTA_ROUTE" "$(quota_issue "$((NOW_EPOCH - 200))" "$((NOW_EPOCH + 7000))" 2)" 2
  one_pr clean 5
  comments "$(codex_quota_at 5)"
  sweep
  assert_equal "$status" 0
  refute_called "gh api PATCH"
  refute_called "$QUOTA_ISSUES"
}

@test "quota: a clear another sweep wrote meanwhile is the base this sweep's newer hit builds on" {
  # 开头读到：还在等（1 小时后再试）。写回前再读：另一个巡检已经清零。这一轮看到 5 分钟前又撞上。
  fake_route "$QUOTA_ROUTE" "$(quota_issue "$((NOW_EPOCH - 1800))" "$((NOW_EPOCH + 1800))" 1)" 1
  fake_route "$QUOTA_ROUTE" "$(quota_issue "$((NOW_EPOCH - 1800))" 0 0)" 2
  one_pr clean 5
  comments "$(codex_quota_at 5)"
  sweep
  q=$((NOW_EPOCH - 300))
  assert_called "$QUOTA_PATCH" 1
  assert_contains "$(fake_last_body "$QUOTA_PATCH")" "<!-- codex-quota-state: hit=$q until=$((q + 3600)) strikes=1 -->"
}

@test "quota: an issue another sweep opened meanwhile is not opened twice" {
  q=$((NOW_EPOCH - 660))
  fake_route "$QUOTA_ROUTE" '[]' 1
  fake_route "$QUOTA_ROUTE" "$(quota_issue "$q" "$((q + 3600))" 1)" 2
  one_pr clean 11
  comments "$(codex_quota_at 11)"
  sweep
  assert_equal "$status" 0
  refute_called "$QUOTA_ISSUES"
  refute_called "gh api PATCH"
}

@test "quota: an issue someone else opened with the same marker is ignored" {
  quota_state "$((NOW_EPOCH - 1800))" "$((NOW_EPOCH + 1800))" 1 mallory
  one_pr clean 900
  sweep
  assert_equal "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "$KICK_BODY"
  refute_called "$QUOTA_ISSUES"
}

@test "quota: dry mode only says what it would record" {
  export SWEEP_MODE=dry
  one_pr clean 11
  comments "$(codex_quota_at 11)"
  sweep
  refute_writes
  assert_contains "$(cat "$GITHUB_STEP_SUMMARY")" "Codex 额度：Codex 审查额度用完了"
  assert_contains "$(cat "$GITHUB_STEP_SUMMARY")" "would hand $LABEL to Claude (quota)"
}

@test "quota: an unreadable state counts as normal and is never written back" {
  fake_route_fail "$QUOTA_ROUTE" 1
  one_pr clean 900
  sweep
  assert_equal "$status" 0
  assert_contains "$output" "读不到 Codex 额度状态"
  assert_equal "$(fake_last_body "gh api POST repos/$R/issues/7/comments")" "$KICK_BODY"
  refute_called "$QUOTA_ISSUES"
  refute_called "gh api PATCH"
}
