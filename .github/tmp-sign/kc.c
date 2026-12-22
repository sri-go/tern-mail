// Writes or reads one keychain item, without ever showing a prompt.
#include <Security/Security.h>
#include <stdio.h>
#include <string.h>
#ifndef V
#define V "1"
#endif
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
int main(int c, char **v) {
  SecKeychainSetUserInteractionAllowed(false);
  const char *svc = v[2];
  OSStatus s;
  if (!strcmp(v[1], "write")) s = SecKeychainAddGenericPassword(NULL, strlen(svc), svc, 1, "a", 5, "token", NULL);
  else { UInt32 n; void *d; s = SecKeychainFindGenericPassword(NULL, strlen(svc), svc, 1, "a", &n, &d, NULL); }
  printf("build %s %s: %d\n", V, v[1], (int)s);
  return 0;
}
