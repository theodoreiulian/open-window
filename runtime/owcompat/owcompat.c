/* SPDX-License-Identifier: MIT */
#include <CoreFoundation/CoreFoundation.h>
#define BOOL OBJC_BOOL
#include <objc/message.h>
#include <objc/runtime.h>
#undef BOOL
#include <dlfcn.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <pthread/introspection.h>
#include <pthread/qos.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <mach/mach.h>
#include <sys/sysctl.h>
#include <time.h>
#include <unistd.h>

#include "windef.h"
#include "winternl.h"
#include "wine/debug.h"

WINE_DEFAULT_DEBUG_CHANNEL(owcompat);

extern void prepend_dll_path(const char *path);
/* CodeWeavers ntdll.so (CX Hack 24067): adds a WINEDLLOVERRIDES-level entry such as L"d3d11=n,b". */
extern void add_load_order_override(const WCHAR *entry);

enum backend { AUTO, WINED3D, DXMT, DXVK, D3DMETAL };

static const char *const backend_names[] = {"auto", "wined3d", "dxmt", "dxvk", "d3dmetal"};

static enum backend backend_named(const char *name)
{
    if (name)
        for (enum backend backend = WINED3D; backend <= D3DMETAL; ++backend)
            if (!strcmp(name, backend_names[backend])) return backend;
    return AUTO;
}

static CFTypeRef dictionary_get(CFTypeRef object, CFStringRef key)
{
    if (!object || CFGetTypeID(object) != CFDictionaryGetTypeID()) return NULL;
    return CFDictionaryGetValue(object, key);
}

static bool cf_string(CFTypeRef value, char *out, size_t size)
{
    if (!value || CFGetTypeID(value) != CFStringGetTypeID()) return false;
    CFStringRef string = value;
    if (CFStringFind(string, CFSTR("\0"), 0).location != kCFNotFound) return false;
    return CFStringGetCString(string, out, size, kCFStringEncodingUTF8);
}

/* Precedence tiers of a matching entry: both keys beat a Steam app ID alone,
   which beats an executable name alone. */
enum tier { NO_MATCH, EXE_TIER, APP_TIER, EXE_APP_TIER };

static const char *const tier_names[] = {"none", "exe", "app", "exe+app"};

static enum tier rule_tier(CFTypeRef rule, CFStringRef image, long app_id)
{
    CFTypeRef match = dictionary_get(rule, CFSTR("match"));
    CFTypeRef name = dictionary_get(match, CFSTR("exeName"));
    CFTypeRef number = dictionary_get(match, CFSTR("steamAppID"));
    bool has_name = name && CFGetTypeID(name) == CFStringGetTypeID();
    bool has_app = number && CFGetTypeID(number) == CFNumberGetTypeID();
    if (!has_name && !has_app) return NO_MATCH;
    if (has_name && (!image || CFStringCompare(name, image, kCFCompareCaseInsensitive) != kCFCompareEqualTo))
        return NO_MATCH;
    if (has_app)
    {
        long value = 0;
        if (app_id <= 0 || !CFNumberGetValue(number, kCFNumberLongType, &value) || value != app_id)
            return NO_MATCH;
    }
    return has_name && has_app ? EXE_APP_TIER : has_app ? APP_TIER : EXE_TIER;
}

static CFArrayRef document_rules(CFTypeRef document)
{
    CFTypeRef version = dictionary_get(document, CFSTR("schemaVersion"));
    int schema = 0;
    if (!version || CFGetTypeID(version) != CFNumberGetTypeID() ||
        !CFNumberGetValue(version, kCFNumberIntType, &schema) || schema != 1)
        return NULL;
    CFTypeRef entries = dictionary_get(document, CFSTR("entries"));
    return entries && CFGetTypeID(entries) == CFArrayGetTypeID() ? entries : NULL;
}

/* Case-insensitive ASCII comparison of a NUL-terminated name prefix. */
static bool env_name_is(const WCHAR *entry, const char *name)
{
    for (; *name; ++name, ++entry)
    {
        WCHAR c = *entry;
        if (c >= 'a' && c <= 'z') c -= 'a' - 'A';
        char n = *name;
        if (n >= 'a' && n <= 'z') n -= 'a' - 'A';
        if (c != (WCHAR)n) return false;
    }
    return *entry == '=';
}

