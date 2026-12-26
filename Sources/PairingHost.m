/*
 * Since iOS 27, Settings > Privacy & Security > Developer Mode lists computers on the network that offer to pair, and
 * asks for the code which the chosen one shows. Here, the app is that computer for the device that it runs on. The
 * protocol itself is in idevice, which comes with StikJIT. Leviidev's Husk and XeniOS pair in the same way.
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#import <Foundation/Foundation.h>

#include <arpa/inet.h>
#include <dns_sd.h>
#include <errno.h>
#include <ifaddrs.h>
#include <netinet/in.h>
#include <poll.h>
#include <pthread.h>
#include <stdatomic.h>
#include <sys/socket.h>
#include <unistd.h>

#include "PairingHost.h"
#include "idevice.h"

typedef struct {
    pairing_host_callback callback;
    void *context;
    bool has_shown_code;
    DNSServiceErrorType advertising_error;
    NSString *__strong problem;
} attempt;

static atomic_bool is_stopped;
/* The connection to stop, if there is one */
static pthread_mutex_t connection_lock = PTHREAD_MUTEX_INITIALIZER;
static int current_connection = -1;

static void set_connection(int connection) {
    pthread_mutex_lock(&connection_lock);
    current_connection = connection;
    pthread_mutex_unlock(&connection_lock);
}

void pairing_host_stop(void) {
    atomic_store(&is_stopped, true);
    pthread_mutex_lock(&connection_lock);
    if (current_connection >= 0) {
        shutdown(current_connection, SHUT_RDWR);
    }
    pthread_mutex_unlock(&connection_lock);
}

static NSString *message_of(struct IdeviceFfiError *error) {
    NSString *message = error->message ? @(error->message) : nil;
    int code = error->code;
    idevice_error_free(error);
    return message ?: [NSString stringWithFormat:@"error %d", code];
}

/* A socket for IPv4 on any free port */
static int listen_somewhere(in_port_t *port) {
    int listener = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in address = {.sin_len = sizeof(address), .sin_family = AF_INET};
    socklen_t length = sizeof(address);
    if (listener >= 0 &&
        (bind(listener, (struct sockaddr *)&address, length) != 0 || listen(listener, 4) != 0 ||
         getsockname(listener, (struct sockaddr *)&address, &length) != 0)) {
        close(listener);
        return -1;
    }
    *port = address.sin_port;
    return listener;
}

/* Another device that chose this app in its Settings would pair itself, and its file would be of no use here. */
static bool is_from_this_device(int connection) {
    struct sockaddr_in peer = {0};
    socklen_t length = sizeof(peer);
    if (getpeername(connection, (struct sockaddr *)&peer, &length) != 0 || peer.sin_family != AF_INET) {
        return false;
    }
    if (ntohl(peer.sin_addr.s_addr) >> 24 == IN_LOOPBACKNET) {
        return true;
    }
    struct ifaddrs *addresses = NULL;
    bool result = false;
    if (getifaddrs(&addresses) == 0) {
        for (struct ifaddrs *i = addresses; i && !result; i = i->ifa_next) {
            result = i->ifa_addr && i->ifa_addr->sa_family == AF_INET &&
                     ((struct sockaddr_in *)i->ifa_addr)->sin_addr.s_addr == peer.sin_addr.s_addr;
        }
        freeifaddrs(addresses);
    }
    return result;
}

static void advertised(DNSServiceRef service, DNSServiceFlags flags, DNSServiceErrorType error, const char *name,
                       const char *type, const char *domain, void *context) {
    attempt *a = context;
    a->advertising_error = error;
    if (error == kDNSServiceErr_NoError) {
        a->callback(NULL, a->context);
    }
}

static void show_code(const char *code, void *context) {
    attempt *a = context;
    a->has_shown_code = true;
    if (code) {
        a->callback(code, a->context);
    }
}

/* Makes the app visible to Settings. The system does this for us, as only few apps may send to everyone on a network. */
static DNSServiceErrorType advertise(DNSServiceRef *service, const char *name, NSDictionary *entries, in_port_t port,
                                     attempt *a) {
    TXTRecordRef record;
    TXTRecordCreate(&record, 0, NULL);
    for (NSString *key in entries) {
        id value = entries[key];
        NSData *data = [value isKindOfClass:NSData.class]
            ? value : [[value description] dataUsingEncoding:NSUTF8StringEncoding];
        TXTRecordSetValue(&record, key.UTF8String, (uint8_t)MIN(data.length, 255u), data.bytes);
    }
    DNSServiceErrorType error = DNSServiceRegister(service, 0, kDNSServiceInterfaceIndexAny, name,
                                                   "_remotepairing-pairable-host._tcp", NULL, NULL, port,
                                                   TXTRecordGetLength(&record), TXTRecordGetBytesPtr(&record),
                                                   advertised, a);
    TXTRecordDeallocate(&record);
    return error;
}

