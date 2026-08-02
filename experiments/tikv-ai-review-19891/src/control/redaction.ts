const MIN_SECRET_LENGTH = 8;

function collectStrings(value: unknown, output: Set<string>): void {
  if (typeof value === 'string') {
    if (value.length >= MIN_SECRET_LENGTH) output.add(value);
    return;
  }
  if (Array.isArray(value)) {
    for (const item of value) collectStrings(item, output);
    return;
  }
  if (typeof value === 'object' && value !== null) {
    for (const item of Object.values(value)) collectStrings(item, output);
  }
}

export class SecretRedactor {
  private readonly secrets: readonly string[];

  constructor(values: readonly unknown[]) {
    const found = new Set<string>();
    for (const value of values) collectStrings(value, found);
    this.secrets = [...found].sort((left, right) => right.length - left.length);
  }

  redact(text: string): string {
    let redacted = text;
    for (const secret of this.secrets) {
      redacted = redacted.replaceAll(secret, '<redacted>');
      const encoded = encodeURIComponent(secret);
      if (encoded !== secret) redacted = redacted.replaceAll(encoded, '<redacted>');
      const jsonEscaped = JSON.stringify(secret).slice(1, -1);
      if (jsonEscaped !== secret) redacted = redacted.replaceAll(jsonEscaped, '<redacted>');
    }
    return redacted;
  }

  redactJson(value: unknown): unknown {
    return JSON.parse(this.redact(JSON.stringify(value))) as unknown;
  }

  containsSecret(text: string): boolean {
    return this.secrets.some((secret) => text.includes(secret));
  }

  get secretCount(): number {
    return this.secrets.length;
  }
}