static long env_app_id(const WCHAR *value)
{
    long result = 0;
    int digits = 0;
    for (; *value; ++value)
    {
        if (*value < '0' || *value > '9' || ++digits > 10) return 0;
        result = result * 10 + (*value - '0');
    }
    return digits && result <= 0x7fffffff ? result : 0;
}

/* The Steam app ID of a game Steam started, from this process's Windows
   environment. Wine starts a child with its parent's Unix environment, so the
   variables Steam puts in the game's Windows environment never reach
   getenv(); the process parameters are already built when this runs. Children
   of the game inherit the Windows environment, and with it the ID. SteamAppId
   wins; SteamGameId counts only when it is a plain app ID (shortcuts and mods
   use 64-bit game IDs). */
static long steam_app_id(void)
{
    const RTL_USER_PROCESS_PARAMETERS *params = NtCurrentTeb()->Peb->ProcessParameters;
    const WCHAR *entry = params ? params->Environment : NULL;
    if (!entry) return 0;
    const WCHAR *end = params->EnvironmentSize ? entry + params->EnvironmentSize / sizeof(WCHAR) : NULL;
    long app = 0, game = 0;
    while ((!end || entry < end) && *entry)
    {
        size_t length = 0;
        while ((!end || entry + length < end) && entry[length]) ++length;
        if (env_name_is(entry, "SteamAppId")) app = env_app_id(entry + sizeof("SteamAppId"));
        else if (env_name_is(entry, "SteamGameId")) game = env_app_id(entry + sizeof("SteamGameId"));
        entry += length + 1;
    }
    return app ? app : game;
}

static CFDataRef read_database(void)
{
    const char *path = getenv("OW_COMPATDB");
    if (!path || path[0] != '/') return NULL;

    int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return NULL;
    CFDataRef data = NULL;
    struct stat status;
    if (!fstat(fd, &status) && S_ISREG(status.st_mode) && status.st_size > 0 && status.st_size <= 256 * 1024)
    {
        size_t length = status.st_size;
        UInt8 *json = malloc(length);
        if (json)
        {
            ssize_t count = pread(fd, json, length, 0);
            if (count == (ssize_t)length) data = CFDataCreate(kCFAllocatorDefault, json, length);
            free(json);
        }
    }
    close(fd);
    return data;
}

static CFStringRef image_basename(void)
{
    union
    {
        UNICODE_STRING string;
        WCHAR buffer[32768];
    } image;
    const UNICODE_STRING *name = &image.string;
    if (NtQueryInformationProcess(GetCurrentProcess(), ProcessImageFileName, &image, sizeof(image), NULL) ||
        !name->Length)
        name = &NtCurrentTeb()->Peb->ProcessParameters->ImagePathName;

    const WCHAR *basename = name->Buffer;
    size_t units = name->Length / sizeof(WCHAR);
    for (size_t index = 0; index < units; ++index)
        if (name->Buffer[index] == '/' || name->Buffer[index] == '\\') basename = name->Buffer + index + 1;
    return CFStringCreateWithCharacters(kCFAllocatorDefault, basename, name->Buffer + units - basename);
}

