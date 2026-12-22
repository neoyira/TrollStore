#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <mach/mach.h>
#import <mach-o/dyld.h>
#import <sys/sysctl.h>
#import <unistd.h>
#import <stdlib.h>
#import <string.h>

extern mach_port_t bootstrap_port;

// Dopamine / RootHide jbserver XPC domain & action constants
#define TS_JBS_DOMAIN_SYSTEMWIDE            1
#define TS_JBS_SYSTEMWIDE_GET_JBROOT        1
#define TS_JBS_DOMAIN_ROOTHIDE              6
#define TS_JBS_ROOTHIDE_JAILBROKEN_CHECK    1

typedef void *(*ts_xpc_dictionary_create_t)(const char *const *keys, const void *const *values, size_t count);
typedef void (*ts_xpc_dictionary_set_uint64_t)(void *xdict, const char *key, uint64_t value);
typedef int64_t (*ts_xpc_dictionary_get_int64_t)(void *xdict, const char *key);
typedef bool (*ts_xpc_dictionary_get_bool_t)(void *xdict, const char *key);
typedef const char *(*ts_xpc_dictionary_get_string_t)(void *xdict, const char *key);
typedef void *(*ts_xpc_pipe_create_from_port_t)(mach_port_t port, uint64_t flags);
typedef int (*ts_xpc_pipe_routine_with_flags_t)(void *pipe, void *msg, void **reply, uint64_t flags);
typedef void (*ts_xpc_release_t)(void *obj);
typedef void *(*ts_xpc_get_type_t)(void *obj);

static inline void *ts_jbserver_bootstrap_pipe(void)
{
    static void *s_bootstrapPipe = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        ts_xpc_pipe_create_from_port_t p_pipe_create = (ts_xpc_pipe_create_from_port_t)dlsym(RTLD_DEFAULT, "xpc_pipe_create_from_port");
        if (!p_pipe_create) return;

        // Acquire a dedicated send right via task_get_special_port so we never
        // deallocate or corrupt the process's own bootstrap_port send right.
        // Cache the pipe for process lifetime, matching Dopamine's jbclient_xpc.
        mach_port_t bp = MACH_PORT_NULL;
        if (task_get_special_port(mach_task_self(), TASK_BOOTSTRAP_PORT, &bp) == KERN_SUCCESS && bp != MACH_PORT_NULL) {
            s_bootstrapPipe = p_pipe_create(bp, 0);
            if (!s_bootstrapPipe) {
                mach_port_deallocate(mach_task_self(), bp);
            }
        }
    });
    return s_bootstrapPipe;
}

static inline void *ts_jbserver_xpc_send(uint64_t domain, uint64_t action)
{
    static ts_xpc_dictionary_create_t p_dict_create = NULL;
    static ts_xpc_dictionary_set_uint64_t p_dict_set_uint64 = NULL;
    static ts_xpc_pipe_routine_with_flags_t p_pipe_routine = NULL;
    static ts_xpc_release_t p_release = NULL;
    static ts_xpc_get_type_t p_get_type = NULL;
    static void *p_type_dict = NULL;

    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        p_dict_create = (ts_xpc_dictionary_create_t)dlsym(RTLD_DEFAULT, "xpc_dictionary_create");
        p_dict_set_uint64 = (ts_xpc_dictionary_set_uint64_t)dlsym(RTLD_DEFAULT, "xpc_dictionary_set_uint64");
        p_pipe_routine = (ts_xpc_pipe_routine_with_flags_t)dlsym(RTLD_DEFAULT, "xpc_pipe_routine_with_flags");
        p_release = (ts_xpc_release_t)dlsym(RTLD_DEFAULT, "xpc_release");
        p_get_type = (ts_xpc_get_type_t)dlsym(RTLD_DEFAULT, "xpc_get_type");
        p_type_dict = dlsym(RTLD_DEFAULT, "_xpc_type_dictionary");
    });

    if (!p_dict_create || !p_dict_set_uint64 || !p_pipe_routine || !p_release) {
        return NULL;
    }

    void *xpipe = ts_jbserver_bootstrap_pipe();
    if (!xpipe) {
        return NULL;
    }

    void *xmsg = p_dict_create(NULL, NULL, 0);
    if (!xmsg) {
        return NULL;
    }

    p_dict_set_uint64(xmsg, "jb-domain", domain);
    p_dict_set_uint64(xmsg, "action", action);

    void *xreply = NULL;
    int err = p_pipe_routine(xpipe, xmsg, &xreply, 0);
    p_release(xmsg);

    if (err != 0 || !xreply) {
        if (xreply) p_release(xreply);
        return NULL;
    }

    if (p_get_type && p_type_dict && p_get_type(xreply) != p_type_dict) {
        p_release(xreply);
        return NULL;
    }

    return xreply;
}

