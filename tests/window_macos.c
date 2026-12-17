// Count only this process's visible application windows. No pixels, window
// titles, screen recording or Accessibility permissions are needed.
#include <CoreGraphics/CoreGraphics.h>
#include <stdlib.h>
#include <stdio.h>

int main(int argc, char **argv) {
  if (argc != 2) return 2;
  const int pid = atoi(argv[1]);
  CFArrayRef windows = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID);
  if (!windows) return 3;
  int count = 0;
  for (CFIndex i = 0; i < CFArrayGetCount(windows); ++i) {
    CFDictionaryRef window = CFArrayGetValueAtIndex(windows, i);
    CFNumberRef owner = CFDictionaryGetValue(window, kCGWindowOwnerPID);
    CFNumberRef layer = CFDictionaryGetValue(window, kCGWindowLayer);
    int value;
    if (!owner || !CFNumberGetValue(owner, kCFNumberIntType, &value) || value != pid) continue;
    if (!layer || !CFNumberGetValue(layer, kCFNumberIntType, &value) || value != 0) continue;
    CGRect rect;
    CFDictionaryRef bounds = CFDictionaryGetValue(window, kCGWindowBounds);
    if (bounds && CGRectMakeWithDictionaryRepresentation(bounds, &rect)
        && rect.size.width >= 400 && rect.size.height >= 300) ++count;
  }
  CFRelease(windows);
  printf("%d\n", count);
  return 0;
}
