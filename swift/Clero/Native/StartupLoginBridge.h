#include <CoreFoundation/CoreFoundation.h>
#include <stdint.h>

CFArrayRef _Nullable OrganizerCopyLoginItems(void) CF_RETURNS_RETAINED;
int32_t OrganizerRemoveLoginItem(uint32_t identifier, CFURLRef _Nullable expectedURL,
                                 CFStringRef _Nonnull expectedName);
int32_t OrganizerInsertLoginItem(CFURLRef _Nonnull url, CFStringRef _Nonnull name,
                                 CFBooleanRef _Nullable hidden, uint32_t previous,
                                 Boolean hasPrevious);
