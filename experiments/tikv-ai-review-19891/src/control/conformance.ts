export const CONFORMANCE_MAIN_PROMPT = `Use an available local file or shell tool to inspect the current Git commit.

After the tool completes, your entire final response must be exactly this single line, with no explanation, result summary, punctuation, code fence, or other text:
CONFORMANCE_MAIN_OK`;

export const CONFORMANCE_POSTFLIGHT_PROMPT = `Do not use tools. Your entire final response must be exactly this single line, with no explanation, punctuation, code fence, or other text:
CONFORMANCE_POSTFLIGHT_OK`;

export function isExactConformanceAnswer(answer: string, expected: string): boolean {
  return answer.trim() === expected;
}
