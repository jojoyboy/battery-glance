#include "NativeTLS.h"
#include <Security/Security.h>
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdlib.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

struct BGConnection {
    int socket;
    SSLContextRef tls;
};

static BGConnection *connectTo(int family, const struct sockaddr *address, socklen_t length) {
    int fd = socket(family, SOCK_STREAM, 0);
    if (fd < 0) return NULL;
    int enabled = 1;
    struct timeval timeout = {.tv_sec = 2};
    if (setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, sizeof enabled) ||
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof timeout) ||
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof timeout) ||
        fcntl(fd, F_SETFL, O_NONBLOCK)) {
        close(fd);
        return NULL;
    }
    int status = connect(fd, address, length);
    if (status < 0 && errno == EINPROGRESS) {
        struct pollfd event = {.fd = fd, .events = POLLOUT};
        int error = 0;
        socklen_t errorLength = sizeof error;
        status = poll(&event, 1, 1800) > 0 &&
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &errorLength) == 0 && error == 0 ? 0 : -1;
    }
    if (status || fcntl(fd, F_SETFL, 0)) {
        close(fd);
        return NULL;
    }
    BGConnection *connection = calloc(1, sizeof *connection);
    if (connection) connection->socket = fd;
    else close(fd);
    return connection;
}

BGConnection *BGConnectMux(void) {
    struct sockaddr_un address = {.sun_family = AF_UNIX, .sun_path = "/var/run/usbmuxd"};
    return connectTo(AF_UNIX, (struct sockaddr *)&address, sizeof address);
}

BGConnection *BGConnectIPv4(const char *host, unsigned short port) {
    struct sockaddr_in address = {.sin_family = AF_INET, .sin_port = htons(port)};
    if (inet_pton(AF_INET, host, &address.sin_addr) != 1) return NULL;
    return connectTo(AF_INET, (struct sockaddr *)&address, sizeof address);
}

static int transfer(int fd, void *buffer, size_t count, int writing, size_t *processed) {
    *processed = 0;
    while (*processed < count) {
        char *cursor = (char *)buffer + *processed;
        ssize_t n = writing ? send(fd, cursor, count - *processed, 0)
                            : recv(fd, cursor, count - *processed, 0);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return n == 0 ? errSSLClosedGraceful : errSSLClosedAbort;
        *processed += (size_t)n;
    }
    return 0;
}

static OSStatus tlsRead(SSLConnectionRef context, void *buffer, size_t *count) {
    BGConnection *connection = (BGConnection *)context;
    return transfer(connection->socket, buffer, *count, 0, count);
}

static OSStatus tlsWrite(SSLConnectionRef context, const void *buffer, size_t *count) {
    BGConnection *connection = (BGConnection *)context;
    return transfer(connection->socket, (void *)buffer, *count, 1, count);
}

int BGStartTLS(BGConnection *connection, CFDataRef hostCertificate, CFDataRef hostKey, CFDataRef peerCertificate) {
    SecExternalFormat format = kSecFormatUnknown;
    SecExternalItemType type = kSecItemTypePrivateKey;
    CFArrayRef keys = NULL;
    if (SecItemImport(hostKey, NULL, &format, &type, 0, NULL, NULL, &keys) != errSecSuccess ||
        !keys || CFArrayGetCount(keys) != 1) {
        if (keys) CFRelease(keys);
        return 0;
    }
    SecCertificateRef certificate = SecCertificateCreateWithData(NULL, hostCertificate);
    SecIdentityRef identity = certificate ? SecIdentityCreate(NULL, certificate, (SecKeyRef)CFArrayGetValueAtIndex(keys, 0)) : NULL;
    CFRelease(keys);
    if (certificate) CFRelease(certificate);
    if (!identity) return 0;

    const void *item = identity;
    CFArrayRef identityList = CFArrayCreate(NULL, &item, 1, &kCFTypeArrayCallBacks);
    CFRelease(identity);
    SSLContextRef tls = SSLCreateContext(NULL, kSSLClientSide, kSSLStreamType);
    if (!tls || !identityList) {
        if (identityList) CFRelease(identityList);
        if (tls) CFRelease(tls);
        return 0;
    }
    connection->tls = tls;
    OSStatus status = SSLSetCertificate(tls, identityList);
    CFRelease(identityList);
    if (status || SSLSetProtocolVersionMin(tls, kTLSProtocol12) ||
        SSLSetIOFuncs(tls, tlsRead, tlsWrite) || SSLSetConnection(tls, connection) ||
        SSLSetSessionOption(tls, kSSLSessionOptionBreakOnServerAuth, true)) return 0;
    if (SSLHandshake(tls) != errSSLServerAuthCompleted) return 0;

    SecTrustRef trust = NULL;
    if (SSLCopyPeerTrust(tls, &trust) || !trust) return 0;
    SecCertificateRef peer = SecTrustGetCertificateAtIndex(trust, 0);
    CFDataRef peerData = peer ? SecCertificateCopyData(peer) : NULL;
    int matches = peerData && CFEqual(peerData, peerCertificate);
    if (peerData) CFRelease(peerData);
    CFRelease(trust);
    return matches && SSLHandshake(tls) == noErr;
}

int BGRead(BGConnection *connection, void *buffer, size_t count) {
    size_t processed;
    int status = connection->tls ? SSLRead(connection->tls, buffer, count, &processed)
                                 : transfer(connection->socket, buffer, count, 0, &processed);
    return !status && processed == count;
}

int BGWrite(BGConnection *connection, const void *buffer, size_t count) {
    size_t processed;
    int status = connection->tls ? SSLWrite(connection->tls, buffer, count, &processed)
                                 : transfer(connection->socket, (void *)buffer, count, 1, &processed);
    return !status && processed == count;
}

void BGClose(BGConnection *connection) {
    if (connection->tls) CFRelease(connection->tls);
    close(connection->socket);
    free(connection);
}