static bool valid_rule_key(const char *key)
{
    static const char *const reserved[] = {"OW_", "DYLD_", "LD_", "WINE", "CX_", "XDG_", "TMPDIR",
                                          "HOME", "PATH", "USER", "LOGNAME"};
    for (size_t index = 0; index < sizeof(reserved) / sizeof(*reserved); ++index)
        if (!strncmp(key, reserved[index], strlen(reserved[index]))) return false;
    return *key && strspn(key, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_0123456789") == strlen(key);
}

static void apply_variable(const void *key, const void *value, void *unused)
{
    char name[256], setting[8192];
    (void)unused;
    if (cf_string(key, name, sizeof(name)) && valid_rule_key(name) && cf_string(value, setting, sizeof(setting)))
        setenv(name, setting, 1);
}

static bool has_argument(const WCHAR *line, size_t length, const WCHAR *argument, size_t count)
{
    for (size_t start = 0; start + count <= length; ++start)
    {
        if (memcmp(line + start, argument, count * sizeof(WCHAR))) continue;
        const size_t end = start + count;
        if ((!start || line[start - 1] == ' ' || line[start - 1] == '\t' || line[start - 1] == '"') &&
            (end == length || line[end] == ' ' || line[end] == '\t' || line[end] == '"'))
            return true;
    }
    return false;
}

/* Appends a rule's `appendArguments` to the Windows command line of this
   process. The resolver runs after Wine builds the process parameters and
   before any PE code reads them, so this also covers processes started by
   another Windows program (Steam starting steamwebhelper.exe), which the
   launcher cannot reach. An argument already present as a whole token is
   not repeated. An argument containing a double quote, or one that needs
   quoting and ends in a backslash, is ignored. A WoW64 process reads a
   32-bit copy of the parameters that Wine built before loading this
   library, so wow_peb (the PEB32 address, or 0) gets the same line. */
static void append_arguments(CFTypeRef list, ULONG_PTR wow_peb)
{
    if (!list || CFGetTypeID(list) != CFArrayGetTypeID() || !CFArrayGetCount(list)) return;

    CFArrayRef arguments = list;
    UNICODE_STRING *line = &NtCurrentTeb()->Peb->ProcessParameters->CommandLine;
    size_t used = line->Length / sizeof(WCHAR), capacity = used + 1;
    for (CFIndex index = 0; index < CFArrayGetCount(arguments); ++index)
    {
        CFTypeRef argument = CFArrayGetValueAtIndex(arguments, index);
        if (argument && CFGetTypeID(argument) == CFStringGetTypeID())
            capacity += CFStringGetLength(argument) + 3;
    }
    if (capacity > 32767)
    {
        WINE_WARN("appendArguments would exceed 32767 characters; command line unchanged\n");
        return;
    }

    void *base = NULL;
    SIZE_T size = capacity * sizeof(WCHAR);
    /* The 32-bit UNICODE_STRING32 needs a buffer below 2 GiB, as Wine uses for its own copy. */
    if (NtAllocateVirtualMemory(GetCurrentProcess(), &base, wow_peb ? 0x7fffffff : 0, &size,
                                MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE))
        return;
    WCHAR *buffer = base;
    if (used) memcpy(buffer, line->Buffer, used * sizeof(WCHAR));
    const size_t original = used;

    for (CFIndex index = 0; index < CFArrayGetCount(arguments); ++index)
    {
        CFTypeRef argument = CFArrayGetValueAtIndex(arguments, index);
        if (!argument || CFGetTypeID(argument) != CFStringGetTypeID()) continue;
        const CFIndex count = CFStringGetLength(argument);
        if (!count) continue;
        WCHAR *text = buffer + used + 2; /* room for the separator and an opening quote */
        CFStringGetCharacters(argument, CFRangeMake(0, count), (UniChar *)text);
        bool quote = false, valid = true;
        for (CFIndex i = 0; i < count; ++i)
        {
            if (text[i] == '"' || !text[i]) valid = false;
            if (text[i] == ' ' || text[i] == '\t') quote = true;
        }
        /* CommandLineToArgvW would read `\"` as an escaped quote. */
        if (quote && text[count - 1] == '\\') valid = false;
        if (!valid || has_argument(buffer, used, text, count)) continue;
        buffer[used++] = ' ';
        if (quote) buffer[used++] = '"';
        memmove(buffer + used, text, count * sizeof(WCHAR));
        used += count;
        if (quote) buffer[used++] = '"';
    }
    buffer[used] = 0;

    if (used == original)
    {
        SIZE_T zero = 0;
        NtFreeVirtualMemory(GetCurrentProcess(), &base, &zero, MEM_RELEASE);
        return;
    }
    line->Buffer = buffer;
    line->Length = used * sizeof(WCHAR);
    line->MaximumLength = (used + 1) * sizeof(WCHAR);
    if (wow_peb)
    {
        RTL_USER_PROCESS_PARAMETERS32 *params = ULongToPtr(((PEB32 *)wow_peb)->ProcessParameters);
        params->CommandLine.Buffer = PtrToUlong(buffer);
        params->CommandLine.Length = line->Length;
        params->CommandLine.MaximumLength = line->MaximumLength;
    }
    WINE_TRACE("command line %s\n", wine_dbgstr_wn(buffer, used));
}

/* One variable of a rule, as the Windows environment spells it. */
struct windows_variable
{
    char name[256];
    WCHAR *value;
    CFIndex value_length;
};

struct windows_variables
{
    struct windows_variable *list;
    CFIndex count;
};

/* Length in WCHARs of an environment block up to its final NUL, from its
   recorded size or, when that is 0, by scanning for the double NUL. */
static size_t environment_units(const WCHAR *block, size_t bytes)
{
    if (bytes) return bytes / sizeof(WCHAR);
    size_t units = 0;
    while (block[units] || block[units + 1]) ++units;
    return units;
}

static void collect_windows_variable(const void *key, const void *value, void *context)
{
    struct windows_variables *variables = context;
    struct windows_variable *variable = &variables->list[variables->count];
    if (!cf_string(key, variable->name, sizeof(variable->name)) || !valid_rule_key(variable->name)) return;
    if (!value || CFGetTypeID(value) != CFStringGetTypeID()) return;
    if (CFStringFind(value, CFSTR("\0"), 0).location != kCFNotFound) return;
    variable->value_length = CFStringGetLength(value);
    variable->value = malloc((variable->value_length + 1) * sizeof(WCHAR));
    if (!variable->value) return;
    CFStringGetCharacters(value, CFRangeMake(0, variable->value_length), (UniChar *)variable->value);
    variables->count++;
}

/* Copies `entries` (a block of NAME=VALUE strings) to a new allocation, below
   2 GiB when `low` is set, leaving out the names `list` sets and appending
   them. Returns the block and its size in bytes through `size`. */
static WCHAR *build_environment(const WCHAR *entries, size_t units, const struct windows_variable *list,
                                CFIndex count, bool low, SIZE_T *size)
{
    size_t capacity = units + 2;
    for (CFIndex index = 0; index < count; ++index)
        capacity += strlen(list[index].name) + 1 + list[index].value_length + 1;
    void *base = NULL;
    SIZE_T bytes = capacity * sizeof(WCHAR);
    if (NtAllocateVirtualMemory(GetCurrentProcess(), &base, low ? 0x7fffffff : 0, &bytes,
                                MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE))
        return NULL;
    WCHAR *out = base, *cursor = out;
    const WCHAR *entry = entries;
    while (entry < entries + units && *entry)
    {
        size_t length = 0;
        while (entry + length < entries + units && entry[length]) ++length;
        bool replaced = false;
        for (CFIndex index = 0; index < count && !replaced; ++index)
            replaced = env_name_is(entry, list[index].name);
        if (!replaced)
        {
            memcpy(cursor, entry, length * sizeof(WCHAR));
            cursor += length;
            *cursor++ = 0;
        }
        entry += length + 1;
    }
    for (CFIndex index = 0; index < count; ++index)
    {
        for (const char *name = list[index].name; *name; ++name) *cursor++ = (unsigned char)*name;
        *cursor++ = '=';
        memcpy(cursor, list[index].value, list[index].value_length * sizeof(WCHAR));
        cursor += list[index].value_length;
        *cursor++ = 0;
    }
    if (cursor == out) *cursor++ = 0; /* an empty block is two NULs */
    *cursor++ = 0;
    *size = (cursor - out) * sizeof(WCHAR);
    return out;
}

/* Puts a rule's env variables in this process's Windows environment as well.
   setenv() reaches only Unix-side readers (D3DMetal, this library). PE modules
   (DXMT's and DXVK's d3d11.dll and dxgi.dll, icu.dll) read
   GetEnvironmentVariableW, and Wine built the Windows environment from the
   parent's block before this runs, so for a game Steam starts those readers
   would never see the rule. The block is rebuilt in a new allocation, like
   the command line, with the rule's variables replacing any of the same name
   (compared case-insensitively, as Windows does). A WoW64 process keeps a
   separate 32-bit copy, which gets its own block below 2 GiB: either side may
   later replace and free its block. */
static void apply_windows_environment(CFDictionaryRef env, ULONG_PTR wow_peb)
{
    const CFIndex total = CFDictionaryGetCount(env);
    if (!total) return;
    struct windows_variables variables = {calloc(total, sizeof(struct windows_variable)), 0};
    if (!variables.list) return;
    CFDictionaryApplyFunction(env, collect_windows_variable, &variables);

    RTL_USER_PROCESS_PARAMETERS *params = NtCurrentTeb()->Peb->ProcessParameters;
    if (variables.count && params && params->Environment)
    {
        const WCHAR *old = params->Environment;
        SIZE_T size = 0;
        WCHAR *block = build_environment(old, environment_units(old, params->EnvironmentSize), variables.list,
                                         variables.count, false, &size);
        if (block)
        {
            params->Environment = block;
            params->EnvironmentSize = size;
            WINE_TRACE("windows environment: %ld variables\n", (long)variables.count);
        }
        if (block && wow_peb)
        {
            RTL_USER_PROCESS_PARAMETERS32 *params32 = ULongToPtr(((PEB32 *)wow_peb)->ProcessParameters);
            const WCHAR *old32 = ULongToPtr(params32->Environment);
            if (old32)
            {
                SIZE_T size32 = 0;
                WCHAR *block32 = build_environment(old32, environment_units(old32, params32->EnvironmentSize),
                                                   variables.list, variables.count, true, &size32);
                if (block32)
                {
                    params32->Environment = PtrToUlong(block32);
                    params32->EnvironmentSize = size32;
                }
            }
        }
    }
    for (CFIndex index = 0; index < variables.count; ++index) free(variables.list[index].value);
    free(variables.list);
}

static void merge_dictionary(CFMutableDictionaryRef target, CFTypeRef source)
{
    if (!source || CFGetTypeID(source) != CFDictionaryGetTypeID()) return;
    CFIndex count = CFDictionaryGetCount(source);
    const void **keys = calloc(count ? count : 1, sizeof(*keys)), **values = calloc(count ? count : 1, sizeof(*values));
    if (keys && values)
    {
        CFDictionaryGetKeysAndValues(source, keys, values);
        for (CFIndex index = 0; index < count; ++index) CFDictionarySetValue(target, keys[index], values[index]);
    }
    free(keys);
    free(values);
}

static void trace_variable(const void *key, const void *value, void *label)
{
    char name[256], setting[512];
    if (cf_string(key, name, sizeof(name)) && cf_string(value, setting, sizeof(setting)))
        WINE_TRACE("%s %s=%s\n", (const char *)label, name, setting);
}

/* Module names and load orders of a dllOverrides entry, as WINEDLLOVERRIDES
   spells them ("d3d11" = "n,b"; an empty order disables the module). */
static bool valid_dll_override(const char *name, const char *order)
{
    return *name && strlen(name) < 128 && strcspn(name, "=;, \t") == strlen(name) &&
           strspn(order, "nbd,") == strlen(order);
}

static void apply_dll_override(const void *key, const void *value, void *unused)
{
    char name[128], order[16], entry[160];
    (void)unused;
    if (!cf_string(key, name, sizeof(name)) || !cf_string(value, order, sizeof(order)) ||
        !valid_dll_override(name, order) || snprintf(entry, sizeof(entry), "%s=%s", name, order) >= (int)sizeof(entry))
        return;
    WCHAR wide[160];
    size_t length = strlen(entry);
    for (size_t index = 0; index <= length; ++index) wide[index] = (unsigned char)entry[index];
    add_load_order_override(wide);
    WINE_TRACE("dll %s\n", entry);
}

/* Applies every entry matching this process. Entries are layered by tier:
   executable name, then Steam app ID, then both. Within a tier an earlier
   entry wins, because the runtime file lists the highest priority first.
   graphicsBackend comes from the highest-precedence entry that names one,
   env and dllOverrides merge key by key, and appendArguments accumulate from
   the lowest precedence up (an argument already present is not repeated). */
static enum backend read_rule(CFStringRef image, ULONG_PTR wow_peb)
{
    const long app_id = steam_app_id();
    if (app_id) WINE_TRACE("steam app id %ld\n", app_id);
    CFDataRef data = read_database();
    if (!data) return AUTO;

    /* NSJSONSerialization parses the bounded buffer. NSArray, NSDictionary and
       NSString bridge to their Core Foundation counterparts. */
    id (*send)(id, SEL) = (void *)objc_msgSend;
    id pool = send((id)objc_getClass("NSAutoreleasePool"), sel_registerName("new"));
    id (*parse)(id, SEL, CFDataRef, unsigned long, id *) = (void *)objc_msgSend;
    id document = parse((id)objc_getClass("NSJSONSerialization"),
                        sel_registerName("JSONObjectWithData:options:error:"), data, 0, NULL);
    CFArrayRef rules = document_rules(document);
    enum backend result = AUTO;
    CFMutableDictionaryRef env = CFDictionaryCreateMutable(kCFAllocatorDefault, 0, &kCFTypeDictionaryKeyCallBacks,
                                                           &kCFTypeDictionaryValueCallBacks);
    CFMutableDictionaryRef dlls = CFDictionaryCreateMutable(kCFAllocatorDefault, 0, &kCFTypeDictionaryKeyCallBacks,
                                                            &kCFTypeDictionaryValueCallBacks);
    CFMutableArrayRef arguments = CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks);
    const CFIndex count = rules ? CFArrayGetCount(rules) : 0;
    for (enum tier tier = EXE_TIER; tier <= EXE_APP_TIER && env && dlls && arguments; ++tier)
    {
        for (CFIndex index = count - 1; index >= 0; --index)
        {
            CFTypeRef rule = CFArrayGetValueAtIndex(rules, index);
            if (rule_tier(rule, image, app_id) != tier) continue;
            char id[128] = "?", backend[32];
            cf_string(dictionary_get(rule, CFSTR("id")), id, sizeof(id));
            WINE_TRACE("rule %s (%s)\n", id, tier_names[tier]);
            if (cf_string(dictionary_get(rule, CFSTR("graphicsBackend")), backend, sizeof(backend)) &&
                backend_named(backend) != AUTO)
                result = backend_named(backend);
            merge_dictionary(env, dictionary_get(rule, CFSTR("env")));
            merge_dictionary(dlls, dictionary_get(rule, CFSTR("dllOverrides")));
            CFTypeRef list = dictionary_get(rule, CFSTR("appendArguments"));
            if (list && CFGetTypeID(list) == CFArrayGetTypeID())
                CFArrayAppendArray(arguments, list, CFRangeMake(0, CFArrayGetCount(list)));
        }
    }
    if (env)
    {
        CFDictionaryApplyFunction(env, apply_variable, NULL);
        apply_windows_environment(env, wow_peb);
        CFDictionaryApplyFunction(env, trace_variable, (void *)"env");
        CFRelease(env);
    }
    if (dlls)
    {
        CFDictionaryApplyFunction(dlls, apply_dll_override, NULL);
        CFRelease(dlls);
    }
    if (arguments)
    {
        append_arguments(arguments, wow_peb);
        CFRelease(arguments);
    }
    send(pool, sel_registerName("drain"));
    CFRelease(data);
    return result;
}