// Returns @"roothide", @"rootless", @"jailbroken" if currently in an active jailbreak session,
// or nil if running in stock (non-jailbroken) iOS.
static inline NSString *ts_detectActiveJailbreakType(void)
{
    static ts_xpc_dictionary_get_int64_t p_dict_get_int64 = NULL;
    static ts_xpc_dictionary_get_bool_t p_dict_get_bool = NULL;
    static ts_xpc_dictionary_get_string_t p_dict_get_string = NULL;
    static ts_xpc_release_t p_release = NULL;

    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        p_dict_get_int64 = (ts_xpc_dictionary_get_int64_t)dlsym(RTLD_DEFAULT, "xpc_dictionary_get_int64");
        p_dict_get_bool = (ts_xpc_dictionary_get_bool_t)dlsym(RTLD_DEFAULT, "xpc_dictionary_get_bool");
        p_dict_get_string = (ts_xpc_dictionary_get_string_t)dlsym(RTLD_DEFAULT, "xpc_dictionary_get_string");
        p_release = (ts_xpc_release_t)dlsym(RTLD_DEFAULT, "xpc_release");
    });

    // 1. Official Dopamine-RootHide XPC check (JBS_DOMAIN_ROOTHIDE = 6, JBS_ROOTHIDE_JAILBROKEN_CHECK = 1)
    // Works even when RootHide hides jailbreak files/dylibs from the current process.
    if (p_dict_get_int64 && p_dict_get_bool && p_release) {
        void *xreply = ts_jbserver_xpc_send(TS_JBS_DOMAIN_ROOTHIDE, TS_JBS_ROOTHIDE_JAILBROKEN_CHECK);
        if (xreply) {
            int64_t result = p_dict_get_int64(xreply, "result");
            bool isJB = (result == 0) && p_dict_get_bool(xreply, "jailbroken");
            p_release(xreply);
            if (isJB) {
                return @"roothide";
            }
        }
    }

    // 2. Official Dopamine (Rootless & RootHide) XPC check (JBS_DOMAIN_SYSTEMWIDE = 1, JBS_SYSTEMWIDE_GET_JBROOT = 1)
    // launchdhook only answers this when Dopamine is actively running (cleared on reboot).
    if (p_dict_get_string && p_release) {
        void *xreply = ts_jbserver_xpc_send(TS_JBS_DOMAIN_SYSTEMWIDE, TS_JBS_SYSTEMWIDE_GET_JBROOT);
        if (xreply) {
            const char *rootPath = p_dict_get_string(xreply, "root-path");
            NSString *detected = nil;
            if (rootPath && rootPath[0] != '\0') {
                if (strstr(rootPath, ".jbroot-") != NULL) {
                    detected = @"roothide";
                } else {
                    detected = @"rootless";
                }
            }
            p_release(xreply);
            if (detected) {
                return detected;
            }
        }
    }

    // 3. Check loaded dynamic libraries in current process (runtime-only, cleared on reboot)
    uint32_t imageCount = _dyld_image_count();
    for (uint32_t i = 0; i < imageCount; i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name) continue;
        if (strstr(name, ".jbroot-") != NULL || strstr(name, "roothide") != NULL) {
            return @"roothide";
        }
        if (strstr(name, "systemhook") != NULL || strstr(name, "/var/jb/") != NULL || strstr(name, "ellekit") != NULL) {
            return @"rootless";
        }
        if (strstr(name, "libhooker") != NULL ||
            strstr(name, "MobileSubstrate") != NULL ||
            strstr(name, "Substrate") != NULL ||
            strstr(name, "Substitute") != NULL ||
            strstr(name, "TweakInject") != NULL) {
            return @"jailbroken";
        }
    }

    // 4. Check DYLD_INSERT_LIBRARIES environment variable
    const char *dyldInsert = getenv("DYLD_INSERT_LIBRARIES");
    if (dyldInsert && dyldInsert[0] != '\0') {
        if (strstr(dyldInsert, ".jbroot-") != NULL) return @"roothide";
        if (strstr(dyldInsert, "/var/jb") != NULL || strstr(dyldInsert, "systemhook") != NULL) return @"rootless";
        return @"jailbroken";
    }

    // 5. Check kern.bootargs (palera1n / checkra1n)
    char bootargs[512] = {0};
    size_t bootargsLen = sizeof(bootargs) - 1;
    if (sysctlbyname("kern.bootargs", bootargs, &bootargsLen, NULL, 0) == 0 && bootargs[0] != '\0') {
        if (strstr(bootargs, "rootdev=") != NULL ||
            strstr(bootargs, "amfi=") != NULL ||
            strstr(bootargs, "cs_enforcement_disable") != NULL) {
            return @"rootless";
        }
    }

    // 6. Check runtime-only PID/marker files in /tmp and /var/run (wiped on reboot)
    const char *runtimeMarkers[] = {
        "/tmp/jailbreakd.pid",
        "/var/run/jailbreakd.pid",
        "/var/run/substitute.pid",
        "/tmp/.jailbroken"
    };
    for (size_t i = 0; i < sizeof(runtimeMarkers) / sizeof(runtimeMarkers[0]); i++) {
        if (access(runtimeMarkers[i], F_OK) == 0) {
            return @"jailbroken";
        }
    }

    // 7. Check active jailbreak-only daemons in process list
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0 };
    size_t procSize = 0;
    if (sysctl(mib, 4, NULL, &procSize, NULL, 0) == 0 && procSize > 0) {
        struct kinfo_proc *procs = (struct kinfo_proc *)malloc(procSize);
        if (procs) {
            if (sysctl(mib, 4, procs, &procSize, NULL, 0) == 0) {
                size_t count = procSize / sizeof(struct kinfo_proc);
                const char *jbDaemons[] = {
                    "jailbreakd",
                    "amfidebilitate",
                    "substituded",
                    "jbd",
                    "roothided",
                    "ellekitd"
                };
                for (size_t i = 0; i < count; i++) {
                    const char *comm = procs[i].kp_proc.p_comm;
                    for (size_t j = 0; j < sizeof(jbDaemons) / sizeof(jbDaemons[0]); j++) {
                        if (strcmp(comm, jbDaemons[j]) == 0) {
                            BOOL isRootHide = (strcmp(comm, "roothided") == 0);
                            free(procs);
                            return isRootHide ? @"roothide" : @"jailbroken";
                        }
                    }
                }
            }
            free(procs);
        }
    }

    return nil;
}

static inline BOOL ts_isCurrentlyJailbroken(void)
{
    return ts_detectActiveJailbreakType() != nil;
}
