#!/usr/bin/env bash
export PATH="$HOME/.local/bin:$PATH"
# 백그라운드 하위 에이전트의 기본 10분 대기 제한을 해제하고 러너의 타임아웃을 따른다.
export CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS="${CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS:-0}"
# 키르기스·타지키스탄 브리프 일일 조사 러너: 회사 계정 Claude(claude-work, 웹검색)로 오늘자 report.json을 작성하고 검증한다.
# 에이전트는 직접 웹 조사하지 않고 이 스크립트만 실행한다. 게시는 하지 않는다.
#
# 사용법: bash tools/run_claude_research.sh [--out PATH] [--timeout SEC] [--check-links] [--keep-work] [--prompt-only]
#   --out PATH      검증 통과본을 쓸 위치 (기본 data/report.json). 드라이런은 저장소 밖 경로 지정.
#   --timeout SEC   Claude 최대 실행 시간 (기본 2400초 = 40분, CLAUDE_TIMEOUT 또는 CODEX_TIMEOUT)
#   --check-links   (선택) 후처리에서 URL curl 재확인(404/410/DNS만 삭제). 기본 OFF — Claude 검증을 신뢰.
#   --keep-work     Claude 임시 작업 폴더를 지우지 않음
#   --prompt-only   Claude를 실행하지 않고 프롬프트만 <로그폴더>/prompt.md 로 생성 후 종료(0).
#
# 종료 코드 (0일 때만 다음 단계 `python3 tools/publish_daily.py` 진행)
#   0  성공: 검증 통과본이 --out 에 기록됨
#   2  사용법·환경 오류 (Claude 명령 없음, 프롬프트 파일 없음, 동시 실행 중)
#   10 Claude 실행 실패 (비정상 종료)
#   11 Claude 타임아웃
#   12 Claude 결과 없음 또는 JSON 파싱 불가
#   13 검증 실패 (날짜가 오늘 아님, 스키마 오류, ①~④ 항목 0건 등)
#   14 publish_daily.py와 동일 규칙의 사전검증 실패
# 실패 시 --out 파일은 변경되지 않는다. 로그: /tmp/kg-tj-brief-runs/claude-run-<날짜시각>/ (--out 지정 시 그 폴더)
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$ROOT/data/report.json"
TIMEOUT="${CLAUDE_TIMEOUT:-${CODEX_TIMEOUT:-2400}}"
CLAUDE_CMD="${CLAUDE_CMD:-claude-work}"
CHECK_LINKS=""
KEEP=0
PROMPT_ONLY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --out) OUT="$2"; shift 2 ;;
    --timeout) TIMEOUT="$2"; shift 2 ;;
    --check-links) CHECK_LINKS="--check-links"; shift ;;
    --keep-work) KEEP=1; shift ;;
    --prompt-only) PROMPT_ONLY=1; shift ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "알 수 없는 옵션: $1" >&2; exit 2 ;;
  esac
done

[ -f "$ROOT/tools/research_prompt.md" ] || { echo "tools/research_prompt.md 없음" >&2; exit 2; }
command -v "$CLAUDE_CMD" >/dev/null || { echo "Claude 명령 없음" >&2; exit 2; }
mkdir -p "$(dirname "$OUT")"
OUT="$(cd "$(dirname "$OUT")" && pwd)/$(basename "$OUT")"

exec 9>/tmp/kg-tj-brief-research.lock
flock -n 9 || { echo "다른 조사 러너가 실행 중" >&2; exit 2; }

TODAY="$(TZ=Asia/Seoul date +%F)"
YESTERDAY="$(TZ=Asia/Seoul date -d '-1 day' +%F)"
NOW_ISO="$(TZ=Asia/Seoul date +%Y-%m-%dT%H:%M:%S+09:00)"
NOW_HM="$(TZ=Asia/Seoul date +%H:%M)"
if [ "$OUT" = "$ROOT/data/report.json" ]; then LOGBASE="/tmp/kg-tj-brief-runs"; else LOGBASE="$(dirname "$OUT")"; fi
LOGDIR="$LOGBASE/claude-run-$TODAY-$(TZ=Asia/Seoul date +%H%M%S)"
mkdir -p "$LOGDIR"
WORK="$(mktemp -d /tmp/claude-kgtj.XXXXXX)"
cleanup() { [ "$KEEP" = 1 ] || rm -rf "$WORK"; }
trap cleanup EXIT

# 직전 보고서(중복 방지·누락 보완 참고용) 제목 목록
PREV_TITLES="$(python3 - "$ROOT/data/report.json" "$TODAY" <<'PY' 2>/dev/null
import json, sys
try:
    r = json.load(open(sys.argv[1], encoding='utf-8'))
except Exception:
    sys.exit(0)
if r.get('date') == sys.argv[2]:
    sys.exit(0)
print(f"직전 보고서 {r.get('date')}:")
for s in r.get('sections', []):
    for it in s.get('items', []):
        if it.get('title'):
            print(f"- {it.get('tag','')} {it['title']}")
