export interface AppThemePalette {
  dark: boolean;
  page: string;
  pageTop: string;
  surface: string;
  surfaceElevated: string;
  surfaceMuted: string;
  ink: string;
  secondary: string;
  muted: string;
  hairline: string;
  hairlineStrong: string;
  primary: string;
  onPrimary: string;
  primarySoft: string;
  primaryBorder: string;
  chrome: string;
  chromeBorder: string;
  onChrome: string;
  success: string;
  warning: string;
  danger: string;
  dangerSurface: string;
  dangerBorder: string;
  dangerSoft: string;
}

const LIGHT_THEME: AppThemePalette = {
  dark: false,
  page: '#EEF2F4',
  pageTop: '#E7EEF9',
  surface: '#F9FFFFFF',
  surfaceElevated: '#FFFFFF',
  surfaceMuted: '#F4F7F8',
  ink: '#10212B',
  secondary: '#5B6B77',
  muted: '#5F6E79',
  hairline: '#DEE5E9',
  hairlineStrong: '#E7EDF1',
  primary: '#2454D6',
  onPrimary: '#FFFFFF',
  primarySoft: '#E8EEFF',
  primaryBorder: '#D5DDF7',
  chrome: '#E6FFFFFF',
  chromeBorder: '#D9E2E7',
  onChrome: '#10212B',
  success: '#1F7A53',
  warning: '#8A6310',
  danger: '#C44536',
  dangerSurface: '#FFF9F7',
  dangerBorder: '#E9D2CC',
  dangerSoft: '#FFF5F3'
};

const DARK_THEME: AppThemePalette = {
  dark: true,
  page: '#0E151B',
  pageTop: '#111C23',
  surface: '#E61A242C',
  surfaceElevated: '#1D2932',
  surfaceMuted: '#202E37',
  ink: '#F2F6F8',
  secondary: '#B9C5CE',
  muted: '#93A3AD',
  hairline: '#2E3D48',
  hairlineStrong: '#354752',
  primary: '#9DB8FF',
  onPrimary: '#0E151B',
  primarySoft: '#1E2B48',
  primaryBorder: '#354A77',
  chrome: '#E61A242C',
  chromeBorder: '#344550',
  onChrome: '#F2F6F8',
  success: '#72D5A5',
  warning: '#F2C76E',
  danger: '#FF9C91',
  dangerSurface: '#2F1F1C',
  dangerBorder: '#6A4038',
  dangerSoft: '#3A2521'
};

export function resolveAppTheme(dark: boolean): AppThemePalette {
  return dark ? DARK_THEME : LIGHT_THEME;
}

export function resolveServiceAccent(accent: string, dark: boolean): string {
  if (!dark) {
    return accent;
  }
  if (accent === '#8A6310' || accent === '#B88414') {
    return '#F2C76E';
  }
  if (accent === '#1F7A53' || accent === '#2B9A68') {
    return '#8ADDB3';
  }
  if (accent === '#5F46A8' || accent === '#7357C8') {
    return '#C7B7FF';
  }
  if (accent === '#1E6F78' || accent === '#2A8F9A') {
    return '#8EE1E8';
  }
  if (accent === '#344AA8' || accent === '#3E55B8') {
    return '#B4C1FF';
  }
  if (accent === '#2454D6' || accent === '#2F6BFF') {
    return '#A9BEFF';
  }
  if (accent === '#C44536') {
    return '#FFAAA1';
  }
  return '#CFE0E8';
}

function relativeLuminance(color: string): number {
  let hex: string = color.trim();
  if (hex.length === 9) {
    hex = hex.substring(3);
  } else if (hex.length === 7) {
    hex = hex.substring(1);
  } else {
    return 0;
  }
  const channels: number[] = [0, 2, 4].map((offset: number): number => {
    return parseInt(hex.substring(offset, offset + 2), 16) / 255;
  });
  const linear: number[] = channels.map((channel: number): number => {
    return channel <= 0.04045
      ? channel / 12.92
      : Math.pow((channel + 0.055) / 1.055, 2.4);
  });
  return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2];
}

export function resolveOnAccent(color: string): string {
  const background: number = relativeLuminance(color);
  const lightText: string = '#FFFFFF';
  const darkText: string = '#0E151B';
  const darkLuminance: number = relativeLuminance(darkText);
  const lightContrast: number = (1.05) / (background + 0.05);
  const darkContrast: number =
    (Math.max(background, darkLuminance) + 0.05) /
    (Math.min(background, darkLuminance) + 0.05);
  return lightContrast >= darkContrast ? lightText : darkText;
}

export function alphaColor(color: string, alphaHex: string): string {
  if (color.length === 7 && color.startsWith('#')) {
    return '#' + alphaHex + color.substring(1);
  }
  return color;
}

export function resolveTextColor(color: string, dark: boolean): string {
  if (!dark) {
    return color;
  }
  if (color === '#10212B' || color === '#1A1A1A' || color === '#394B57') {
    return DARK_THEME.ink;
  }
  if (color === '#5B6B77' || color === '#66757F' || color === '#6F7F8C') {
    return DARK_THEME.secondary;
  }
  if (color === '#5F6E79' || color === '#9DA9B2' || color === '#A7B3BC') {
    return DARK_THEME.muted;
  }
  const accent: string = resolveServiceAccent(color, true);
  return accent === '#CFE0E8' ? color : accent;
}

export function resolvePageGradient(
  dark: boolean,
  accent: string,
  lightTop: string
): Array<[string, number]> {
  if (dark) {
    return [
      [alphaColor(accent, '22'), 0.0],
      [DARK_THEME.page, 0.36],
      [DARK_THEME.page, 1.0]
    ];
  }
  return [[lightTop, 0.0], ['#EEF2F4', 0.36], ['#EEF2F4', 1.0]];
}
