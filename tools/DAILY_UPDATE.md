# 일일 업데이트 절차 (키르기스·타지키스탄 브리프)

매일 오전(KST) 한 번. **에이전트는 직접 웹 조사하지 않는다.** 회사 계정 Claude(`claude-work`)가 먼저 조사하고, 실행 실패나 사용량 한도 도달 시 자동으로 Codex가 대신한다.
에이전트는 러너 실행 → 검증 → 게시 → push만 한다. 링크 curl 재검증은 기본 OFF(조사 엔진의 검증 신뢰).

## 1. 준비
```bash
cd /workspace/kg-tj-brief && git pull --ff-only
```

## 2. 조사
회사 계정 Claude(`claude-work`)가 먼저 조사하고, 실행 실패나 사용량 한도 도달 시 자동으로 Codex가 대신한다. 성공 시 마지막 줄에 `RESEARCH_ENGINE=claude` 또는 `RESEARCH_ENGINE=codex`가 표시된다.
```bash
bash tools/run_research.sh            # 결과: data/report.json (검증 통과 시에만 교체)
```
- 종료 코드: 0 성공 / 2 환경 / 10 Codex 실패 / 11 타임아웃 / 12 결과 없음·JSON 오류 / 13 검증 실패 / 14 사전검증 실패
- 10·11이면 한 번만 재실행. 그 밖의 실패는 게시하지 않고 로그를 보고. 기본 로그 경로는 `/tmp/kg-tj-brief-runs/claude-run-*/`와 `/tmp/kg-tj-brief-runs/codex-run-*/`이다.
- 드라이런: `bash tools/run_research.sh --out /tmp/kgtj-dry/report.json`
- 프롬프트만 확인: `bash tools/run_research.sh --prompt-only --out /tmp/kgtj-dry/report.json`
- 프롬프트 생성 전 한국 관련 기사 후보를 최대 120초 동안 수집한다. 조사 엔진은 원문을 확인한 후보만 쓰며, `KGTJ_SKIP_CANDIDATES=1`로 사전수집을 생략할 수 있다.
- 프롬프트의 KST 마감에 맞춰 첫 섹션부터 JSON 초안을 저장하고, 느리거나 열리지 않는 사이트는 한 번만 시도한다.
- 타임아웃 후 회수한 초안이 검증을 통과하면 로그 폴더에 `salvaged` 파일을 남긴다. 회수 또는 검증에 실패하면 종료 코드 11을 반환한다.
- 품질 경고(키르기스/타지키스탄 항목 0건 등)는 verify-log.json의 warnings에 남고 게시는 막지 않는다.

## 3. 게시
```bash
python3 tools/publish_daily.py              # 검증 + data/archive/<date>.json/.js + index + report.js + feed.xml
git add -A data feed.xml && git commit -m "Daily brief $(TZ=Asia/Seoul date +%F)" && git push
```

## 4. 확인
- https://trade-brief-kr.github.io/kg-tj-brief/data/report.json 의 date가 오늘인지 (Pages 반영 1~2분).
- 알림: 게시 후 headline과 항목 수를 사용자에게 알림(알림 경로는 운영 에이전트 루틴이 담당). RSS: feed.xml.

## 규칙 요약
- 수동 정정은 data/report.json 수정 후 3단계만 다시 실행.
- 조사 규칙은 tools/research_prompt.md (수정 가능). 스키마는 README 참고.
- 국가 약황 탭 수정: tools/profile/profile.html 편집 → `python3 tools/profile/build_profile.py`.
