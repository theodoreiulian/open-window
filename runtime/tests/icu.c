#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <wchar.h>

/* Exercises icu.dll the way the MSVC C++ library's std::chrono time zone
 * database does (stl/src/tzdb.cpp): LoadLibraryExW with
 * LOAD_LIBRARY_SEARCH_SYSTEM32, GetProcAddress for each function, then the
 * calls behind get_tzdb(), current_zone() and time_zone::get_info().
 *
 * SMOKE_EXPECT_ICU=1 expects a working module, SMOKE_EXPECT_ICU=0 expects
 * LoadLibraryExW to fail, which is how icu.dll behaves in a process that has
 * not enabled it. */

typedef uint16_t UChar;
typedef int UErrorCode;
typedef int8_t UBool;
typedef double UDate;
typedef void *UCalendar;
typedef struct UEnumeration UEnumeration;

enum { U_ZERO_ERROR = 0 };
enum { UCAL_ZONE_OFFSET = 15, UCAL_DST_OFFSET = 16 };
enum { UCAL_ZONE_TYPE_ANY = 0 };
enum { UCAL_DEFAULT = 0 };
enum { UCAL_TZ_TRANSITION_NEXT = 0, UCAL_TZ_TRANSITION_PREVIOUS_INCLUSIVE = 3 };
enum { UCAL_SHORT_STANDARD = 1, UCAL_SHORT_DST = 3 };

#define ICU_FUNCS \
    X(void, ucal_close, (UCalendar *cal)) \
    X(int32_t, ucal_get, (const UCalendar *cal, int field, UErrorCode *status)) \
    X(int32_t, ucal_getCanonicalTimeZoneID, (const UChar *id, int32_t len, UChar *result, int32_t capacity, \
                                             UBool *is_system_id, UErrorCode *status)) \
    X(int32_t, ucal_getDefaultTimeZone, (UChar *result, int32_t capacity, UErrorCode *status)) \
    X(const char *, ucal_getTZDataVersion, (UErrorCode *status)) \
    X(int32_t, ucal_getTimeZoneDisplayName, (const UCalendar *cal, int type, const char *locale, UChar *result, \
                                             int32_t length, UErrorCode *status)) \
    X(UBool, ucal_getTimeZoneTransitionDate, (const UCalendar *cal, int type, UDate *transition, \
                                              UErrorCode *status)) \
    X(UBool, ucal_inDaylightTime, (const UCalendar *cal, UErrorCode *status)) \
    X(UCalendar *, ucal_open, (const UChar *zone, int32_t len, const char *locale, int type, UErrorCode *status)) \
    X(UEnumeration *, ucal_openTimeZoneIDEnumeration, (int type, const char *region, const int32_t *raw_offset, \
                                                       UErrorCode *status)) \
    X(void, ucal_setMillis, (UCalendar *cal, UDate date, UErrorCode *status)) \
    X(void, uenum_close, (UEnumeration *en)) \
    X(int32_t, uenum_count, (UEnumeration *en, UErrorCode *status)) \
    X(const UChar *, uenum_unext, (UEnumeration *en, int32_t *length, UErrorCode *status))

#define X(ret, name, args) static ret (__cdecl *p_##name) args;
ICU_FUNCS
#undef X

static int failures;

static void fail(const char *what, int status)
{
    fprintf(stderr, "FAIL %s (status %d)\n", what, status);
    failures++;
}

static const UChar *u(const wchar_t *text)
{
    return (const UChar *)text;
}

/* time_zone::get_info(): offsets, the surrounding transitions and the abbreviation. */
static void check_zone(const wchar_t *zone, UDate when, int32_t want_offset, int32_t want_save,
                       UDate want_begin, UDate want_end)
{
    UErrorCode status = U_ZERO_ERROR;
    UChar name[16];
    UDate begin = 0, end = 0;
    int32_t save, offset, length;
    UCalendar *cal = p_ucal_open(u(zone), -1, NULL, UCAL_DEFAULT, &status);

    if (!cal || status > U_ZERO_ERROR)
    {
        fail("ucal_open", status);
        return;
    }
    p_ucal_setMillis(cal, when, &status);
    save = p_ucal_get(cal, UCAL_DST_OFFSET, &status);
    offset = p_ucal_get(cal, UCAL_ZONE_OFFSET, &status) + save;
    if (!p_ucal_getTimeZoneTransitionDate(cal, UCAL_TZ_TRANSITION_PREVIOUS_INCLUSIVE, &begin, &status)) begin = -1;
    if (!p_ucal_getTimeZoneTransitionDate(cal, UCAL_TZ_TRANSITION_NEXT, &end, &status)) end = -1;
    length = p_ucal_getTimeZoneDisplayName(cal, save ? UCAL_SHORT_DST : UCAL_SHORT_STANDARD, NULL, name,
                                           ARRAYSIZE(name), &status);
    if ((p_ucal_inDaylightTime(cal, &status) != 0) != (save != 0)) fail("ucal_inDaylightTime", status);
    printf("%ls @%.0f: offset %d save %d begin %.0f end %.0f abbrev %.*ls\n", zone, when, offset, save, begin,
           end, length > 0 ? (int)length : 0, (const wchar_t *)name);
    if (status > U_ZERO_ERROR) fail("zone query", status);
    if (offset != want_offset || save != want_save) fail("offsets", status);
    if (want_begin && begin != want_begin) fail("previous transition", status);
    if (want_end && end != want_end) fail("next transition", status);
    if (length <= 0) fail("abbreviation", status);
    p_ucal_close(cal);
}

