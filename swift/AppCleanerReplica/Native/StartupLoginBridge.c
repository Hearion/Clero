#include "StartupLoginBridge.h"
#include <CoreServices/CoreServices.h>

static const LSSharedFileListResolutionFlags resolutionFlags =
    kLSSharedFileListNoUserInteraction | kLSSharedFileListDoNotMountVolumes;

static LSSharedFileListRef createLoginList(void) {
    return LSSharedFileListCreate(NULL, kLSSharedFileListSessionLoginItems, NULL);
}

CFArrayRef OrganizerCopyLoginItems(void) {
    LSSharedFileListRef list = createLoginList();
    if (!list) return NULL;
    CFArrayRef snapshot = LSSharedFileListCopySnapshot(list, NULL);
    CFRelease(list);
    if (!snapshot) return NULL;

    CFMutableArrayRef results = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    for (CFIndex index = 0; index < CFArrayGetCount(snapshot); index++) {
        LSSharedFileListItemRef item = (LSSharedFileListItemRef)CFArrayGetValueAtIndex(snapshot, index);
        CFMutableDictionaryRef row = CFDictionaryCreateMutable(
            NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        int64_t number = LSSharedFileListItemGetID(item);
        CFNumberRef identifier = CFNumberCreate(NULL, kCFNumberSInt64Type, &number);
        CFStringRef name = LSSharedFileListItemCopyDisplayName(item);
        CFURLRef url = LSSharedFileListItemCopyResolvedURL(item, resolutionFlags, NULL);
        CFTypeRef hidden = LSSharedFileListItemCopyProperty(item, kLSSharedFileListLoginItemHidden);

        CFDictionarySetValue(row, CFSTR("id"), identifier);
        if (name) CFDictionarySetValue(row, CFSTR("name"), name);
        if (url) CFDictionarySetValue(row, CFSTR("url"), url);
        if (hidden) CFDictionarySetValue(row, CFSTR("hidden"), hidden);
        CFArrayAppendValue(results, row);

        CFRelease(identifier);
        if (name) CFRelease(name);
        if (url) CFRelease(url);
        if (hidden) CFRelease(hidden);
        CFRelease(row);
    }
    CFRelease(snapshot);
    return results;
}

int32_t OrganizerRemoveLoginItem(uint32_t identifier, CFURLRef expectedURL,
                                 CFStringRef expectedName) {
    LSSharedFileListRef list = createLoginList();
    if (!list) return paramErr;
    CFArrayRef snapshot = LSSharedFileListCopySnapshot(list, NULL);
    OSStatus result = fnfErr;
    if (snapshot) {
        for (CFIndex index = 0; index < CFArrayGetCount(snapshot); index++) {
            LSSharedFileListItemRef item = (LSSharedFileListItemRef)CFArrayGetValueAtIndex(snapshot, index);
            if (LSSharedFileListItemGetID(item) != identifier) continue;
            CFURLRef url = LSSharedFileListItemCopyResolvedURL(item, resolutionFlags, NULL);
            Boolean matches = url && expectedURL && CFEqual(url, expectedURL);
            if (!url && !expectedURL) {
                CFStringRef name = LSSharedFileListItemCopyDisplayName(item);
                matches = name && CFEqual(name, expectedName);
                if (name) CFRelease(name);
            }
            if (url) CFRelease(url);
            if (matches) result = LSSharedFileListItemRemove(list, item);
            break;
        }
        CFRelease(snapshot);
    }
    CFRelease(list);
    return result;
}

int32_t OrganizerInsertLoginItem(CFURLRef url, CFStringRef name, CFBooleanRef hidden,
                                 uint32_t previous, Boolean hasPrevious) {
    LSSharedFileListRef list = createLoginList();
    if (!list) return paramErr;
    CFArrayRef snapshot = LSSharedFileListCopySnapshot(list, NULL);
    if (!snapshot) {
        CFRelease(list);
        return paramErr;
    }
    // These special insertion markers are sentinel values, held as C references.
    LSSharedFileListItemRef after = hasPrevious ? kLSSharedFileListItemLast : kLSSharedFileListItemBeforeFirst;
    for (CFIndex index = 0; index < CFArrayGetCount(snapshot); index++) {
        LSSharedFileListItemRef item = (LSSharedFileListItemRef)CFArrayGetValueAtIndex(snapshot, index);
        CFURLRef current = LSSharedFileListItemCopyResolvedURL(item, resolutionFlags, NULL);
        Boolean matches = current && CFEqual(current, url);
        if (current) CFRelease(current);
        if (matches) {
            CFRelease(snapshot);
            CFRelease(list);
            return noErr;
        }
        if (hasPrevious && LSSharedFileListItemGetID(item) == previous) after = item;
    }

    CFDictionaryRef properties = NULL;
    if (hidden) {
        const void *keys[] = {kLSSharedFileListLoginItemHidden};
        const void *values[] = {hidden};
        properties = CFDictionaryCreate(NULL, keys, values, 1,
            &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    }
    LSSharedFileListItemRef inserted =
        LSSharedFileListInsertItemURL(list, after, name, NULL, url, properties, NULL);
    OSStatus result = inserted ? noErr : paramErr;
    if (inserted) CFRelease(inserted);
    if (properties) CFRelease(properties);
    CFRelease(snapshot);
    CFRelease(list);
    return result;
}
