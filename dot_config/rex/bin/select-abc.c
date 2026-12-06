#include <Carbon/Carbon.h>
#include <stdio.h>

int main(void) {
    const CFStringRef abc = CFSTR("com.apple.keylayout.ABC");
    TISInputSourceRef current = TISCopyCurrentKeyboardInputSource();
    if (current) {
        CFStringRef id = TISGetInputSourceProperty(current, kTISPropertyInputSourceID);
        Boolean selected = id && CFEqual(id, abc);
        CFRelease(current);
        if (selected) return 0;
    }

    const void *keys[] = { kTISPropertyInputSourceID };
    const void *values[] = { abc };
    CFDictionaryRef filter = CFDictionaryCreate(NULL, keys, values, 1,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFArrayRef sources = TISCreateInputSourceList(filter, false);
    CFRelease(filter);
    OSStatus status = fnfErr;
    if (sources) {
        if (CFArrayGetCount(sources) > 0) {
            TISInputSourceRef source = (TISInputSourceRef)CFArrayGetValueAtIndex(sources, 0);
            status = TISSelectInputSource(source);
        }
        CFRelease(sources);
    }
    if (status != noErr) fprintf(stderr, "Could not select ABC (OSStatus %d)\n", (int)status);
    return status == noErr ? 0 : 1;
}