int main(void)
{
    char expect[8] = "";
    HMODULE icu;

    GetEnvironmentVariableA("SMOKE_EXPECT_ICU", expect, sizeof(expect));
    icu = LoadLibraryExW(L"icu.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (!strcmp(expect, "0"))
    {
        printf("LoadLibraryExW(icu.dll) = %p, error %lu\n", (void *)icu, (unsigned long)GetLastError());
        return icu ? 1 : 0;
    }
    if (!icu)
    {
        fprintf(stderr, "LoadLibraryExW(icu.dll) failed: %lu\n", (unsigned long)GetLastError());
        return 1;
    }
#define X(ret, name, args) \
    if (!(p_##name = (void *)GetProcAddress(icu, #name))) \
    { \
        fprintf(stderr, "GetProcAddress(%s) failed\n", #name); \
        return 1; \
    }
    ICU_FUNCS
#undef X

    /* get_tzdb(): version, every zone name and its canonical target. */
    UErrorCode status = U_ZERO_ERROR;
    const char *version = p_ucal_getTZDataVersion(&status);
    UEnumeration *en = p_ucal_openTimeZoneIDEnumeration(UCAL_ZONE_TYPE_ANY, NULL, NULL, &status);
    int32_t count = p_uenum_count(en, &status), index, links = 0, eastern = 0;
    printf("tzdata %s, %d zones\n", version ? version : "(null)", count);
    if (!version || !*version || !en || count < 400 || status > U_ZERO_ERROR) fail("zone enumeration", status);
    for (index = 0; index < count; index++)
    {
        UChar canonical[64];
        UBool is_system = 0;
        int32_t length = 0, canonical_length;
        const UChar *zone = p_uenum_unext(en, &length, &status);

        if (!zone || length <= 0 || zone[length] || status > U_ZERO_ERROR)
        {
            fail("uenum_unext", status);
            break;
        }
        canonical_length = p_ucal_getCanonicalTimeZoneID(zone, length, canonical, ARRAYSIZE(canonical),
                                                         &is_system, &status);
        if (canonical_length <= 0 || status > U_ZERO_ERROR)
        {
            fail("ucal_getCanonicalTimeZoneID", status);
            break;
        }
        if (canonical_length != length || memcmp(canonical, zone, length * sizeof(UChar))) links++;
        if (length == 10 && !memcmp(zone, u(L"US/Eastern"), 10 * sizeof(UChar)))
            eastern = canonical_length == 16 && !memcmp(canonical, u(L"America/New_York"), 16 * sizeof(UChar));
    }
    if (p_uenum_unext(en, NULL, &status)) fail("end of enumeration", status);
    p_uenum_close(en);
    printf("%d links, US/Eastern -> America/New_York: %s\n", links, eastern ? "yes" : "no");
    if (!links || !eastern) fail("links", status);

    /* current_zone(). */
    UChar current[64];
    status = U_ZERO_ERROR;
    int32_t current_length = p_ucal_getDefaultTimeZone(current, ARRAYSIZE(current), &status);
    printf("current zone %.*ls\n", current_length > 0 ? (int)current_length : 0, (const wchar_t *)current);
    if (current_length <= 0 || status > U_ZERO_ERROR) fail("ucal_getDefaultTimeZone", status);

    /* Paris and New York in winter and summer 2024 (UTC milliseconds). */
    check_zone(L"Europe/Paris", 1705320000000.0, 3600000, 0, 1698541200000.0, 1711846800000.0);
    check_zone(L"Europe/Paris", 1721044800000.0, 7200000, 3600000, 1711846800000.0, 1729990800000.0);
    check_zone(L"America/New_York", 1705320000000.0, -18000000, 0, 1699164000000.0, 1710054000000.0);
    check_zone(L"UTC", 1705320000000.0, 0, 0, 0, 0);

    printf("%s\n", failures ? "FAILED" : "icu ok");
    return failures ? 1 : 0;
}
