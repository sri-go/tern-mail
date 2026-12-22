// Writes, reads or rewrites one keychain item the way Tern does (SecItem), without ever showing a prompt.
#include <Security/Security.h>
#include <CoreFoundation/CoreFoundation.h>
#include <stdio.h>
#include <string.h>
#ifndef V
#define V "1"
#endif
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
static CFMutableDictionaryRef q(const char *svc) {
  CFMutableDictionaryRef d = CFDictionaryCreateMutable(0, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
  CFDictionarySetValue(d, kSecClass, kSecClassGenericPassword);
  CFDictionarySetValue(d, kSecAttrService, CFStringCreateWithCString(0, svc, kCFStringEncodingUTF8));
  CFDictionarySetValue(d, kSecAttrAccount, CFSTR("session"));
  return d;
}
static OSStatus rd(const char *s, CFTypeRef *out) { CFMutableDictionaryRef d = q(s); CFDictionarySetValue(d, kSecReturnData, kCFBooleanTrue); return SecItemCopyMatching(d, out); }
static OSStatus wr(const char *s, CFDataRef v) { printf("  delete %d", (int)SecItemDelete(q(s))); CFMutableDictionaryRef d = q(s); CFDictionarySetValue(d, kSecAttrAccessible, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly); CFDictionarySetValue(d, kSecValueData, v); OSStatus r = SecItemAdd(d, NULL); printf(" add %d\n", (int)r); return r; }
int main(int c, char **v) {
  SecKeychainSetUserInteractionAllowed(false);
  CFTypeRef out = NULL; OSStatus s = 0;
  if (!strcmp(v[1], "write")) s = wr(v[2], CFDataCreate(0, (const UInt8 *)"token", 5));
  if (!strcmp(v[1], "read")) s = rd(v[2], &out);
  if (!strcmp(v[1], "resave")) { s = rd(v[2], &out); if (!s) s = wr(v[2], out); }
  printf("build %s %s: %d %s\n", V, v[1], (int)s, s ? "REFUSED" : "ok");
  return 0;
}