static NSString *describe(DNSServiceErrorType error) {
    switch (error) {
    case kDNSServiceErr_PolicyDenied:
        return @"The app needs the local network for this. Allow it in Settings → Privacy & Security → Local Network, "
                "and try again.";
    case kDNSServiceErr_DefunctConnection:
    case kDNSServiceErr_ServiceNotRunning:
        return @"iOS paused the app before you were done. Try again, and go straight to Settings.";
    default:
        return [NSString stringWithFormat:@"iOS did not let the app offer itself for pairing (error %d).", (int)error];
    }
}

/* Waits for the device. Returns its connection, or -1. */
static int wait_for_device(int listener, DNSServiceRef service, NSDate *deadline, attempt *a) {
    while (!atomic_load(&is_stopped)) {
        if (deadline.timeIntervalSinceNow < 0) {
            a->problem = @"Nobody chose the app in Settings. Try again when you are ready.";
            return -1;
        }
        struct pollfd files[] = {{.fd = listener, .events = POLLIN}, {.fd = DNSServiceRefSockFD(service), .events = POLLIN}};
        if (poll(files, 2, 500) < 0) {
            if (errno == EINTR) {
                continue;
            }
            a->problem = @(strerror(errno));
            return -1;
        }
        if (files[1].revents) {
            DNSServiceErrorType error = DNSServiceProcessResult(service);
            if (error != kDNSServiceErr_NoError || a->advertising_error != kDNSServiceErr_NoError) {
                a->problem = describe(error != kDNSServiceErr_NoError ? error : a->advertising_error);
                return -1;
            }
        }
        /* iOS takes the sockets of an app that it paused. */
        if (files[0].revents & (POLLERR | POLLNVAL | POLLHUP)) {
            a->problem = describe(kDNSServiceErr_DefunctConnection);
            return -1;
        }
        if (files[0].revents & POLLIN) {
            int connection = accept(listener, NULL, NULL);
            if (connection >= 0 && is_from_this_device(connection)) {
                setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &(int){1}, sizeof(int));
                return connection;
            }
            if (connection >= 0) {
                close(connection);
            }
        }
    }
    return -1;
}

/* From offering to pair to the end of one connection */
static NSData *pair_once(const char *name, NSDate *deadline, attempt *a) {
    struct PairableHostHandle *host = NULL;
    char *service_name = NULL;
    uint8_t *entries = NULL;
    uintptr_t entries_length = 0;
    struct IdeviceFfiError *error = pairable_host_prepare(name, NULL, false, &host, &service_name, &entries,
                                                          &entries_length, NULL);
    if (error) {
        a->problem = message_of(error);
        return nil;
    }
    NSDictionary *record = [NSPropertyListSerialization propertyListWithData:[NSData dataWithBytes:entries length:entries_length]
                                                                     options:0 format:NULL error:NULL];
    idevice_data_free(entries, entries_length);

    NSData *result = nil;
    DNSServiceRef service = NULL;
    in_port_t port = 0;
    int listener = listen_somewhere(&port);
    if (listener < 0) {
        a->problem = @(strerror(errno));
    } else if ((a->advertising_error = advertise(&service, service_name, record, port, a)) != kDNSServiceErr_NoError) {
        a->problem = describe(a->advertising_error);
    } else {
        int connection = wait_for_device(listener, service, deadline, a);
        if (connection >= 0) {
            struct RpPairingFileHandle *file = NULL;
            set_connection(connection);
            error = pairable_host_accept_fd(host, connection, show_code, a, NULL, &file);
            set_connection(-1);
            close(connection);
            uint8_t *bytes = NULL;
            uintptr_t length = 0;
            if (!error) {
                error = rp_pairing_file_to_bytes(file, &bytes, &length);
            }
            if (error) {
                a->problem = [NSString stringWithFormat:@"The pairing did not work: %@", message_of(error)];
            } else {
                result = [NSData dataWithBytes:bytes length:length];
                idevice_data_free(bytes, length);
            }
            rp_pairing_file_free(file);
        }
    }
    if (service) {
        DNSServiceRefDeallocate(service);
    }
    if (listener >= 0) {
        close(listener);
    }
    idevice_string_free(service_name);
    pairable_host_free(host);
    return result;
}

uint8_t *pairing_host_run(const char *name, double seconds, pairing_host_callback callback, void *context,
                          size_t *length, char *error_message, size_t error_capacity) {
    @autoreleasepool {
        atomic_store(&is_stopped, false);
        attempt a = {.callback = callback, .context = context};
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:seconds];
        NSData *file = nil;
        /* A connection that ended before there was a code was not the user's. */
        for (int tries = 0; tries < 10 && !file && !a.has_shown_code && !atomic_load(&is_stopped); tries++) {
            a.problem = nil;
            file = pair_once(name, deadline, &a);
            if (deadline.timeIntervalSinceNow < 0 || a.advertising_error != kDNSServiceErr_NoError) {
                break;
            }
        }
        uint8_t *copy = file.length ? malloc(file.length) : NULL;
        if (copy) {
            memcpy(copy, file.bytes, file.length);
            *length = file.length;
        } else {
            NSString *problem = atomic_load(&is_stopped) ? @"" : a.problem ?: @"The pairing did not work. Try again.";
            strlcpy(error_message, problem.UTF8String, error_capacity);
        }
        return copy;
    }
}
