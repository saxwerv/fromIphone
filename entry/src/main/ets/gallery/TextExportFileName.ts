export function safeExportFileName(rawName: string, fallback: string, extension: string): string {
  const suffix: string = extension.startsWith('.') ? extension : '.' + extension;
  let name: string = rawName.trim()
    .replace(/[\\/:*?"<>|\r\n\t]/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
  if (name.length === 0) {
    name = fallback;
  }
  if (name.length > 72) {
    name = name.substring(0, 72).trim();
  }
  if (name.toLowerCase().endsWith(suffix.toLowerCase())) {
    return name;
  }
  return name + suffix;
}
