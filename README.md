# daismdaisy 플러그인 마켓플레이스

클로드 활용을 편하게 도와주는 플러그인 모음
제작자가 직접 사용중이고 종종 업데이트 됨

> 각종 문의나 요청은 `daismdaisy+ai-plugins@gmail.com`으로 편하게 메일 주세요.

| 플러그인 | 하는 일 | 함께 설치되는 것 |
| --- | --- | --- |
| [ko-writing](plugins/ko-writing/README.md) | 한국어 글쓰기와 교정 | 없음 |
| [ko-docs](plugins/ko-docs/README.md) | 문서 구조 정리 | 없음 |
| [ko-portfolio](plugins/ko-portfolio/README.md) | 포트폴리오 제작과 슬라이드 배치 | `ko-writing`, `ko-docs` |

## 설치

필요한 플러그인의 명령을 실행한다. `ko-portfolio`를 설치하면 이 플러그인이 사용하는 `ko-writing`과 `ko-docs`도 함께 설치된다.

```bash
claude plugin install ko-writing --marketplace https://raw.githubusercontent.com/daydaisy/ai-plugins/main/marketplace.json
```

```bash
claude plugin install ko-docs --marketplace https://raw.githubusercontent.com/daydaisy/ai-plugins/main/marketplace.json
```

```bash
claude plugin install ko-portfolio --marketplace https://raw.githubusercontent.com/daydaisy/ai-plugins/main/marketplace.json
```

## 목록 파일

이 절은 저장소를 관리하는 사람을 위한 내용이다. 플러그인 목록은 용도가 다른 두 파일에 있으므로, 플러그인을 추가하거나 뺄 때는 두 파일을 함께 고친다.

- `marketplace.json`: 위의 설치 명령이 읽는 목록
- `.claude-plugin/marketplace.json`: 저장소를 직접 등록하거나 PC에서 시험할 때 쓰는 목록

## 사용 조건

각 플러그인에는 해당 폴더의 `LICENSE`가 적용된다. 저장소 전체의 사용 조건은 [LICENSE](LICENSE)에 있다.