/* Frame log for benchmarks. When OPENWINDOW_FRAME_LOG names a directory, each
   process appends one line per -[CAMetalLayer nextDrawable] to
   <dir>/frames-<unix pid>.log: CLOCK_UPTIME_RAW nanoseconds and the layer
   address. Every Metal presenter (D3DMetal, DXMT, MoltenVK) takes a drawable
   once per frame, so the intervals are frame times. One write(2) per frame. */
static int frame_log = -1;
static IMP next_drawable;

static id next_drawable_logged(id self, SEL command)
{
    id drawable = ((id (*)(id, SEL))next_drawable)(self, command);
    char line[64];
    int length = snprintf(line, sizeof(line), "%llu %llx\n",
                          (unsigned long long)clock_gettime_nsec_np(CLOCK_UPTIME_RAW),
                          (unsigned long long)(uintptr_t)self);
    if (length > 0 && length < (int)sizeof(line)) (void)!write(frame_log, line, length);
    return drawable;
}

static void start_frame_log(const char *image)
{
    const char *directory = getenv("OPENWINDOW_FRAME_LOG");
    char path[PATH_MAX];
    if (!directory || directory[0] != '/' ||
        snprintf(path, sizeof(path), "%s/frames-%d.log", directory, (int)getpid()) >= (int)sizeof(path))
        return;
    if (!dlopen("/System/Library/Frameworks/QuartzCore.framework/QuartzCore", RTLD_LAZY | RTLD_GLOBAL)) return;
    Class layer = objc_getClass("CAMetalLayer");
    Method method = layer ? class_getInstanceMethod(layer, sel_registerName("nextDrawable")) : NULL;
    if (!method) return;
    frame_log = open(path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0644);
    if (frame_log < 0) return;
    char header[PATH_MAX + 128];
    int length = snprintf(header, sizeof(header), "# openwindow frame log 1 pid=%d image=%s clock=uptime-raw-ns\n",
                          (int)getpid(), image);
    if (length > 0 && length < (int)sizeof(header)) (void)!write(frame_log, header, length);
    next_drawable = method_setImplementation(method, (IMP)next_drawable_logged);
    WINE_TRACE("frame log %s\n", path);
}

