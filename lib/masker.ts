// 텔레그램에 고객 내용을 싣기 전에 민감정보를 가린다 (응대 레이더 Masker.swift 이식, 규칙·순서 동일).
// 화면에 보이는 원문은 그대로 두고, 바깥으로 나가는 사본에만 쓴다.
//
// Swift(NSRegularExpression, ICU) 와 JS 정규식의 차이를 맞춘다.
// - ICU 의 \b 는 한글도 단어 글자로 본다. JS 의 \b 는 ASCII 만 본다 → 유니코드 단어 경계를 lookaround 로 직접 만든다
// - ICU 의 \d 는 유니코드 숫자다 → \p{Nd}
// - JS 는 패턴 앞 (?i) 를 못 쓴다 → 1번 규칙만 i 플래그

// ICU \w 와 같은 단어 글자 집합
const W = String.raw`[\p{Alphabetic}\p{M}\p{Nd}\p{Pc}‌‍]`;
// ICU \b 와 같은 단어 경계
const B = String.raw`(?:(?<=${W})(?!${W})|(?<!${W})(?=${W}))`;
const D = String.raw`\p{Nd}`;

const RULES: Array<{ pattern: RegExp; replacement: string }> = [
  // 비밀번호·토큰은 값 전체를 가린다
  {
    pattern: new RegExp(
      String.raw`(비밀번호|비번|패스워드|password|passwd|pw|api[ _-]?key|token|토큰|시크릿|secret)(\s*[:=：은는]?\s*)\S+`,
      "giu",
    ),
    replacement: "$1$2[비밀값]",
  },
  {
    pattern: new RegExp(
      String.raw`${B}(sk|pk|ghp|gho|xox[abp])[-_][A-Za-z0-9_\-]{10,}${B}`,
      "gu",
    ),
    replacement: "[비밀값]",
  },
  {
    pattern: new RegExp(
      String.raw`[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}`,
      "gu",
    ),
    replacement: "[이메일]",
  },
  {
    pattern: new RegExp(String.raw`${B}${D}{6}[- ]?[1-4]${D}{6}${B}`, "gu"),
    replacement: "[주민번호]",
  },
  {
    pattern: new RegExp(
      String.raw`(\+?82[- ]?)?${B}0?1[016789][- .]?${D}{3,4}[- .]?${D}{4}${B}`,
      "gu",
    ),
    replacement: "[전화번호]",
  },
  {
    pattern: new RegExp(
      String.raw`${B}0${D}{1,2}[- .]${D}{3,4}[- .]${D}{4}${B}`,
      "gu",
    ),
    replacement: "[전화번호]",
  },
  // 카드·계좌처럼 긴 숫자 묶음
  {
    pattern: new RegExp(
      String.raw`${B}${D}{3,6}[- ]${D}{2,6}[- ]${D}{2,8}([- ]${D}{1,8})?${B}`,
      "gu",
    ),
    replacement: "[계좌·카드번호]",
  },
  {
    pattern: new RegExp(String.raw`${B}${D}{10,16}${B}`, "gu"),
    replacement: "[긴 숫자]",
  },
];

export function maskText(text: string): string {
  let output = text;
  for (const rule of RULES) {
    output = output.replace(rule.pattern, rule.replacement);
  }
  return output;
}

/** 텔레그램 한 메시지 상한(4096자)보다 여유 있게 자르는 기준 (레이더와 같음) */
export const TELEGRAM_TEXT_LIMIT = 3500;

/** 메시지들을 가려서 이어 붙이고, 넘치면 앞부분을 잘라 최근 내용만 남긴다 (레이더 recentText) */
export function maskedRecentText(
  messages: string[],
  limit = TELEGRAM_TEXT_LIMIT,
): string {
  const joined = messages.map(maskText).join("\n");
  const chars = Array.from(joined);
  if (chars.length <= limit) return joined;
  return "(앞부분 생략)\n" + chars.slice(chars.length - limit).join("");
}
