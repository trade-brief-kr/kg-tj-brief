#!/usr/bin/env bash
export PATH="$HOME/.local/bin:$PATH"
# 일일 조사 통합 러너: 회사 계정 Claude(claude-work) 먼저, 실패(사용량 한도 등)하면 자동으로 Codex로 대체한다.
# 인자는 두 러너에 그대로 전달된다 (--out, --timeout, --check-links, ...).
# 종료 코드: 성공 0 / 실패 시 마지막으로 실행한 러너(Codex)의 종료 코드. 0일 때만 `python3 tools/publish_daily.py` 진행.
# 어느 러너가 썼는지는 마지막 줄 "RESEARCH_ENGINE=claude|codex" 로 출력된다.
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
bash "$DIR/run_claude_research.sh" "$@"; RC=$?
if [ $RC -eq 0 ]; then echo "RESEARCH_ENGINE=claude"; exit 0; fi
echo "[fallback] Claude 실패(rc=$RC) → Codex로 대체 실행" >&2
bash "$DIR/run_codex_research.sh" "$@"; RC=$?
if [ $RC -eq 0 ]; then echo "RESEARCH_ENGINE=codex"; fi
exit $RC