/* Thread QoS for benchmarks and per-game rules. When OPENWINDOW_THREAD_QOS is
   user-interactive, user-initiated, default or utility, the main thread and
   every thread started later get that QoS class, which macOS uses for core
   placement (P or E) and scheduling priority. A new pthread does not inherit
   its creator's class, so libpthread's introspection hook sets it on each
   thread as it starts; threads Wine created before this library loaded get a
   QoS override instead. Wine's own per-thread priority policies (wineserver
   apply_thread_priority) still apply on top. Outside a foreground app's main
   thread, macOS caps user-interactive at the user-initiated priority (37). */
static qos_class_t thread_qos = QOS_CLASS_UNSPECIFIED;
static pthread_introspection_hook_t previous_thread_hook;

static void thread_started(unsigned int event, pthread_t thread, void *address, size_t size)
{
    if (event == PTHREAD_INTROSPECTION_THREAD_START && thread == pthread_self())
        pthread_set_qos_class_self_np(thread_qos, 0);
    if (previous_thread_hook) previous_thread_hook(event, thread, address, size);
}

static void start_thread_qos(void)
{
    static const struct { const char *name; qos_class_t qos; } classes[] = {
        {"user-interactive", QOS_CLASS_USER_INTERACTIVE},
        {"user-initiated", QOS_CLASS_USER_INITIATED},
        {"default", QOS_CLASS_DEFAULT},
        {"utility", QOS_CLASS_UTILITY},
    };
    const char *requested = getenv("OPENWINDOW_THREAD_QOS");
    if (!requested) return;
    for (size_t index = 0; index < sizeof(classes) / sizeof(*classes); ++index)
    {
        if (strcmp(requested, classes[index].name)) continue;
        thread_qos = classes[index].qos;
        pthread_set_qos_class_self_np(thread_qos, 0);
        previous_thread_hook = pthread_introspection_hook_install(thread_started);
        /* Threads Wine started before this library loaded keep their class
           unless overridden; the overrides last for the process lifetime. */
        thread_act_array_t threads;
        mach_msg_type_number_t count = 0;
        if (task_threads(mach_task_self(), &threads, &count) == KERN_SUCCESS)
        {
            for (mach_msg_type_number_t thread = 0; thread < count; ++thread)
            {
                pthread_t handle = pthread_from_mach_thread_np(threads[thread]);
                if (handle && handle != pthread_self()) pthread_override_qos_class_start_np(handle, thread_qos, 0);
                mach_port_deallocate(mach_task_self(), threads[thread]);
            }
            vm_deallocate(mach_task_self(), (vm_address_t)threads, count * sizeof(*threads));
        }
        WINE_TRACE("thread qos %s\n", requested);
        return;
    }
    WINE_WARN("unknown OPENWINDOW_THREAD_QOS %s\n", requested);
}

