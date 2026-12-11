#!/usr/bin/env bash
# schedules/ci_run.sh — ライブ日程の週次更新を GitHub Actions（Linux）で動かすランナー。
# PC の Run-LiveSchedule.ps1 と同じ流れ:
#   内部フルを Firebase Realtime Database から取得 → Agent SDK でジョブ実行 → ツアー欠落チェック
#   → 内部フルを RTDB へ書き戻す → schedules/ に差分があれば commit/push。
#
# 必要な環境変数（ワークフローが渡す）:
#   OSHIMITE_ANTHROPIC_API_KEY  … Agent SDK 用の API キー
#   LIVE_PASSPHRASE             … crypt.sh のパスフレーズ（PC の shirase-lab.github.io.passwd の中身）
#   FIREBASE_SA_KEY             … RTDB を読み書きするサービスアカウントの鍵（JSON の中身）
#   LIVE_INTERNAL_PATH          … 内部フルを置く RTDB のパス（既定 internal/live）
#   MAX_BUDGET_USD / MODEL      … 任意
#   DRY_RUN=1                   … RTDB への書き戻しと commit/push をしない
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
TMP="${RUNNER_TEMP:-$(mktemp -d)}"
label="$(TZ=Asia/Tokyo date +%F)"

: "${LIVE_PASSPHRASE:?LIVE_PASSPHRASE が未設定}"
: "${FIREBASE_SA_KEY:?FIREBASE_SA_KEY が未設定}"
INTERNAL_PATH="${LIVE_INTERNAL_PATH:-internal/live}"

export LIVE_PASSWD_FILE="$TMP/live.passwd"
export LIVE_INTERNAL_FILE="$TMP/live.internal.json"
export LIVE_CHROME="${LIVE_CHROME:-$(command -v google-chrome || command -v chromium || echo google-chrome)}"
umask 077
printf '%s' "$LIVE_PASSPHRASE" > "$LIVE_PASSWD_FILE"
trap 'rm -f "$LIVE_PASSWD_FILE" "$TMP"/live.audit.json' EXIT

echo "=== ci_run start ($label, DRY_RUN=${DRY_RUN:-0}) ==="

# --- 内部フルを取得（次回の base。無いまま進むと施策データが消えるので止める）---
python -X utf8 schedules/rtdb.py get "$INTERNAL_PATH" "$LIVE_INTERNAL_FILE"
before="$(sha256sum "$LIVE_INTERNAL_FILE" | cut -d' ' -f1)"

# --- Agent SDK でジョブ実行 ---
cd "$REPO"
args=(--max-budget-usd "${MAX_BUDGET_USD:-5}")
[ -n "${MODEL:-}" ] && args+=(--model "$MODEL")
# 公開リポジトリの Actions ログは誰でも読めるので、エージェントの出力（内部メモに触れることがある）は
# ファイルにだけ書き、ログには要約・結果・エラーの行だけ出す（全文はランナーと一緒に消える）。
agent_log="$TMP/live-$label.log"
set +e
python -X utf8 schedules/run_live_agent.py "${args[@]}" > "$agent_log" 2>&1
agent_exit=$?
set -e
grep -E '^(\[result\]|更新:|ERROR)' "$agent_log" || true
echo "agent-sdk exit=$agent_exit"

# --- ツアー欠落チェック（警告だけ。push は続ける＝PC と同じ）---
if bash schedules/crypt.sh dec schedules/live.json "$TMP/live.audit.json"; then
  if python -X utf8 schedules/check_tour_gaps.py "$TMP/live.audit.json"; then
    echo 'tour-gap gate: OK（レグ取りこぼしの疑いなし）。'
  else
    echo '::warning::TOUR-GAP GATE: 継続レグ未登録の疑いあり。ログの一覧の公式日程を確認してください（push は続行）。'
  fi
else
  echo 'tour-gap gate: 復号できず（スキップ）。'
fi

# --- 内部フルを書き戻す（変わったときだけ）---
after="$(sha256sum "$LIVE_INTERNAL_FILE" | cut -d' ' -f1)"
if [ "$before" = "$after" ]; then
  echo '内部フル: 変更なし。'
elif [ "${DRY_RUN:-0}" = 1 ]; then
  echo 'DryRun: 内部フルは変わったが RTDB へは書き戻さない。'
else
  bash schedules/crypt.sh dec "$LIVE_INTERNAL_FILE" - | python -c "import json,sys; json.load(sys.stdin)"
  python -X utf8 schedules/rtdb.py put "$INTERNAL_PATH" "$LIVE_INTERNAL_FILE"
  echo '内部フル: RTDB へ書き戻した。'
fi

# --- schedules/ に差分があれば commit/push ---
changed="$(git status --porcelain -- schedules/)"
if [ -z "$changed" ]; then
  echo 'schedules/ に差分なし（更新なし）。'
elif [ "${DRY_RUN:-0}" = 1 ]; then
  printf 'DryRun: 差分あり（未コミット）:\n%s\n' "$changed"
else
  git add schedules/
  git commit -m "chore(schedules): live.json 週次更新 ($label)"
  # 実行中に別の push（配信テンプレ等）が入っていても通るように。
  git pull --rebase origin "$(git rev-parse --abbrev-ref HEAD)"
  git push origin HEAD
  echo 'push 完了。'
fi

echo '=== done ==='
exit "$agent_exit"