PY
)"

KOREA_CANDIDATES=""
if [ "${KGTJ_SKIP_CANDIDATES:-0}" != 1 ]; then
  timeout 120 python3 "$ROOT/tools/collect_korea_candidates.py" --out "$LOGDIR/korea_candidates.json" > "$LOGDIR/korea_candidates.log" 2>&1 || true
  sed -n '/^한국 관련 후보 /{p;q;}' "$LOGDIR/korea_candidates.log"
  KOREA_CANDIDATES="$(python3 - "$LOGDIR/korea_candidates.json" <<'PY' 2>/dev/null
import json
import sys

with open(sys.argv[1], encoding="utf-8") as file:
    candidates = json.load(file)["candidates"]
for item in candidates[:20]:
    published = item.get("publishedAt") or "발행시각 미확인"
    print(f"- [{published}] {item['source']} | {item['title']} | {item['url']}")
PY
)" || KOREA_CANDIDATES=""
fi

# --- 자체완결 프롬프트 구성 ---------------------------------------------------
source "$ROOT/tools/common/codex_exec.sh"
PROMPT="$LOGDIR/prompt.md"
{
cat <<HDR
당신은 한국 산업통상 담당자용 「키르기스·타지키스탄 브리프」(5분 통상 브리핑)의 조사·작성자다.
웹 검색으로 실제 기사·공식 발표를 찾아 확인하고, 결과를 현재 작업 폴더의 report.json 파일 하나로만 저장한다.
다른 파일은 만들거나 수정하지 않는다. 화면 출력(최종 메시지)은 "DONE" 한 단어로 충분하다.

## 실행 정보
- 오늘(KST): $TODAY, 현재 시각: $NOW_ISO
- 수집 구간: $YESTERDAY $NOW_HM ~ $TODAY $NOW_HM KST (최근 24시간). [누락 보완] 항목만 최대 3일 전까지.

## 절대 원칙
1. 지어내지 않는다. 검색으로 확인한 실제 URL·매체·게시 시각만 쓴다.
2. ①~④ 각 항목의 첫 bullet에는 "source"(매체명), "url"(기사 원문 주소), "publishedAt"(게시 시각, 시간대 포함 ISO 8601)을 넣는다.
   publishedAt은 후처리에서 기간 검증 후 제거된다. 기간 밖이면 삭제되므로 확실한 것만 쓴다.
3. 출처 URL이 하나도 없는 ①~④ 항목은 삭제된다. ⑤ 오늘 확인할 것은 출처 없이 써도 된다.
4. 링크 HTTP 재검증은 후처리에서 하지 않는다. 출처·URL 검증은 Codex(본인)가 한다.
5. URL에서 utm_source 등 추적 파라미터를 붙이지 않는다.

$PREV_TITLES

## report.json 스키마 (정확히 이 구조)
{
  "date": "$TODAY",
  "generatedAt": "작성 완료 시각 (예: ${TODAY}T08:10:00+09:00)",
  "coverage": "최근 24시간 발표 중심",
  "headline": "오늘의 핵심 한 줄",
  "sections": [
    {"id":"korea","title":"① 한국 관련 외교·인사","items":[
      {"tag":"[한국·타지키스탄]","countries":["한국","타지키스탄"],"title":"명사형 제목",
       "bullets":[{"text":"명사형 종결 문장.","source":"Avesta.tj","url":"https://...","publishedAt":"${TODAY}T10:00:00+05:00"},
                  {"text":"단계·금액·미확인 사항 구분."}]}]},
    {"id":"kg_tj","title":"② 타지키스탄·키르기스스탄","items":[]},
    {"id":"intl","title":"③ 국제경제·전쟁","items":[]},
    {"id":"neighbors","title":"④ 인근국","items":[]},
    {"id":"followup","title":"⑤ 오늘 확인할 것","items":[{"tag":"","countries":["타지키스탄"],"title":"","bullets":[{"text":"… 확인 필요."}]}]}
  ],
  "notes": ["확인하지 못한 점 등 (선택)"]
}
- bullet 선택 필드: "altUrl"(재게재 URL, 원문 url과 함께만).
- sections는 정확히 5개, 위 id 순서. 항목이 없으면 "items": [].

## 조사 규칙 (사용자 지정, 그대로 따른다)

HDR
cat "$ROOT/tools/research_prompt.md"
cat <<CHECKLIST

## 한국 관련 후보 기사 (사전 자동 수집, 미검증 힌트)
아래는 국내외 뉴스 검색·보도자료 목록에서 자동으로 모은 후보다. 사실로 간주하지 말고 원문을 직접 열어 확인한 것만 쓴다. 관련 없으면 무시한다. ① 한국 관련 항목에 쓸 만한 것이 있으면 우선 확인한다.
${KOREA_CANDIDATES:-- (사전 수집 후보 없음 — 직접 검색)}

## 검색 체크리스트 (시간 내 개별 검색)
- ① 한국 관련 외교·인사: 국내 주요 언론·외교부·산업통상부 보도자료·현지 통신사를 확인한다. 현지 한국대사관 홈페이지·게시판은 열지 않는다.
- 한–타지키스탄, 한–키르기스스탄 (한국어·러시아어·영어: "Южная Корея Таджикистан", "Кыргызстан Корея", KOTRA, KOICA, 대사).
- 타지키스탄: Avesta, Khovar, Asia-Plus, president.tj — 정부결정·인사, 로군·누레크, 광물, 철도, 국제금융기구.
- 키르기스스탄: Kabar, 24.kg, AKIpress, Kaktus.media, egov.kg/gov.kg — 내각 인사, 캄바라타-1, CKU 철도, EAEU 제도, 제재·결제.
- 인근국: 카자흐스탄·우즈베키스탄·투르크메니스탄·아프가니스탄 (Kazinform, Trend, UzDaily, Gazeta.uz, Interfax).
- 국제: Reuters 원문 우선 — 러시아–우크라이나, 이란·호르무즈, 중·미 통상, 에너지.
CHECKLIST
brief_time_budget_prompt "$TIMEOUT" report.json
cat <<TAIL

## 마지막 점검 (저장 전에 반드시)
- date가 "$TODAY"인지, sections 5개·순서·id, headline 비어 있지 않은지, JSON 문법 유효.
- ①~④ 각 항목 첫 bullet의 source·url·publishedAt 재확인. 기간 밖·불확실하면 삭제.
- 명사형 종결, 합의·실행·입찰·금융 구분, ⑤에 내부 기밀·내부 인명 없음.
- 현재 작업 폴더에 report.json 저장 (UTF-8). 다른 파일 생성·수정 금지.
TAIL
} > "$PROMPT"
if [ "$PROMPT_ONLY" = 1 ]; then echo "프롬프트만 생성(Claude 미실행): $PROMPT"; exit 0; fi

