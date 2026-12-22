// Keeps Tern for Mac's sign-in in the login keychain, on behalf of the app.
//
// macOS ties a keychain item to the exact build that saved it, unless the app is signed by an Apple
// developer team, and asks for the keychain password when any other build reads it. Releases aren't
// (that signature would publish its owner's name), so every update would ask again. This program
// saves and reads the item instead, and it's the same file in every release, so it's never a new build.
//
// Never rebuild it without a reason: a changed file can't read what the last one saved, which signs
// everyone out. See scripts/build-mac-keychain.sh.
//
//   tern-keychain read|save|delete <service> <account>     the value comes in on stdin, and out on stdout
//
// It only answers to Tern: the process that started it has to carry the release signature.
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#ifndef RELEASE_CERT
#error "Pass -DRELEASE_CERT with the release certificate's SHA-1"
#endif

enum { OK = 0, FAILED = 1, NOT_TERN = 2, NOT_FOUND = 3 };

static int startedByTern(void) {
  pid_t parent = getppid();
  CFNumberRef pid = CFNumberCreate(NULL, kCFNumberIntType, &parent);
  const void *keys[] = {kSecGuestAttributePid}, *values[] = {pid};
  CFDictionaryRef attributes = CFDictionaryCreate(NULL, keys, values, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
  SecCodeRef code = NULL;
  SecRequirementRef requirement = NULL;
  return SecCodeCopyGuestWithAttributes(NULL, attributes, kSecCSDefaultFlags, &code) == errSecSuccess
      && SecRequirementCreateWithString(CFSTR("identifier \"dev.tern.mail.mac\" and certificate leaf = H\"" RELEASE_CERT "\""), kSecCSDefaultFlags, &requirement) == errSecSuccess
      && SecCodeCheckValidity(code, kSecCSDefaultFlags, requirement) == errSecSuccess;
}

static CFMutableDictionaryRef item(const char *service, const char *account) {
  CFMutableDictionaryRef query = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
  CFDictionarySetValue(query, kSecClass, kSecClassGenericPassword);
  CFDictionarySetValue(query, kSecAttrService, CFStringCreateWithCString(NULL, service, kCFStringEncodingUTF8));
  CFDictionarySetValue(query, kSecAttrAccount, CFStringCreateWithCString(NULL, account, kCFStringEncodingUTF8));
  return query;
}

static int result(OSStatus status) { return status == errSecSuccess ? OK : status == errSecItemNotFound ? NOT_FOUND : FAILED; }

int main(int argc, char **argv) {
  if (argc != 4) return FAILED;
  if (!startedByTern()) return NOT_TERN;
  CFMutableDictionaryRef query = item(argv[2], argv[3]);

  if (!strcmp(argv[1], "read")) {
    CFTypeRef found = NULL;
    CFDictionarySetValue(query, kSecReturnData, kCFBooleanTrue);
    OSStatus status = SecItemCopyMatching(query, &found);
    if (status != errSecSuccess) return result(status);
    size_t length = (size_t)CFDataGetLength(found);
    return fwrite(CFDataGetBytePtr(found), 1, length, stdout) == length ? OK : FAILED;
  }
  if (!strcmp(argv[1], "save")) {
    UInt8 value[4096];
    size_t length = fread(value, 1, sizeof value, stdin);
    if (length == 0 || length == sizeof value) return FAILED;
    SecItemDelete(query);
    CFDictionarySetValue(query, kSecAttrLabel, CFSTR("Tern sign-in"));
    CFDictionarySetValue(query, kSecValueData, CFDataCreate(NULL, value, (CFIndex)length));
    return result(SecItemAdd(query, NULL));
  }
  if (!strcmp(argv[1], "delete")) return result(SecItemDelete(query));
  return FAILED;
}
