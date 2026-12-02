# OG Reader for iOS (SideStore / LiveContainer Edition)

안드로이드 [OG Reader](https://github.com/ohnggni/oasis-reader)를 iOS(SwiftUI)로 이식한 프로젝트입니다.
**Mac 없이 Windows에서도 GitHub Actions를 통해 무서명 `.ipa` 파일을 자동 빌드**하여 SideStore 및 LiveContainer로 아이폰에 설치할 수 있도록 구성되어 있습니다.

## 주요 기능
- **서재 & 컬렉션**: 전자책(EPUB·TXT)·만화(CBZ/ZIP)·PDF·오디오북 통합 관리, 초성 검색, 시리즈 자동 묶기, 보관함 관리
- **EPUB / TXT 리더**: 원본 앱의 CSS/JS 페이지 엔진(`base.css`, `overrides.css`, `page.js`)을 `WKWebView`로 이식 — 넘김 효과(밀기·종이 말림·덮기·없음), 스크롤, 책별 글꼴/여백/테마, 하이라이트·메모, 책갈피, 본문 검색, 각주 팝업
- **만화 / PDF 뷰어**: CBZ/ZIP 및 PDF, 세로 스크롤(웹툰), 페이지 넘김, 오른쪽→왼쪽, 맞쪽, 두 쪽 스캔 분할, 확대
- **서버 연동**: OPDS(1.x/2.0), Kavita API, `oasis-meta` API, 파일 서버(WebDAV · SMB · SFTP · FTP/FTPS)
- **오디오북**: 북오아시스 서버 스트리밍·암호화 다운로드·재생 위치 동기화, 내 오디오북 폴더(MP3/M4A/M4B), 백그라운드 재생/잠금화면 제어/배속/수면 타이머/오디오 책갈피
- **소리 내 읽기(TTS)**: `AVSpeechSynthesizer` 및 Azure AI Speech 연결, 발음 사전, 장 넘김 알림음
- **AI 기능**: OpenAI · Anthropic Claude · Google Gemini · 직접 입력(OpenAI 호환) — 장 요약, 여기까지 줄거리, 묻기(Q&A), 장 단위 번역 및 대역 보기
- **기록 & 동기화**: 독후감, 독서 통계(연속 일수·달력·책별 시간), 독서 습관 알림, 하이라이트/독후감 마크다운 내보내기, KOReader 진행 동기화(kosync), 백업 ZIP 내보내기/복원

## 아이폰 설치 방법 (SideStore / LiveContainer)
1. 이 폴더 전체를 본인의 GitHub 새 저장소(Public 또는 Private)에 업로드합니다. (`main` 브랜치)
2. GitHub 저장소 상단 **Actions** 탭 → **Build Unsigned iOS IPA** 실행 (또는 push 시 자동 실행).
3. 빌드가 끝나면 **Releases** 또는 **Artifacts**에서 `OGReader-unsigned.ipa`를 아이폰 Safari로 다운로드합니다.
4. **SideStore** 또는 **LiveContainer**의 `+` 버튼을 눌러 다운로드한 `.ipa`를 선택해 설치합니다.
   - LiveContainer 안에 설치하면 App ID(10개 제한)를 추가로 소모하지 않습니다.