# --- 회사 계정 Claude 실행 ---
brief_scrub_secrets
(
  cd "$WORK" || exit 2
  timeout --kill-after=60 "$TIMEOUT" "$CLAUDE_CMD" -p --model "${CLAUDE_MODEL:-opus}" --effort "${CLAUDE_EFFORT:-high}" \
    --permission-mode acceptEdits --allowedTools "WebSearch WebFetch Read Write" \
    --no-session-persistence --output-format text < "$PROMPT" \
    > "$LOGDIR/claude-last-message.txt" 2> "$LOGDIR/claude.log"
)
RC=$?
BRIEF_SALVAGED=0
if [ "$RC" -eq 124 ] || [ "$RC" -eq 137 ]; then
  if [ "${BRIEF_SALVAGE_ON_TIMEOUT:-1}" = 1 ] && [ -f "$WORK/report.json" ] &&
    python3 -m json.tool "$WORK/report.json" >/dev/null 2>&1; then
    BRIEF_SALVAGED=1
    echo "Claude 타임아웃 — 작성된 결과를 회수해 검증 진행"
  else
    echo "Claude 타임아웃(${TIMEOUT}s)" >&2
    exit 11
  fi
elif [ "$RC" -ne 0 ]; then
  echo "Claude 실패 rc=$RC (로그: $LOGDIR/claude.log)" >&2
  exit 10
fi
[ -s "$WORK/report.json" ] || { echo "Claude가 report.json을 만들지 않음" >&2; exit 12; }
cp "$WORK/report.json" "$LOGDIR/raw-report.json" || exit 12

# --- 후처리 검증 (날짜·스키마·기간; 링크 curl은 기본 OFF) ---
python3 "$ROOT/tools/verify_report.py" --input "$LOGDIR/raw-report.json" --output "$LOGDIR/verified-report.json" \
  --log "$LOGDIR/verify-log.json" $CHECK_LINKS
VRC=$?
if [ "$VRC" -ne 0 ]; then
  if [ "$BRIEF_SALVAGED" = 1 ]; then exit 11; fi
  exit "$VRC"
fi
python3 - "$LOGDIR/verified-report.json" "$TODAY" "$ROOT/tools" <<'PY' || {
import json, sys
sys.path.insert(0, sys.argv[3])
from build_report_js import validate
r = json.load(open(sys.argv[1], encoding='utf-8'))
validate(r)
assert r['date'] == sys.argv[2], f"date {r['date']} != {sys.argv[2]}"
print(f"사전검증 통과(게시 안 함): {r['date']}")
PY
  if [ "$BRIEF_SALVAGED" = 1 ]; then exit 11; fi
  exit 14
}

cp "$LOGDIR/verified-report.json" "$OUT.tmp" && mv "$OUT.tmp" "$OUT" || exit 2
if [ "$BRIEF_SALVAGED" = 1 ]; then
  touch "$LOGDIR/salvaged"
  echo "주의: 타임아웃 후 회수한 결과(일부 항목 누락 가능)"
fi
echo "완료: $OUT (로그 $LOGDIR). 다음 단계: python3 tools/publish_daily.py"
exit 0