static bool os_supports_dxmt(void)
{
    char version[32];
    size_t size = sizeof(version);
    return !sysctlbyname("kern.osproductversion", version, &size, NULL, 0) && atoi(version) >= 15;
}

static bool file_exists(const char *root, const char *relative)
{
    char path[PATH_MAX];
    struct stat status;
    return snprintf(path, sizeof(path), "%s/%s", root, relative) < (int)sizeof(path) &&
           !stat(path, &status) && S_ISREG(status.st_mode);
}

static bool backend_root(enum backend backend, const char *lib, const char *gptk, bool wow64, char *root)
{
    const char *arch = wow64 ? "i386-windows" : "x86_64-windows";
    char module[64];
    if (backend == D3DMETAL)
    {
        if (wow64 || !gptk || !file_exists(gptk, "external/libd3dshared.dylib") ||
            !file_exists(gptk, "external/D3DMetal.framework/D3DMetal") ||
            snprintf(root, PATH_MAX, "%s/wine", gptk) >= PATH_MAX)
            return false;
        return file_exists(root, "x86_64-windows/d3d11.dll") &&
               file_exists(root, "x86_64-windows/dxgi.dll") &&
               file_exists(root, "x86_64-unix/d3d11.so");
    }
    if (backend == DXMT)
    {
        if (!os_supports_dxmt() ||
            !file_exists(lib, "graphics/dxmt/x86_64-unix/winemetal.so") ||
            snprintf(root, PATH_MAX, "%s/graphics/dxmt", lib) >= PATH_MAX)
            return false;
        return snprintf(module, sizeof(module), "%s/d3d11.dll", arch) < (int)sizeof(module) &&
               file_exists(root, module) &&
               snprintf(module, sizeof(module), "%s/dxgi.dll", arch) < (int)sizeof(module) &&
               file_exists(root, module) &&
               snprintf(module, sizeof(module), "%s/winemetal.dll", arch) < (int)sizeof(module) &&
               file_exists(root, module);
    }
    if (backend == DXVK)
    {
        if (snprintf(root, PATH_MAX, "%s/graphics/dxvk", lib) >= PATH_MAX)
            return false;
        snprintf(module, sizeof(module), "%s/d3d11.dll", arch);
        if (file_exists(root, module)) return true;
        snprintf(module, sizeof(module), "%s/d3d9.dll", arch);
        return file_exists(root, module);
    }
    return false;
}

