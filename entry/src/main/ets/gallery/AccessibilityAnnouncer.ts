import { accessibility } from '@kit.AccessibilityKit';

const BLELIVE_BUNDLE: string = 'com.example.blelive';

export function announceServiceStatus(message: string): void {
  const text: string = message.trim();
  if (text.length === 0) {
    return;
  }
  try {
    if (!accessibility.isScreenReaderOpenSync()) {
      return;
    }
    const event: accessibility.EventInfo = new accessibility.EventInfo(
      'announceForAccessibilityNotInterrupt',
      BLELIVE_BUNDLE,
      'common'
    );
    event.textAnnouncedForAccessibility = text;
    event.componentType = 'Application';
    accessibility.sendAccessibilityEvent(event).catch((_error: Error) => {
      // Accessibility announcements must never block the read-only data flow.
    });
  } catch (error) {
    // Unsupported accessibility stacks simply skip the optional announcement.
  }
}
