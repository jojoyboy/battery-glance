#include <CoreFoundation/CoreFoundation.h>

typedef struct BGConnection BGConnection;
BGConnection *BGConnectIPv4(const char *address, unsigned short port);
BGConnection *BGConnectMux(void);
int BGStartTLS(BGConnection *, CFDataRef hostCertificate, CFDataRef hostKey, CFDataRef peerCertificate);
int BGRead(BGConnection *, void *buffer, size_t count);
int BGWrite(BGConnection *, const void *buffer, size_t count);
void BGClose(BGConnection *);