__attribute__((constructor))
static void select_backend(void)
{
    if (!getenv("OW_GRAPHICS_BACKEND") && !getenv("OW_COMPATDB") && !getenv("OW_D3DMETAL_ROOT"))
        return;

    Dl_info own;
    char lib[PATH_MAX];
    if (!dladdr((const void *)select_backend, &own) || !realpath(own.dli_fname, lib)) return;
    for (int i = 0; i < 3; ++i)
    {
        char *slash = strrchr(lib, '/');
        if (!slash) return;
        *slash = 0;
    }
    ULONG_PTR wow_peb = 0;
    NtQueryInformationProcess(GetCurrentProcess(), ProcessWow64Information, &wow_peb, sizeof(wow_peb), NULL);
    const bool wow64 = wow_peb != 0;

    CFStringRef image = image_basename();
    const enum backend rule = read_rule(image, wow_peb);
    const char *gptk = getenv("OW_D3DMETAL_ROOT");
    if (gptk && gptk[0] != '/') gptk = NULL;
    const enum backend bottle = backend_named(getenv("OW_GRAPHICS_BACKEND"));
    const enum backend requested = (rule != AUTO) ? rule : bottle;

    enum backend chain[4];
    size_t chain_len = 0;
    switch (requested)
    {
    case AUTO:
    case D3DMETAL:
        chain[chain_len++] = D3DMETAL;
        chain[chain_len++] = DXMT;
        chain[chain_len++] = WINED3D;
        break;
    case DXMT:
        chain[chain_len++] = DXMT;
        chain[chain_len++] = WINED3D;
        break;
    case DXVK:
        chain[chain_len++] = DXVK;
        chain[chain_len++] = D3DMETAL;
        chain[chain_len++] = DXMT;
        chain[chain_len++] = WINED3D;
        break;
    case WINED3D:
        chain[chain_len++] = WINED3D;
        break;
    }

    char root[PATH_MAX];
    enum backend selected = WINED3D;
    for (size_t i = 0; i < chain_len; ++i)
    {
        const enum backend candidate = chain[i];
        if (candidate == WINED3D) break;
        if (backend_root(candidate, lib, gptk, wow64, root))
        {
            char *path = strdup(root);
            if (!path) break;
            prepend_dll_path(path); /* Wine retains the path for the process lifetime. */
            selected = candidate;
            break;
        }
    }

    /* Keep a native app-local DLL usable. Wine re-resolves its own system32
       builtins through the prepended root, including the paired Unix library. */
    setenv("CX_ACTIVE_GRAPHICS_BACKEND", backend_names[selected], 1);
    char shared[PATH_MAX];
    if (gptk && file_exists(gptk, "external/libd3dshared.dylib") &&
        snprintf(shared, sizeof(shared), "%s/external/libd3dshared.dylib", gptk) < (int)sizeof(shared))
        setenv("CX_APPLEGPTK_LIBD3DSHARED_PATH", shared, 1);
    else
        unsetenv("CX_APPLEGPTK_LIBD3DSHARED_PATH");

    char name[256] = "<unknown>";
    if (image)
    {
        cf_string(image, name, sizeof(name));
        CFRelease(image);
    }
    WINE_TRACE("image=%s arch=%s backend=%s\n", name, wow64 ? "i386" : "x86_64", backend_names[selected]);
    start_frame_log(name);
    start_thread_qos();
}
